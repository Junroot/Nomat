#!/usr/bin/env bash
# 백업 LaunchAgent를 현재 사용자에게 설치한다. 다시 실행하면 새 정의로 바꿔 등록한다.
# 로그인된 사용자 세션(화면 공유나 직접 로그인)이 있어야 등록된다.
set -euo pipefail

LABEL=live.nomat.backup
DOMAIN="gui/$(id -u)"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

mkdir -p "$HOME/Library/LaunchAgents" "$HOME/nomat/logs" "$HOME/nomat/state"
sed "s|__HOME__|$HOME|g" "$SCRIPT_DIR/$LABEL.plist" >"$PLIST"
plutil -lint "$PLIST"

# bootout은 끝나기 전에 돌아올 수 있어, 사라진 것을 확인한 뒤 다시 등록한다.
launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
for _ in 1 2 3 4 5 6 7 8 9 10; do
  launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1 || break
  sleep 1
done
launchctl bootstrap "$DOMAIN" "$PLIST"
echo "설치했습니다: $PLIST"
