#!/usr/bin/env bash
# infra/backup/install.sh 가 임시 HOME에 올바른 LaunchAgent를 만드는지 확인한다(실제 등록은 하지 않는다).
set -euo pipefail

INFRA="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=infra/test/lib.sh
. "$INFRA/test/lib.sh"

WORK="$(mktemp -d)"
cleanup() { rm -rf "$WORK"; }
mkdir -p "$WORK/bin" "$WORK/home"
export CALLS="$WORK/calls"
# 가짜 launchctl: 등록된 작업이 없는 상태를 흉내 낸다.
cat >"$WORK/bin/launchctl" <<'FAKE'
#!/bin/sh
echo "$*" >>"$CALLS"
[ "$1" = bootstrap ]
FAKE
chmod +x "$WORK/bin/launchctl"

PLIST="$WORK/home/Library/LaunchAgents/live.nomat.backup.plist"
raw() { plutil -extract "$1" raw -o - "$PLIST" 2>/dev/null; }

check "설치가 성공한다" env HOME="$WORK/home" PATH="$WORK/bin:$PATH" "$INFRA/backup/install.sh"
check "plist 문법이 맞다" plutil -lint "$PLIST"
check_eq "스크립트의 절대 경로가 채워졌다" \
  "$WORK/home/nomat/repo/infra/backup/backup-mysql.sh" "$(raw ProgramArguments.0)"
check_eq "로그인 직후 실행한다" true "$(raw RunAtLoad)"
check_eq "매시간 실행한다" 3600 "$(raw StartInterval)"
check_eq "로그 경로가 채워졌다" "$WORK/home/nomat/logs/backup.log" "$(raw StandardOutPath)"
check "로그 폴더를 만든다" test -d "$WORK/home/nomat/logs"
check_not "채우지 않은 자리표시자가 없다" grep -q '__HOME__' "$PLIST"
check "사용자 세션에 등록한다" grep -qxF "bootstrap gui/$(id -u) $PLIST" "$CALLS"
finish
