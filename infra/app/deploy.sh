#!/usr/bin/env bash
# 앱 스택(nomat-back)을 배포하고, 새 구성이 실제로 떴는지 스스로 판정한다.
# 사용법: deploy.sh [IMAGE_TAG]
#   IMAGE_TAG를 생략하면 실행 중인 spring-app의 태그를 유지한다. 첫 배포에서는 꼭 지정한다.
set -euo pipefail

STACK=nomat-back
SERVICE="${STACK}_spring-app"
PUBLIC_URL=https://api-dev.nomat.live/info
SETTLE_SECONDS=15    # 배포 직후 상태가 비어 있는 순간을 지나친다
POLL_SECONDS=5
MAX_ATTEMPTS=120     # 5초 × 120 = 10분
REQUIRED_STREAK=3

APP_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=infra/common.sh
. "$APP_DIR/../common.sh"

if [ $# -gt 1 ]; then
  echo "사용법: deploy.sh [IMAGE_TAG]" >&2
  exit 2
fi

# 서비스 정의에 적힌 이미지 태그. 서비스가 없으면 빈 문자열.
service_tag() {
  local image
  image="$(docker service inspect "$SERVICE" \
    --format '{{.Spec.TaskTemplate.ContainerSpec.Image}}' 2>/dev/null)" || return 0
  image="${image%%@*}"
  echo "${image##*:}"
}

# 스택의 모든 서비스를 한 줄씩 "<이름>|<상태>|<시작 시각>"으로 출력한다. 갱신 기록이 없으면 이름 뒤가 비어 있다.
# start-first인 서비스는 갱신이 멈춰도 옛 태스크가 남아 1/1로 보이므로, 실행 수만으로는 실패를 알 수 없다.
update_statuses() {
  local names
  names="$(docker stack services "$STACK" --format '{{.Name}}' 2>/dev/null)" || return 0
  [ -n "$names" ] || return 0
  # shellcheck disable=SC2086
  docker service inspect $names \
    --format '{{.Spec.Name}}|{{if .UpdateStatus}}{{.UpdateStatus.State}}|{{.UpdateStatus.StartedAt}}{{end}}' 2>/dev/null || true
}

# 이번 배포에서 멈췄거나 롤백된 서비스를 "<이름> <상태>"로 출력한다.
# 시작 시각이 배포 전과 같으면 과거 배포의 기록이므로 건너뛴다.
failed_updates() {
  local name state started
  while IFS='|' read -r name state started; do
    case "$state" in
      paused | rollback_*)
        if [ "$(sed -n "s/^$name|[a-z_]*|//p" <<<"$STATUSES_BEFORE")" != "$started" ]; then
          echo "$name $state"
        fi
        ;;
    esac
  done <<<"$1"
}

# spring-app 태스크가 하나 이상이고 모두 요청한 태그로 Running인가
tasks_running() {
  docker service ps "$SERVICE" --filter desired-state=running --format '{{.Image}} {{.CurrentState}}' |
    awk -v tag=":$TAG" '
      { image = $1; sub(/@.*/, "", image) }
      substr(image, length(image) - length(tag) + 1) != tag || $2 != "Running" { bad = 1 }
      END { exit (NR == 0 || bad) }'
}

# 스택의 모든 서비스가 실행 수 = 목표 수인가
services_ready() {
  docker stack services "$STACK" --format '{{.Name}} {{.Replicas}}' |
    awk '{ split($2, n, "/") } n[1] != n[2] { bad = 1 } END { exit (NR == 0 || bad) }'
}

# 사용자가 쓰는 공개 주소로 앱까지 닿는가
# 서비스가 모두 떠 있어도 터널이 끊겼거나 DNS 레코드가 다른 터널을 가리키면 아무도 접속할 수 없다.
public_ok() {
  curl -fsS -o /dev/null --max-time 5 "$PUBLIC_URL"
}

load_env

TAG="${1:-$(service_tag)}"
if [ -z "$TAG" ]; then
  echo "실행 중인 $SERVICE 가 없습니다. 첫 배포에는 이미지 태그를 지정하세요." >&2
  exit 1
fi

STATUSES_BEFORE="$(update_statuses)"

echo "$STACK 배포: 이미지 태그 $TAG"
export NOMAT_TAG="$TAG"
cd "$APP_DIR"
# config 명령의 출력을 다시 넘기면 변수가 두 번 치환되어 값에 든 $가 깨진다. 파일을 바로 준다.
docker stack deploy --detach=true --prune -c compose.yml "$STACK"

# stack deploy는 자동 롤백이 일어나도 0을 반환한다. 종료 코드를 믿지 않고 직접 확인한다.
sleep "$SETTLE_SECONDS"
streak=0
attempt=0
while [ "$attempt" -lt "$MAX_ATTEMPTS" ]; do
  attempt=$((attempt + 1))
  statuses="$(update_statuses)"
  failed="$(failed_updates "$statuses")"
  if [ -n "$failed" ]; then
    echo "배포 실패: 갱신이 멈췄거나 롤백되었습니다. 이전 버전이 계속 실행됩니다." >&2
    while read -r name state; do
      echo "  $name: $state" >&2
      docker service ps "$name" --no-trunc --format '    {{.Image}} {{.CurrentState}} {{.Error}}' | head -5 >&2 || true
    done <<<"$failed"
    exit 1
  fi

  updating="$(grep -F '|updating|' <<<"$statuses" | cut -d'|' -f1 | xargs || true)"
  public_error=""
  if [ -z "$updating" ] && [ "$(service_tag)" = "$TAG" ] && tasks_running && services_ready; then
    if public_error="$(public_ok 2>&1)"; then
      streak=$((streak + 1))
    else
      streak=0
      public_error="${public_error:-응답 없음}"
    fi
  else
    streak=0
  fi
  echo "확인 $attempt: 갱신 중=[$updating] 연속 성공=$streak/$REQUIRED_STREAK${public_error:+ 공개 주소=[$public_error]}"
  if [ "$streak" -ge "$REQUIRED_STREAK" ]; then
    echo "배포 완료: $TAG"
    exit 0
  fi
  sleep "$POLL_SECONDS"
done

if [ -n "$public_error" ]; then
  echo "배포 실패: 서비스는 모두 떴지만 공개 주소 $PUBLIC_URL 이 응답하지 않습니다: $public_error" >&2
  echo "터널 토큰과 api-dev DNS 레코드를 확인하세요(infra/runbook/mac-mini.md의 \"공개 주소가 응답하지 않을 때\")." >&2
  exit 1
fi
echo "배포 실패: 제한 시간 안에 모든 서비스가 뜨지 않았습니다." >&2
docker stack services "$STACK" >&2 || true
exit 1
