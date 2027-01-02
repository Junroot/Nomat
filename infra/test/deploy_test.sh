#!/usr/bin/env bash
# infra/app/deploy.sh 의 태그 결정과 성공·실패 판정을 가짜 docker로 확인한다.
set -euo pipefail

INFRA="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=infra/test/lib.sh
. "$INFRA/test/lib.sh"

WORK="$(mktemp -d)"
cleanup() { rm -rf "$WORK"; }
mkdir -p "$WORK/bin"

# 가짜 docker: 배포 뒤의 응답은 sleep이 불린 횟수(step)에 따라 바뀐다.
# <종류>.<N> 파일은 step N부터의 응답이다.
cat >"$WORK/bin/docker" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
echo "$*" >>"$FAKE/calls"
step="$(cat "$FAKE/step" 2>/dev/null || echo 0)"
reply() {
  local n="$step"
  while [ "$n" -ge 0 ]; do
    if [ -f "$FAKE/$1.$n" ]; then cat "$FAKE/$1.$n"; return; fi
    n=$((n - 1))
  done
}
case "$*" in
  "service inspect "*UpdateStatus*)
    [ -f "$FAKE/image.0" ] || exit 1
    # 한 줄에 한 서비스: <이름>|<상태>|<시작 시각>. 갱신 기록이 없으면 이름 뒤가 비어 있다.
    if [ -f "$FAKE/deployed" ]; then
      echo "nomat-back_spring-app|$(reply status)"
      echo "nomat-back_cloudflared|$(reply tunnel)"
    else
      echo "nomat-back_spring-app|$(cat "$FAKE/status.before" 2>/dev/null || true)"
      echo "nomat-back_cloudflared|$(cat "$FAKE/tunnel.before" 2>/dev/null || true)"
    fi ;;
  "service inspect "*ContainerSpec.Image*)
    [ -f "$FAKE/image.0" ] || exit 1
    if [ -f "$FAKE/deployed" ]; then echo "junroot0909/nomat:$(cat "$FAKE/deployed")@sha256:abc"; else cat "$FAKE/image.0"; fi ;;
  "stack deploy "*)
    echo "$NOMAT_TAG" >"$FAKE/deployed"
    [ -f "$FAKE/image.0" ] || echo new >"$FAKE/image.0" ;;
  "service ps "*) reply ps ;;
  "stack services "*Replicas*) reply services ;;
  "stack services "*) [ ! -f "$FAKE/image.0" ] || printf 'nomat-back_spring-app\nnomat-back_cloudflared\n' ;;
  *) echo "예상하지 못한 호출: docker $*" >&2; exit 64 ;;
esac
FAKE
cat >"$WORK/bin/sleep" <<'FAKE'
#!/usr/bin/env bash
echo $(($(cat "$FAKE/step" 2>/dev/null || echo 0) + 1)) >"$FAKE/step"
FAKE
# 공개 주소 확인. public.<N> 이 down 이면 그 step부터 실패한다. 기본은 정상이다.
cat >"$WORK/bin/curl" <<'FAKE'
#!/usr/bin/env bash
echo "curl $*" >>"$FAKE/calls"
n="$(cat "$FAKE/step" 2>/dev/null || echo 0)"
while [ "$n" -ge 0 ]; do
  if [ -f "$FAKE/public.$n" ]; then
    [ "$(cat "$FAKE/public.$n")" = up ] || { echo "curl: (22) The requested URL returned error: 530" >&2; exit 22; }
    exit 0
  fi
  n=$((n - 1))
done
FAKE
chmod +x "$WORK/bin/docker" "$WORK/bin/sleep" "$WORK/bin/curl"

new_case() {
  FAKE="$WORK/$1"
  export FAKE
  mkdir -p "$FAKE/home/nomat"
  echo "DB_URL='db:3306'" >"$FAKE/home/nomat/.env"
  : >"$FAKE/calls"
}
old_service() { echo "junroot0909/nomat:$1@sha256:0123" >"$FAKE/image.0"; }
# at <step> <종류> <내용>
at() { printf '%b' "$3" >"$FAKE/$2.$1"; }
tasks() { printf 'junroot0909/nomat:%s Running 1 minute ago\\njunroot0909/nomat:%s Running 1 minute ago\\n' "$1" "$2"; }
ALL_UP='nomat-back_spring-app 2/2\nnomat-back_nginx 1/1\nnomat-back_cloudflared 1/1\n'
run() { HOME="$FAKE/home" PATH="$WORK/bin:$PATH" "$INFRA/app/deploy.sh" "$@"; }
deployed_tag() { cat "$FAKE/deployed" 2>/dev/null || echo none; }

new_case keep_tag
old_service oldsha
at 0 ps "$(tasks oldsha oldsha)"
at 0 services "$ALL_UP"
check "인자가 없으면 성공한다" run
check_eq "인자가 없으면 실행 중인 태그를 유지한다" oldsha "$(deployed_tag)"
check "정리 옵션과 함께 앱 스택만 배포한다" grep -qE '^stack deploy .*--prune .*-c compose.yml nomat-back$' "$FAKE/calls"
check_not "config를 거쳐 두 번 치환하지 않는다" grep -q '^stack config' "$FAKE/calls"

new_case no_tag
check_not "서비스도 인자도 없으면 실패한다" run
check_eq "서비스도 인자도 없으면 배포하지 않는다" none "$(deployed_tag)"

new_case first_deploy
at 0 ps "$(tasks newsha newsha)"
at 0 services "$ALL_UP"
check "첫 배포는 태그 인자로 성공한다" run newsha

new_case no_env
rm "$FAKE/home/nomat/.env"
old_service oldsha
check_not ".env가 없으면 실패한다" run newsha
check_eq ".env가 없으면 배포하지 않는다" none "$(deployed_tag)"

new_case rolled_back
old_service oldsha
at 0 ps "$(tasks oldsha oldsha)"
at 0 services "$ALL_UP"
at 2 status 'updating|2026-12-30 10:00:00'
at 5 status 'rollback_completed|2026-12-30 10:00:00'
check_not "이번 배포가 롤백되면 실패한다" run newsha
check "롤백을 보면 시간 초과까지 기다리지 않는다" test "$(cat "$FAKE/step")" -lt 10

new_case paused
old_service oldsha
at 0 ps "$(tasks newsha oldsha)"
at 0 services "$ALL_UP"
at 1 status 'paused|2026-12-30 10:00:00'
check_not "이번 배포가 멈추면 실패한다" run newsha

# RF1: 이전 배포가 롤백으로 끝난 뒤 spring-app이 바뀌지 않는 배포
new_case past_rollback
old_service oldsha
echo 'rollback_completed|2026-12-29 09:00:00' >"$FAKE/status.before"
at 0 status 'rollback_completed|2026-12-29 09:00:00'
at 0 ps "$(tasks oldsha oldsha)"
at 0 services "$ALL_UP"
check "과거의 롤백 기록은 실패로 보지 않는다" run

new_case past_rollback_then_new
old_service oldsha
echo 'rollback_completed|2026-12-29 09:00:00' >"$FAKE/status.before"
at 0 status 'rollback_completed|2026-12-29 09:00:00'
at 3 status 'rollback_started|2026-12-30 10:00:00'
at 0 ps "$(tasks oldsha oldsha)"
at 0 services "$ALL_UP"
check_not "과거 롤백 뒤 이번에도 롤백되면 실패한다" run newsha

# 배포 직후 상태는 비어 있고 옛 태스크가 2/2로 보인다. 그 뒤 시작된 갱신은 롤백된다.
new_case stale_tasks
old_service oldsha
at 0 ps "$(tasks oldsha oldsha)"
at 0 services "$ALL_UP"
at 8 status 'rollback_started|2026-12-30 10:00:00'
check_not "옛 태스크 2/2를 성공으로 보지 않는다" run newsha

new_case converges
old_service oldsha
at 0 ps "$(tasks oldsha oldsha)"
at 0 services "$ALL_UP"
at 2 status 'updating|2026-12-30 10:00:00'
at 3 ps "$(tasks newsha oldsha)"
at 6 ps "$(tasks newsha newsha)"
at 7 status 'completed|2026-12-30 10:00:00'
check "새 태스크가 모두 뜨면 성공한다" run newsha
check "완료 뒤 연속 3번 확인한다" test "$(cat "$FAKE/step")" -ge 9

new_case flapping
old_service oldsha
at 0 ps "$(tasks newsha newsha)"
at 0 services "$ALL_UP"
at 3 services 'nomat-back_spring-app 2/2\nnomat-back_nginx 0/1\n'
at 4 services "$ALL_UP"
check "잠깐 내려간 서비스가 돌아오면 성공한다" run newsha
check "내려간 순간 연속 횟수를 다시 센다" test "$(cat "$FAKE/step")" -ge 6

new_case other_service_down
old_service oldsha
at 0 ps "$(tasks oldsha oldsha)"
at 0 services 'nomat-back_spring-app 2/2\nnomat-back_cloudflared 0/1\n'
check_not "다른 서비스가 뜨지 않으면 시간 초과로 실패한다" run
check "최대 10분 동안 기다린다" test "$(cat "$FAKE/step")" -ge 120

# start-first인 cloudflared는 갱신이 멈춰도 옛 태스크가 남아 1/1로 보인다.
new_case tunnel_paused
old_service oldsha
at 0 ps "$(tasks oldsha oldsha)"
at 0 services "$ALL_UP"
at 0 tunnel 'paused|2026-12-30 10:00:00'
check_not "다른 서비스의 갱신이 멈추면 1/1이어도 실패한다" run
check "다른 서비스의 갱신이 멈추면 바로 끝낸다" test "$(cat "$FAKE/step")" -lt 10

new_case tunnel_updating
old_service oldsha
at 0 ps "$(tasks oldsha oldsha)"
at 0 services "$ALL_UP"
at 0 tunnel 'updating|2026-12-30 10:00:00'
at 6 tunnel 'completed|2026-12-30 10:00:00'
check "다른 서비스의 갱신이 끝나면 성공한다" run
check "다른 서비스의 갱신이 끝날 때까지 기다린다" test "$(cat "$FAKE/step")" -ge 8

new_case tunnel_past_pause
old_service oldsha
echo 'paused|2026-12-29 09:00:00' >"$FAKE/tunnel.before"
at 0 tunnel 'paused|2026-12-29 09:00:00'
at 0 ps "$(tasks oldsha oldsha)"
at 0 services "$ALL_UP"
check "다른 서비스의 과거 기록은 실패로 보지 않는다" run

# 서비스가 모두 떠 있어도 터널 토큰이나 DNS 레코드가 틀리면 사용자는 접속할 수 없다.
new_case public_down
old_service oldsha
at 0 ps "$(tasks oldsha oldsha)"
at 0 services "$ALL_UP"
at 0 public down
check_not "공개 주소가 응답하지 않으면 실패한다" run
check "공개 주소가 원인이라고 알린다" grep -q "공개 주소" <(run oldsha 2>&1 || true)

new_case public_recovers
old_service oldsha
at 0 ps "$(tasks oldsha oldsha)"
at 0 services "$ALL_UP"
at 0 public down
at 6 public up
check "공개 주소가 돌아오면 성공한다" run
check "공개 주소가 돌아온 뒤 연속 3번 확인한다" test "$(cat "$FAKE/step")" -ge 8
check "공개 HTTPS 주소를 확인한다" grep -qE '^curl .*https://api-dev\.nomat\.live/info' "$FAKE/calls"

finish
