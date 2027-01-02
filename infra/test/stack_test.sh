#!/usr/bin/env bash
# 스택 파일과 nginx 설정이 맥 미니 배포 규칙을 지키는지 확인한다.
# 사용법: stack_test.sh [data|app|nginx]   (인자가 없으면 모두)
# data, app 은 docker CLI만 쓰고(데몬 불필요), nginx 는 컨테이너를 한 번 띄운다.
set -euo pipefail

INFRA="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=infra/test/lib.sh
. "$INFRA/test/lib.sh"

# 렌더링된 스택 설정에서 services 아래 한 서비스의 블록만 꺼낸다.
service() {
  awk -v name="$2" '
    /^[^ ]/ { in_services = ($0 == "services:"); found = 0; next }
    in_services && /^  [^ ]/ { found = ($0 == "  " name ":"); next }
    in_services && found { print }
  ' <<<"$1"
}

service_names() {
  awk '/^[^ ]/ { s = ($0 == "services:"); next } s && /^  [^ ]/ { gsub(/[ :]/, ""); print }' <<<"$1" | sort | xargs
}

# 서비스가 참여한 네트워크 이름을 정렬해 한 줄로 출력한다.
service_networks() {
  service "$1" "$2" | awk '
    /^    [^ ]/ { n = ($0 == "    networks:"); next }
    n && /^      [^ ]/ { gsub(/[ :]/, ""); sub(/null$/, ""); print }
  ' | sort | xargs
}

test_data() {
  local out block name
  if ! out="$(docker stack config -c "$INFRA/data/compose.yml" 2>/dev/null)"; then
    not_ok "data: docker stack config 가 성공한다"
    return
  fi
  ok "data: docker stack config 가 성공한다"

  check_not "data: 포트를 publish하지 않는다" has "ports:" "$out"
  check_not "data: latest 태그가 없다" has ":latest" "$out"
  check_eq "data: 서비스는 db, elasticsearch, redis뿐이다" "db elasticsearch redis" "$(service_names "$out")"
  check "data: nomat-data 네트워크는 외부에서 만든 것이다" has "external: true" "$out"

  for name in db elasticsearch redis; do
    block="$(service "$out" "$name")"
    check "data/$name: dnsrr을 쓴다" has "endpoint_mode: dnsrr" "$block"
    check "data/$name: stop-first로 갱신한다" has "order: stop-first" "$block"
    check "data/$name: 항상 재시작한다" has "condition: any" "$block"
    check_not "data/$name: 재시작 횟수 상한이 없다" has "max_attempts" "$block"
    check "data/$name: healthcheck가 있다" has "healthcheck:" "$block"
    check_eq "data/$name: nomat-data 네트워크에만 붙는다" "nomat-data" "$(service_networks "$out" "$name")"
  done
  for name in nomat-db-data nomat-es-data nomat-redis-data; do
    check "data: 볼륨 이름 $name 이 고정되어 있다" has "name: $name" "$out"
  done
  for name in db elasticsearch; do
    check "data/$name: 종료를 60초 기다린다" has "stop_grace_period: 1m0s" "$(service "$out" "$name")"
  done

  block="$(service "$out" elasticsearch)"
  check "data/elasticsearch: ES JVM에서 SVE를 끈다" has "ES_JAVA_OPTS: -Xms512m -Xmx512m -XX:UseSVE=0" "$block"
  check "data/elasticsearch: CLI JVM에서 SVE를 끈다" has "CLI_JAVA_OPTS: -XX:UseSVE=0" "$block"
  check "data/elasticsearch: 메모리 한도가 2GB다" has 'memory: "2147483648"' "$block"
  check "data/elasticsearch: 설정을 Swarm config로 넣는다" has "source: elasticsearch_yml-1" "$block"
  check "data/redis: 디스크에 남긴다" has "appendonly" "$(service "$out" redis)"
  check_not "data: 데이터 스택의 Alloy 설정이 없다" test -e "$INFRA/data/alloy-config.alloy"
}

test_app() {
  local out block err
  if err="$(env -u NOMAT_TAG docker stack config -c "$INFRA/app/compose.yml" 2>&1 >/dev/null)"; then
    not_ok "app: NOMAT_TAG 없이는 실패한다"
  else
    check "app: NOMAT_TAG 없이는 실패한다" has "NOMAT_TAG" "$err"
  fi
  if ! out="$(NOMAT_TAG=test-tag docker stack config -c "$INFRA/app/compose.yml" 2>/dev/null)"; then
    not_ok "app: NOMAT_TAG가 있으면 성공한다"
    return
  fi
  ok "app: NOMAT_TAG가 있으면 성공한다"

  check_not "app: 포트를 publish하지 않는다" has "ports:" "$out"
  check_not "app: latest 태그가 없다" has ":latest" "$out"
  check_eq "app: 서비스 목록" "alloy cloudflared nginx node-exporter spring-app" "$(service_names "$out")"

  check_eq "app/spring-app: 네트워크" "backend nomat-data" "$(service_networks "$out" spring-app)"
  check_eq "app/nginx: 네트워크" "backend edge" "$(service_networks "$out" nginx)"
  check_eq "app/cloudflared: 네트워크" "edge observability" "$(service_networks "$out" cloudflared)"
  check_eq "app/alloy: 네트워크" "backend observability" "$(service_networks "$out" alloy)"
  check_eq "app/node-exporter: 네트워크" "observability" "$(service_networks "$out" node-exporter)"

  block="$(service "$out" spring-app)"
  check "app/spring-app: 요청한 태그를 쓴다" has "image: junroot0909/nomat:test-tag" "$block"
  check_not "app/spring-app: 재시작 횟수 상한이 없다" has "max_attempts" "$block"
  check "app/spring-app: 항상 재시작한다" has "condition: any" "$block"
  check "app/spring-app: 메모리 한도가 2GB다" has 'memory: "2147483648"' "$block"
  check "app/spring-app: 힙은 한도의 절반이다" has "JAVA_TOOL_OPTIONS: -XX:MaxRAMPercentage=50" "$block"
  check "app/spring-app: 실패하면 롤백한다" has "failure_action: rollback" "$block"

  block="$(service "$out" cloudflared)"
  check "app/cloudflared: 버전이 고정되어 있다" grep -qE 'image: cloudflare/cloudflared:[0-9]+\.[0-9]+\.[0-9]+$' <<<"$block"
  check "app/cloudflared: 자동 업데이트를 끈다" has "no-autoupdate" "$block"
  check "app/cloudflared: 메트릭 주소" has "0.0.0.0:2000" "$block"
  check "app/cloudflared: 새 연결을 먼저 맺는다" has "order: start-first" "$block"
  # 기본값(pause)이면 다음 배포 때 Swarm이 옛 태스크를 내리고 고장 난 버전만 남긴다.
  check "app/cloudflared: 실패하면 롤백한다" has "failure_action: rollback" "$block"
  check "app/cloudflared: 터널 연결로 헬스체크한다" grep -qE '^ +- ready$' <<<"$block"

  block="$(service "$out" nginx)"
  # 태그만 적으면 같은 태그가 다시 빌드될 때마다 무관한 배포에서 nginx가 교체되어 WebSocket이 끊긴다.
  check "app/nginx: 버전과 digest가 고정되어 있다" grep -qE 'image: nginx:[0-9]+\.[0-9]+\.[0-9]+-alpine@sha256:[0-9a-f]{64}$' <<<"$block"
  check "app/nginx: 새 태스크를 먼저 띄운다" has "order: start-first" "$block"
  check "app/nginx: 실패하면 롤백한다" has "failure_action: rollback" "$block"

  block="$(service "$out" node-exporter)"
  check "app/node-exporter: 버전이 고정되어 있다" has "image: prom/node-exporter:v1.9.1" "$block"
  check "app/node-exporter: textfile 폴더를 읽는다" has "collector.textfile.directory=/textfile" "$block"
  check "app/node-exporter: 지표 볼륨을 붙인다" has "target: /textfile" "$block"
  # 읽기 전용이면 기존 "Filesystem in ReadOnly" critical 알림이 계속 울린다
  check_not "app/node-exporter: 볼륨이 읽기 전용이 아니다" has "read_only: true" "$block"
  check "app: 지표 볼륨 이름이 고정되어 있다" has "name: nomat-metrics" "$out"

  check "app: nginx config 키를 올렸다" has "nginx_conf-6:" "$out"
  check "app: alloy config 키를 올렸다" has "alloy_config-4:" "$out"
}

test_nginx() {
  local conf="$INFRA/app/nginx.conf" image
  image="$(sed -nE 's/^ *image: (nginx:.*)$/\1/p' "$INFRA/app/compose.yml")"
  check "nginx: 새 공개 주소를 쓴다" grep -qE 'server_name +api-dev\.nomat\.live;' "$conf"
  check_not "nginx: /health와 /prometheus를 공개하지 않는다" grep -qE 'location.*/(health|prometheus)' "$conf"
  # 컨테이너 안에서 파일을 만들어, 마운트가 안 되는 경로에서도 동작하게 한다.
  # shellcheck disable=SC2016
  if docker run --rm -i --add-host nomat-back_spring-app:127.0.0.1 "$image" \
    sh -c 'cat >/etc/nginx/nginx.conf && nginx -t' <"$conf"; then
    ok "nginx: nginx -t 통과"
  else
    not_ok "nginx: nginx -t 통과"
  fi
}

if [ $# -eq 0 ]; then
  set -- data app nginx
fi
for target in "$@"; do
  "test_$target"
done
finish
