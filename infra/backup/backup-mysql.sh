#!/usr/bin/env bash
# MySQL nomat 스키마를 하루 한 번 덤프해 Cloudflare R2에 올린다.
# LaunchAgent(live.nomat.backup)가 로그인 직후와 매시간 실행한다. 한국 시각 04:00 이후이고
# 오늘 성공한 백업이 없을 때만 동작하므로, 꺼져 있었거나 실패했어도 다음 실행이 따라잡는다.
set -euo pipefail
umask 077

BACKUP_HOUR=4
BUCKET=nomat-backup
RCLONE_IMAGE=rclone/rclone:1.76.1
STATE_DIR="$HOME/nomat/state"
LOCK_DIR="$STATE_DIR/backup.lock"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=infra/common.sh
. "$SCRIPT_DIR/../common.sh"

log() {
  echo "$(TZ=Asia/Seoul date '+%F %T') $*"
}

rclone() {
  # 값 없이 -e 이름만 주면 현재 환경변수에서 읽어, 비밀값이 명령 인자에 드러나지 않는다.
  docker run --rm -i \
    -e RCLONE_CONFIG_R2_TYPE -e RCLONE_CONFIG_R2_PROVIDER -e RCLONE_CONFIG_R2_ENDPOINT \
    -e RCLONE_CONFIG_R2_ACCESS_KEY_ID -e RCLONE_CONFIG_R2_SECRET_ACCESS_KEY \
    -e RCLONE_CONFIG_R2_NO_CHECK_BUCKET \
    "$RCLONE_IMAGE" "$@"
}

# macOS의 bash 3.2는 EXIT 트랩이 있으면 set -u 오류로 죽어도 종료 코드가 0이 된다.
# 끝까지 갔을 때만 DONE=1로 두어, 그 밖의 종료는 모두 실패로 남긴다.
DONE=0
cleanup() {
  rm -rf "$TMP_DIR"
  rmdir "$LOCK_DIR" 2>/dev/null || true
  [ "$DONE" -eq 1 ] || exit 1
}

TODAY="$(TZ=Asia/Seoul date +%F)"
if [ "$(TZ=Asia/Seoul date +%H)" -lt "$BACKUP_HOUR" ]; then
  exit 0
fi

mkdir -p "$STATE_DIR"
if [ -n "$(find "$LOCK_DIR" -maxdepth 0 -mmin +120 2>/dev/null)" ]; then
  log "2시간이 지난 잠금을 버립니다."
  rmdir "$LOCK_DIR"
fi
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
  log "다른 백업이 실행 중입니다."
  exit 0
fi
TMP_DIR=""
trap cleanup EXIT
if [ "$(cat "$STATE_DIR/last-backup" 2>/dev/null || true)" = "$TODAY" ]; then
  DONE=1
  exit 0
fi

TMP_DIR="$(mktemp -d)"
DUMP="$TMP_DIR/nomat.sql.gz"
REMOTE="r2:$BUCKET/mysql/nomat-$TODAY.sql.gz"

load_env
export RCLONE_CONFIG_R2_TYPE=s3
export RCLONE_CONFIG_R2_PROVIDER=Cloudflare
export RCLONE_CONFIG_R2_ENDPOINT="$R2_ENDPOINT"
export RCLONE_CONFIG_R2_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID"
export RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY"
# 객체 권한만 가진 토큰은 버킷 확인·생성 요청이 거부될 수 있다.
export RCLONE_CONFIG_R2_NO_CHECK_BUCKET=true

db="$(docker ps -q --filter label=com.docker.swarm.service.name=nomat-data_db | head -1)"
if [ -z "$db" ]; then
  log "실패: 실행 중인 DB 컨테이너가 없습니다."
  exit 1
fi

log "백업 시작: $TODAY"
# shellcheck disable=SC2016
if ! docker exec "$db" sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysqldump -uroot \
    --single-transaction --quick --routines --triggers --events \
    --no-tablespaces --set-gtid-purged=OFF nomat' | gzip >"$DUMP"; then
  log "실패: 덤프 명령이 오류로 끝났습니다."
  exit 1
fi
last_line="$(gunzip -c "$DUMP" | tail -n 1)"
if [ "${last_line#-- Dump completed}" = "$last_line" ]; then
  log "실패: 덤프가 끝까지 기록되지 않았습니다."
  exit 1
fi

size="$(wc -c <"$DUMP" | tr -d ' ')"
remote_size=""
if rclone rcat --size "$size" "$REMOTE" <"$DUMP"; then
  remote_size="$(rclone size --json "$REMOTE" </dev/null | sed -n 's/.*"bytes":\([0-9]*\).*/\1/p' || true)"
fi
if [ "$remote_size" != "$size" ]; then
  log "실패: 업로드를 확인하지 못했습니다(로컬 $size, 원격 ${remote_size:-없음}). 원격 파일을 지웁니다."
  rclone deletefile "$REMOTE" </dev/null || true
  exit 1
fi

# node-exporter가 읽는 볼륨에 임시 파일로 쓴 뒤 이름을 바꿔, 쓰다 만 파일을 읽지 않게 한다.
docker run --rm -i -v nomat-metrics:/metrics alpine:3.22 \
  sh -c 'cat >/metrics/backup.prom.tmp && mv /metrics/backup.prom.tmp /metrics/backup.prom' <<EOF
# HELP nomat_backup_last_success_timestamp_seconds 마지막으로 성공한 MySQL 백업의 시각
# TYPE nomat_backup_last_success_timestamp_seconds gauge
nomat_backup_last_success_timestamp_seconds $(date +%s)
EOF
echo "$TODAY" >"$STATE_DIR/last-backup"
log "백업 완료: $REMOTE ($size 바이트)"
DONE=1
