#!/usr/bin/env bash
# develop 배포 워크플로가 서버 접속 규칙(D5, D6, D8)을 지키는지 확인한다.
# 사용법: workflow_test.sh [back|infra]   (인자가 없으면 모두, actionlint 컨테이너를 쓴다)
set -euo pipefail

INFRA="$(cd "$(dirname "$0")/.." && pwd)"
WORKFLOWS="$INFRA/../.github/workflows"
# shellcheck source=infra/test/lib.sh
. "$INFRA/test/lib.sh"

DEPLOY_SECRETS="MAC_MINI_HOST MAC_MINI_KNOWN_HOSTS MAC_MINI_SSH_KEY MAC_MINI_USER TS_OAUTH_CLIENT_ID TS_OAUTH_SECRET"

# 문법 검사와 두 워크플로에 공통인 deploy 잡 규칙
common() {
  local file="$1" text lint
  text="$(cat "$file")"
  # actionlint가 아직 concurrency.queue를 모르면 그 경고만 예외로 둔다.
  if lint="$(docker run --rm -i rhysd/actionlint:latest -no-color \
    -ignore 'unexpected key "queue" for "concurrency" section' - <"$file" 2>&1)"; then
    ok "$2: actionlint 통과"
  else
    not_ok "$2: actionlint 통과"
    echo "$lint"
  fi
  check_eq "$2: 정해진 시크릿만 쓴다" "$3" \
    "$(grep -oE 'secrets\.[A-Z0-9_]+' "$file" | sed 's/secrets\.//' | sort -u | xargs)"
  check_not "$2: 인라인 배포 스크립트가 없다" grep -qE 'docker (stack|service)|git (clone|pull|reset)' "$file"
  check_not "$2: 호스트 키 검증을 끄지 않는다" has "StrictHostKeyChecking=no" "$text"
  check "$2: 호스트 키를 검증한다" has "StrictHostKeyChecking=yes" "$text"
  check "$2: 등록된 호스트 키를 쓴다" has "secrets.MAC_MINI_KNOWN_HOSTS" "$text"
  check "$2: Tailscale로 접속한다" has "uses: tailscale/github-action@v4" "$text"
  check "$2: CI 태그로 참여한다" has "tags: tag:ci" "$text"
  check "$2: 배포는 한 그룹에서 차례로 실행된다" has "group: deploy-mac-mini" "$text"
  check_not "$2: 외부 PR로 실행되지 않는다" has "pull_request" "$text"
  check_eq "$2: 모든 동시성 그룹이 대기 중인 실행을 버리지 않는다" \
    "$(grep -cE '^ +group:' "$file" || true)" "$(grep -cE '^ +queue: max$' "$file" || true)"
}

test_back() {
  local file="$WORKFLOWS/back-push-develop.yml"
  common "$file" back "DOCKERHUB_TOKEN DOCKERHUB_USERNAME $DEPLOY_SECRETS"
  check "back: arm64 러너에서 빌드한다" grep -qF "runs-on: ubuntu-24.04-arm" "$file"
  check "back: arm64 이미지를 만든다" grep -qF "platforms: linux/arm64" "$file"
  check_not "back: latest를 갱신하지 않는다" grep -qF "nomat:latest" "$file"
  # shellcheck disable=SC2016
  check "back: SHA 태그만 붙인다" grep -qE 'tags: junroot0909/nomat:\$\{\{ github.sha \}\}$' "$file"
  check "back: 워크플로가 순서대로 실행된다" grep -qF "group: back-push-develop" "$file"
  check "back: develop이면 SHA, 아니면 ping을 보낸다" \
    grep -qF "github.ref == 'refs/heads/develop' && github.sha || 'ping'" "$file"
}

test_infra() {
  local file="$WORKFLOWS/infra-push-develop.yml"
  common "$file" infra "$DEPLOY_SECRETS"
  # 빈 문자열은 거짓이라 "develop && '' || 'ping'"은 항상 ping이 된다. 조건을 뒤집어야 한다.
  check "infra: develop이면 빈 값, 아니면 ping을 보낸다" \
    grep -qF "github.ref != 'refs/heads/develop' && 'ping' || ''" "$file"
}

if [ $# -eq 0 ]; then
  set -- back infra
fi
for target in "$@"; do
  "test_$target"
done
finish
