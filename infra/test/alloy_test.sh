#!/usr/bin/env bash
# Alloy 설정을 실제 컨테이너로 확인한다. Grafana Cloud 대신 loki.echo로 받아,
#   - 앱·데이터 스택의 로그가 각각 한 번만, 맞는 app 라벨로 수집되는지
#   - 다른 컨테이너의 로그는 수집되지 않는지
#   - spring-app이 네트워크 두 개에 붙어도 backend 타깃 하나만 남는지
# 를 본다. 로컬 Docker가 필요하고, 만든 컨테이너와 네트워크는 끝나면 지운다.
set -euo pipefail

INFRA="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=infra/test/lib.sh
. "$INFRA/test/lib.sh"

CONF="$INFRA/app/alloy-config.alloy"
IMAGE=grafana/alloy:v1.10.0
PREFIX="nomat-test-$$"

check "alloy: 문법(alloy fmt)" docker run --rm -i "$IMAGE" fmt - <"$CONF"
check "alloy: external label이 mac-mini다" grep -qE '^ +node += "mac-mini",' "$CONF"
check "alloy: node-exporter의 instance가 mac-mini다" grep -qE '"node-exporter:9100", "instance" = "mac-mini"' "$CONF"
check_not "alloy: 옛 노드 라벨이 없다" grep -qE '(node|"instance") += "(app|data)"' "$CONF"
check "alloy: cloudflared를 scrape한다" grep -qF '"cloudflared:2000"' "$CONF"
check "alloy: cloudflared 지표를 제한한다" grep -qF 'cloudflared_tunnel_ha_connections|up' "$CONF"
# 정적 검사가 틀리면 컨테이너를 띄우지 않는다(걸러지지 않은 다른 컨테이너의 로그를 읽지 않게).
[ "$FAILURES" -eq 0 ] || finish

cleanup() {
  docker rm -f "$PREFIX-alloy" "$PREFIX-back" "$PREFIX-data" "$PREFIX-other" >/dev/null 2>&1 || true
  docker network rm "$PREFIX-a" "$PREFIX-backend" >/dev/null 2>&1 || true
}

# 이름순으로 backend보다 앞서는 네트워크를 함께 붙여, 첫 네트워크만 고르는 기본 동작을 드러낸다.
docker network create "$PREFIX-a" >/dev/null
docker network create "$PREFIX-backend" >/dev/null

# start <이름> <스택 이름> <서비스 이름>
start() {
  docker create --name "$PREFIX-$1" --network "$PREFIX-a" \
    --label "com.docker.stack.namespace=$2" \
    --label "com.docker.swarm.service.name=$3" \
    alpine:3.22 sh -c "sleep 8; echo '{\"level\":\"INFO\",\"message\":\"line-from-$1\"}'; sleep 300" >/dev/null
  docker network connect "$PREFIX-backend" "$PREFIX-$1"
  docker start "$PREFIX-$1" >/dev/null
}
start back nomat-back nomat-back_spring-app
start data nomat-data nomat-data_db
start other someone-else someone-else_web

docker run -d --name "$PREFIX-alloy" --entrypoint sleep \
  -v /var/run/docker.sock:/var/run/docker.sock:ro \
  -e GRAFANA_CLOUD_LOKI_URL=http://127.0.0.1:9/loki -e GRAFANA_CLOUD_LOKI_USER=x \
  -e GRAFANA_CLOUD_MIMIR_URL=http://127.0.0.1:9/mimir -e GRAFANA_CLOUD_MIMIR_USER=x \
  -e GRAFANA_CLOUD_API_TOKEN=x "$IMAGE" 3600 >/dev/null
# 송신만 loki.echo로 바꾸고 네트워크 이름만 테스트용으로 맞춘다. 나머지는 실제 설정 그대로다.
{
  sed -e 's/loki\.write\.grafana_cloud\.receiver/loki.echo.test.receiver/' \
    -e "s/regex         = \"backend\"/regex         = \"$PREFIX-backend\"/" "$CONF"
  echo 'loki.echo "test" {}'
} | docker exec -i "$PREFIX-alloy" sh -c 'cat >/tmp/config.alloy'
docker exec -d "$PREFIX-alloy" sh -c \
  'alloy run --storage.path=/tmp/data /tmp/config.alloy >/tmp/alloy.log 2>&1'

LOG=""
for _ in $(seq 1 40); do
  LOG="$(docker exec "$PREFIX-alloy" cat /tmp/alloy.log 2>/dev/null || true)"
  if has "line-from-back" "$LOG" && has "line-from-data" "$LOG"; then break; fi
  sleep 2
done
sleep 6 # 중복이 있다면 뒤늦게 도착할 시간
LOG="$(docker exec "$PREFIX-alloy" cat /tmp/alloy.log)"

entries() { grep -F "line-from-$1" <<<"$LOG" || true; }
count() { entries "$1" | grep -c . || true; }

check_eq "alloy: 앱 로그는 한 번만 수집된다" 1 "$(count back)"
check_eq "alloy: 데이터 로그는 한 번만 수집된다" 1 "$(count data)"
check_eq "alloy: 다른 컨테이너 로그는 수집하지 않는다" 0 "$(count other)"
check "alloy: 앱 로그의 app 라벨" has 'app=\"nomat-back\"' "$(entries back)"
check "alloy: 데이터 로그의 app 라벨" has 'app=\"nomat-data\"' "$(entries data)"
check "alloy: 로그의 node 라벨" has 'node=\"mac-mini\"' "$(entries back)"

TARGETS="$(docker run --rm --network "container:$PREFIX-alloy" alpine:3.22 \
  wget -qO- http://127.0.0.1:12345/api/v0/web/components/discovery.relabel.spring_app)"
check_eq "alloy: spring-app scrape 타깃은 하나다" 1 "$(grep -oE '([0-9]+\.){3}[0-9]+:8081' <<<"$TARGETS" | sort -u | grep -c . || true)"
check "alloy: scrape 타깃이 backend 네트워크다" has "$PREFIX-backend" "$TARGETS"

if [ "$FAILURES" -ne 0 ]; then
  grep -vF 'component_id=loki.echo.test' <<<"$LOG" | tail -20
fi
finish
