#!/usr/bin/env bash
# infra/data/reindex-playlist.sh 를 실제 MySQL·Elasticsearch 컨테이너로 확인한다.
# 로컬 Docker가 필요하고(2GB 정도의 여유 메모리), 만든 컨테이너는 끝나면 지운다.
set -euo pipefail

INFRA="$(cd "$(dirname "$0")/.." && pwd)"
BACK="$INFRA/../back/src/main/resources"
# shellcheck source=infra/test/lib.sh
. "$INFRA/test/lib.sh"

if [ ! -x "$INFRA/data/reindex-playlist.sh" ]; then
  not_ok "reindex-playlist.sh 가 있다"
  finish
fi

DB_CONTAINER="nomat-test-db-$$"
ES_CONTAINER="nomat-test-es-$$"
export DB_CONTAINER ES_CONTAINER
cleanup() { docker rm -f "$DB_CONTAINER" "$ES_CONTAINER" >/dev/null 2>&1 || true; }

docker run -d --name "$DB_CONTAINER" -e MYSQL_ROOT_PASSWORD='r$ "t' -e MYSQL_DATABASE=nomat mysql:8.0.39 >/dev/null
docker run -d --name "$ES_CONTAINER" -e discovery.type=single-node -e ELASTIC_PASSWORD='e$ "\s' \
  -e xpack.security.http.ssl.enabled=false -e ES_JAVA_OPTS='-Xms512m -Xmx512m' \
  junroot0909/elasticsearch-nori:9.0.4 >/dev/null

mysql_exec() {
  # shellcheck disable=SC2016
  docker exec -i "$DB_CONTAINER" sh -c \
    'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql -uroot -h127.0.0.1 --default-character-set=utf8mb4 nomat'
}
# es <메서드> <경로> : 본문은 표준 입력
es() {
  docker exec -i "$ES_CONTAINER" curl -sS -u 'elastic:e$ "\s' -H 'Content-Type: application/json' \
    -X "$1" "http://localhost:9200/$2" --data-binary @-
}
# es_get <경로> : 본문을 받지 않는 조회
es_get() {
  docker exec "$ES_CONTAINER" curl -sS -u 'elastic:e$ "\s' "http://localhost:9200/$1"
}
search_ids() {
  printf '{"query":{"match":{"title":"%s"}},"_source":["id"]}' "$1" | es POST playlist-v2/_search |
    grep -oE '"_id":"[0-9]+"' | grep -oE '[0-9]+' | sort -n | xargs
}

for _ in $(seq 1 60); do
  if echo 'SELECT 1' | mysql_exec >/dev/null 2>&1 && es_get _cluster/health >/dev/null 2>&1; then break; fi
  sleep 2
done

mysql_exec <"$BACK/db/migration/V1__create_table_room.sql"
sed -n '/CREATE TABLE IF NOT EXISTS playlist$/,/;/p' "$BACK/db/migration/V4__create_table_playlist.sql" | mysql_exec
mysql_exec <<'SQL'
INSERT INTO playlist VALUES
 (1, '여름 노래 모음', '한글 설명', 1, NOW(), 1, NOW()),
 (2, '큰따옴표 "인용" 와 \\ 역슬래시', '첫 줄\n둘째 줄\t탭', 1, NOW(), 1, NOW()),
 (3, '이모지 🎵 겨울 노래', '작은따옴표 \' 와 🎉', 1, NOW(), 1, NOW());
SQL

check_not "인덱스가 없으면 실패한다" "$INFRA/data/reindex-playlist.sh"
check "실패하면서 인덱스를 자동으로 만들지 않는다" has '"status":404' "$(es_get playlist-v2)"

# 앱이 기동할 때 만드는 것과 같은 nori 설정과 매핑
{
  printf '{"settings":'
  cat "$BACK/elasticsearch/playlist-settings.json"
  printf ',"mappings":{"properties":{"title":{"type":"text","analyzer":"korean_analyzer"},"description":{"type":"text","analyzer":"korean_analyzer"}}}}'
} | es PUT playlist-v2 >/dev/null
echo '{"id":99,"title":"지워질 문서","description":"","_class":"playlist"}' | es PUT 'playlist-v2/_doc/99?refresh=true' >/dev/null

check "색인이 성공한다" "$INFRA/data/reindex-playlist.sh"
check "문서 수가 행 수와 같다" has '"count":3' "$(es_get playlist-v2/_count)"
check "두 번 실행해도 성공한다" "$INFRA/data/reindex-playlist.sh"
check "두 번 실행해도 문서 수가 같다" has '"count":3' "$(es_get playlist-v2/_count)"
check_eq "한국어 검색: 노래" "1 3" "$(search_ids 노래)"
check_eq "한국어 검색: 여름" "1" "$(search_ids 여름)"
check_eq "남아 있던 문서는 지워진다" "" "$(search_ids 지워질)"

DOC="$(es_get playlist-v2/_doc/2)"
check "따옴표와 역슬래시가 그대로다" has '"title":"큰따옴표 \"인용\" 와 \\ 역슬래시"' "$(tr -s ' ' <<<"$DOC" | sed 's/": /":/g')"
check "줄바꿈과 탭이 그대로다" has '첫 줄\n둘째 줄\t탭' "$DOC"
check "타입 정보가 있다" grep -qE '"_class": ?"playlist"' <<<"$DOC"
check "id는 숫자다" grep -qE '"id": ?2[,}]' <<<"$DOC"
check "이모지가 그대로다" has '🎵' "$(es_get playlist-v2/_doc/3)"

echo 'DELETE FROM playlist' | mysql_exec
check "플레이리스트가 없어도 성공한다" "$INFRA/data/reindex-playlist.sh"
check "플레이리스트가 없으면 문서도 없다" has '"count":0' "$(es_get playlist-v2/_count)"
finish
