#!/usr/bin/env bash
# MySQL의 playlist 테이블로 Elasticsearch의 playlist-v2 인덱스를 다시 채운다.
# 플레이리스트 쓰기가 없는 동안에만 실행한다(색인 중 바뀐 내용은 반영되지 않는다).
#
# 컨테이너는 기본으로 nomat-data 스택에서 찾는다. 다른 곳에서는 이름을 지정한다.
#   DB_CONTAINER=db ES_CONTAINER=elasticsearch ./reindex-playlist.sh
set -euo pipefail

INDEX=playlist-v2

stack_container() {
  docker ps -q --filter "label=com.docker.swarm.service.name=nomat-data_$1" | head -1
}
DB_CONTAINER="${DB_CONTAINER:-$(stack_container db)}"
ES_CONTAINER="${ES_CONTAINER:-$(stack_container elasticsearch)}"
if [ -z "$DB_CONTAINER" ] || [ -z "$ES_CONTAINER" ]; then
  echo "db 또는 elasticsearch 컨테이너를 찾지 못했습니다." >&2
  exit 1
fi

# 비밀번호는 컨테이너 안의 환경변수에서 읽어 명령 인자에 드러나지 않게 한다.
# --raw가 없으면 mysql이 역슬래시를 한 번 더 이스케이프해 JSON이 깨진다.
query() {
  # shellcheck disable=SC2016
  docker exec "$DB_CONTAINER" sh -c \
    'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql -uroot --default-character-set=utf8mb4 --batch --raw --skip-column-names nomat -e "$1"' \
    _ "$1"
}

# es <경로> [curl 옵션...] : 본문은 표준 입력으로 받는다.
es() {
  local path="$1"
  shift
  # shellcheck disable=SC2016
  docker exec -i "$ES_CONTAINER" bash -c '
    password="${ELASTIC_PASSWORD//\\/\\\\}"
    password="${password//\"/\\\"}"
    path="$1"
    shift
    exec curl -sS -K <(printf "user = \"elastic:%s\"\n" "$password") "$@" "http://localhost:9200/$path"
  ' _ "$path" "$@"
}

# 인덱스는 앱이 기동할 때 nori 설정과 함께 만든다. 없는 상태에서 문서를 넣으면
# 기본 분석기로 자동 생성되어 한국어 검색이 깨지므로, 여기서 멈춘다.
status="$(es "$INDEX" -o /dev/null -w '%{http_code}' </dev/null)"
if [ "$status" != 200 ]; then
  echo "$INDEX 인덱스를 확인하지 못했습니다(HTTP $status). 앱을 먼저 한 번 기동하세요." >&2
  exit 1
fi

es "$INDEX/_delete_by_query?refresh=true&conflicts=proceed" --fail -o /dev/null \
  -H 'Content-Type: application/json' --data-binary @- <<<'{"query":{"match_all":{}}}'

rows="$(query 'SELECT COUNT(*) FROM playlist')"
if [ "$rows" -gt 0 ]; then
  result="$(query "
    SELECT CONCAT(
      JSON_OBJECT('index', JSON_OBJECT('_id', CAST(id AS CHAR))), '\n',
      JSON_OBJECT('id', id, 'title', title, 'description', description, '_class', 'playlist'))
    FROM playlist ORDER BY id" |
    es "$INDEX/_bulk?refresh=true&filter_path=errors,items.*.error" --fail \
      -H 'Content-Type: application/x-ndjson' --data-binary @-)"
  if [ "$result" != '{"errors":false}' ]; then
    echo "색인 중 오류가 났습니다: $(head -c 2000 <<<"$result")" >&2
    exit 1
  fi
fi

count="$(es "$INDEX/_count?filter_path=count" --fail </dev/null | tr -cd '0-9')"
if [ "$count" != "$rows" ]; then
  echo "문서 수($count)가 playlist 행 수($rows)와 다릅니다." >&2
  exit 1
fi
echo "$INDEX 색인 완료: ${count}건"
