#!/usr/bin/env bash
# RF4: .env 값의 특수문자가 deploy.sh → docker stack 의 변수 치환을 거쳐도 그대로인지 확인한다.
# `stack deploy`만 실제 docker CLI의 `stack config`로 바꿔, 진짜 치환 결과를 YAML로 읽는다(데몬 불필요).
set -euo pipefail

INFRA="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=infra/test/lib.sh
. "$INFRA/test/lib.sh"

WORK="$(mktemp -d)"
cleanup() { rm -rf "$WORK"; }
mkdir -p "$WORK/bin" "$WORK/home/nomat"
REAL_DOCKER="$(command -v docker)"
export REAL_DOCKER WORK

cat >"$WORK/bin/docker" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
case "$*" in
  "stack deploy "*)
    stack="${*: -1}"
    "$REAL_DOCKER" stack config -c compose.yml >"$WORK/$stack.yml" ;;
  "service inspect "*UpdateStatus*) ;;
  "service inspect "*) echo "junroot0909/nomat:sha" ;;
  "service ps "*) echo "junroot0909/nomat:sha Running 1 minute ago" ;;
  "stack services "*) echo "nomat-back_spring-app 1/1" ;;
esac
FAKE
printf '#!/bin/sh\n' >"$WORK/bin/sleep"
chmod +x "$WORK/bin/docker" "$WORK/bin/sleep"

# shellcheck disable=SC2016
VALUE='p w$HOME$$x${DB_URL}#h&a"q\b`id`%s'
{
  echo "DB_URL='db:3306'"
  for key in DB_PASSWORD DB_ROOT_PASSWORD ELASTIC_PASSWORD JWT_KEY CLOUDFLARE_TUNNEL_TOKEN; do
    echo "$key='$VALUE'"
  done
} >"$WORK/home/nomat/.env"

# value <스택> <서비스> <환경변수>
value() {
  ruby -ryaml -e 'print YAML.load(File.read(ARGV[0]))["services"][ARGV[1]]["environment"][ARGV[2]]' \
    "$WORK/$1.yml" "$2" "$3"
}

check "앱 스택 배포가 성공한다" env HOME="$WORK/home" PATH="$WORK/bin:$PATH" "$INFRA/app/deploy.sh" sha
check "데이터 스택 배포가 성공한다" env HOME="$WORK/home" PATH="$WORK/bin:$PATH" "$INFRA/data/deploy.sh"
if [ -s "$WORK/nomat-back.yml" ] && [ -s "$WORK/nomat-data.yml" ]; then
  check_eq "앱 DB 비밀번호" "$VALUE" "$(value nomat-back spring-app SPRING_DATASOURCE_PASSWORD)"
  check_eq "JWT 키" "$VALUE" "$(value nomat-back spring-app JWT_KEY)"
  check_eq "터널 토큰" "$VALUE" "$(value nomat-back cloudflared TUNNEL_TOKEN)"
  check_eq "MySQL root 비밀번호" "$VALUE" "$(value nomat-data db MYSQL_ROOT_PASSWORD)"
  check_eq "Elasticsearch 비밀번호" "$VALUE" "$(value nomat-data elasticsearch ELASTIC_PASSWORD)"
  check_eq "다른 변수도 정상 치환된다" "jdbc:mysql://db:3306/nomat" "$(value nomat-back spring-app SPRING_DATASOURCE_URL)"
else
  not_ok "치환 결과가 만들어진다"
fi
finish
