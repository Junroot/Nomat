#!/usr/bin/env bash
# RF2: 배포 키로 허용된 값 외에는 아무 명령도 실행하지 않는지 가짜 git, docker로 확인한다.
set -euo pipefail

INFRA="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=infra/test/lib.sh
. "$INFRA/test/lib.sh"

WORK="$(mktemp -d)"
cleanup() { rm -rf "$WORK"; }
mkdir -p "$WORK/bin" "$WORK/repo/infra/app" "$WORK/home/nomat"
export CALLS="$WORK/calls"
for name in git docker; do
  # shellcheck disable=SC2016
  printf '#!/bin/sh\necho "%s $*" >>"$CALLS"\n[ ! -f "$CALLS.fail-%s" ]\n' "$name" "$name" >"$WORK/bin/$name"
done
# 실제 저장소 대신, 스크립트를 임시 저장소에 복사해 실행한다.
if [ -f "$INFRA/app/ci-entrypoint.sh" ]; then
  cp "$INFRA/app/ci-entrypoint.sh" "$WORK/repo/infra/app/"
  cp "$INFRA/common.sh" "$WORK/repo/infra/"
fi
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "deploy.sh argc=$# $*" >>"$CALLS"\n' >"$WORK/repo/infra/app/deploy.sh"
chmod +x "$WORK/bin/"* "$WORK/repo/infra/app/"*.sh

SHA=0123456789abcdef0123456789abcdef01234567
run() {
  : >"$CALLS"
  env HOME="$WORK/home" PATH="$WORK/bin:$PATH" SSH_ORIGINAL_COMMAND="$1" \
    "$WORK/repo/infra/app/ci-entrypoint.sh"
}
rejects() {
  check_not "거부한다: $1" run "$2"
  check_eq "  아무 명령도 실행하지 않는다" "" "$(cat "$CALLS")"
}

check "SHA를 받으면 성공한다" run "$SHA"
check_eq "SHA: 최신 develop으로 맞춘 뒤 그 태그로 배포한다" \
  "git fetch origin develop
git reset --hard origin/develop
deploy.sh argc=1 $SHA" "$(cat "$CALLS")"
check "빈 값이면 성공한다" run ""
check_eq "빈 값: 인자 없이 배포한다" "deploy.sh argc=0 " "$(tail -1 "$CALLS")"
check "ping은 성공한다" run "ping"
check "ping: docker 응답을 확인한다" grep -q '^docker version' "$CALLS"
check_not "ping: 저장소와 배포를 건드리지 않는다" grep -qE '^(git|deploy.sh)' "$CALLS"
touch "$CALLS.fail-docker"
check_not "ping: docker가 응답하지 않으면 실패한다" run "ping"
rm "$CALLS.fail-docker"
touch "$CALLS.fail-git"
check_not "저장소를 맞추지 못하면 실패한다" run "$SHA"
check_not "저장소를 맞추지 못하면 배포하지 않는다" grep -q '^deploy.sh' "$CALLS"
rm "$CALLS.fail-git"

rejects "latest" "latest"
rejects "명령 주입" "; rm -rf ~"
rejects "SHA 뒤의 명령" "$SHA; whoami"
rejects "인자 여러 개" "$SHA $SHA"
rejects "SHA 뒤 줄바꿈과 명령" "$SHA
whoami"
rejects "39자리" "${SHA%?}"
rejects "41자리" "${SHA}0"
rejects "대문자 SHA" "0123456789ABCDEF0123456789ABCDEF01234567"
rejects "ping 뒤의 인자" "ping whoami"
rejects "whoami" "whoami"
finish
