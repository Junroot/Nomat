#!/usr/bin/env bash
# infra/backup/backup-mysql.sh 를 가짜 docker와 가짜 시계로 확인한다.
# 사용법: backup_test.sh [schedule|dump|upload]   (인자가 없으면 모두)
set -euo pipefail

INFRA="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=infra/test/lib.sh
. "$INFRA/test/lib.sh"

WORK="$(mktemp -d)"
cleanup() { rm -rf "$WORK"; }
mkdir -p "$WORK/bin"

cat >"$WORK/bin/docker" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
echo "$*" >>"$FAKE/calls"
case "$*" in
  "ps "*) [ -f "$FAKE/no-db" ] || echo dbcontainer ;;
  "exec dbcontainer "*mysqldump*)
    cat "$FAKE/dump"
    [ ! -f "$FAKE/dump-fails" ] ;;
  "run "*" rcat "*)
    [ -n "${RCLONE_CONFIG_R2_SECRET_ACCESS_KEY:-}" ] || exit 65
    if [ -f "$FAKE/truncate" ]; then head -c 10 >"$FAKE/remote"; cat >/dev/null; else cat >"$FAKE/remote"; fi
    [ ! -f "$FAKE/upload-fails" ] ;;
  "run "*" size "*) echo "{\"count\":1,\"bytes\":$(wc -c <"$FAKE/remote" | tr -d ' '),\"sizeless\":0}" ;;
  "run "*" deletefile "*) rm -f "$FAKE/remote" ;;
  "run "*"nomat-metrics:"*) cat >"$FAKE/metric" ;;
  *) echo "예상하지 못한 호출: docker $*" >&2; exit 64 ;;
esac
FAKE
# 시계: $FAKE/now (유닉스 시각)를 현재로 본다. TZ는 그대로 적용된다.
cat >"$WORK/bin/date" <<'FAKE'
#!/usr/bin/env bash
exec /bin/date -r "$(cat "$FAKE/now")" "$@"
FAKE
chmod +x "$WORK/bin/"*

# at <"YYYY-MM-DD HH:MM"> : 한국 시각으로 현재를 정한다
at() { TZ=Asia/Seoul /bin/date -j -f '%Y-%m-%d %H:%M' "$1" +%s >"$FAKE/now"; }
new_case() {
  FAKE="$WORK/$1"
  export FAKE
  mkdir -p "$FAKE/home/nomat"
  {
    echo "R2_ENDPOINT='https://account.r2.example'"
    echo "R2_ACCESS_KEY_ID='access-id'"
    echo "R2_SECRET_ACCESS_KEY='top-secret'"
  } >"$FAKE/home/nomat/.env"
  printf 'CREATE TABLE playlist;\n-- Dump completed on 2026-12-30  4:10:00\n' >"$FAKE/dump"
  : >"$FAKE/calls"
}
# UTC로 도는 환경에서도 한국 시각으로 판단하는지 함께 본다
run() { env TZ=UTC HOME="$FAKE/home" PATH="$WORK/bin:$PATH" "$INFRA/backup/backup-mysql.sh"; }
last_backup() { cat "$FAKE/home/nomat/state/last-backup" 2>/dev/null || echo none; }
uploads() { grep -c ' rcat ' "$FAKE/calls" || true; }
nothing_recorded() {
  check_eq "  성공 기록을 남기지 않는다" none "$(last_backup)"
  check_not "  지표를 갱신하지 않는다" test -e "$FAKE/metric"
  check_not "  원격에 파일이 남지 않는다" test -e "$FAKE/remote"
  check_not "  잠금을 남기지 않는다" test -e "$FAKE/home/nomat/state/backup.lock"
}

test_schedule() {
  new_case daily
  at '2026-12-30 03:59'
  check "04:00 이전에는 조용히 끝난다" run
  check_eq "04:00 이전에는 백업하지 않는다" 0 "$(uploads)"

  # RF3: 백업 시각에 꺼져 있다가 낮에 켜지고 매시간 실행된다
  at '2026-12-30 13:20'
  check "낮에 켜지면 바로 백업한다" run
  check_eq "그날 날짜를 기록한다" 2026-12-30 "$(last_backup)"
  check "파일 이름에 날짜가 있다" grep -qF 'r2:nomat-backup/mysql/nomat-2026-12-30.sql.gz' "$FAKE/calls"
  check_eq "올린 파일을 풀면 덤프와 같다" "$(cat "$FAKE/dump")" "$(gunzip -c <"$FAKE/remote" 2>/dev/null)"
  check "성공 시각을 지표로 남긴다" grep -qxF "nomat_backup_last_success_timestamp_seconds $(cat "$FAKE/now")" "$FAKE/metric"
  check_not "비밀값이 명령 인자에 없다" grep -qE 'top-secret|access-id' "$FAKE/calls"
  local hour
  for hour in 14 15 23; do
    at "2026-12-30 $hour:20"
    check "${hour}시 재실행은 조용히 끝난다" run
  done
  at '2026-12-31 00:20'
  check "자정 직후 재실행은 조용히 끝난다" run
  check_eq "그날 백업은 정확히 한 번이다" 1 "$(uploads)"
  at '2026-12-31 04:20'
  check "다음 날 04시 이후 다시 백업한다" run
  check_eq "다음 날 백업이 하나 늘었다" 2 "$(uploads)"

  new_case locked
  at '2026-12-30 05:00'
  mkdir -p "$FAKE/home/nomat/state/backup.lock"
  check "다른 백업이 도는 중이면 조용히 끝난다" run
  check_eq "다른 백업이 도는 중이면 백업하지 않는다" 0 "$(uploads)"
  check "남의 잠금은 지우지 않는다" test -d "$FAKE/home/nomat/state/backup.lock"
  touch -t "$(/bin/date -v-3H +%Y%m%d%H%M)" "$FAKE/home/nomat/state/backup.lock"
  check "2시간이 지난 잠금은 버린다" run
  check_eq "오래된 잠금을 버린 뒤 백업한다" 1 "$(uploads)"
  check_not "끝나면 잠금을 지운다" test -e "$FAKE/home/nomat/state/backup.lock"
}

test_dump() {
  new_case dump_fails
  at '2026-12-30 05:00'
  touch "$FAKE/dump-fails"
  check_not "덤프 명령이 실패하면 실패한다" run
  check_eq "  업로드하지 않는다" 0 "$(uploads)"
  nothing_recorded

  new_case dump_cut
  at '2026-12-30 05:00'
  echo 'CREATE TABLE playlist;' >"$FAKE/dump"
  check_not "덤프가 중간에 끊기면 실패한다" run
  check_eq "  업로드하지 않는다" 0 "$(uploads)"
  nothing_recorded

  new_case missing_key
  at '2026-12-30 05:00'
  echo "R2_ENDPOINT='https://account.r2.example'" >"$FAKE/home/nomat/.env"
  check_not ".env에 R2 키가 없으면 실패한다" run
  nothing_recorded

  new_case no_db
  at '2026-12-30 05:00'
  touch "$FAKE/no-db"
  check_not "DB 컨테이너가 없으면 실패한다" run
  nothing_recorded
  rm "$FAKE/no-db"
  at '2026-12-30 06:00'
  check "한 시간 뒤 다시 시도해 성공한다" run
  check_eq "다시 시도한 날을 기록한다" 2026-12-30 "$(last_backup)"
}

test_upload() {
  # RF5: 덤프는 끝났지만 원격 크기가 다르다
  new_case size_differs
  at '2026-12-30 05:00'
  touch "$FAKE/truncate"
  check_not "원격 크기가 다르면 실패한다" run
  check "  원격 파일을 지운다" grep -q ' deletefile r2:nomat-backup/mysql/nomat-2026-12-30.sql.gz' "$FAKE/calls"
  nothing_recorded

  new_case upload_fails
  at '2026-12-30 05:00'
  touch "$FAKE/upload-fails"
  check_not "업로드 명령이 실패하면 실패한다" run
  nothing_recorded
}

if [ $# -eq 0 ]; then
  set -- schedule dump upload
fi
for target in "$@"; do
  "test_$target"
done
finish
