#!/usr/bin/env bash
# CI 배포 키가 실행할 수 있는 유일한 명령. authorized_keys에 다음과 같이 등록한다.
#   restrict,command="/Users/<사용자>/nomat/repo/infra/app/ci-entrypoint.sh" ssh-ed25519 ...
# 받는 값(SSH_ORIGINAL_COMMAND):
#   ping        접속과 Docker 응답만 확인한다. 아무것도 바꾸지 않는다.
#   (빈 값)      최신 develop의 설정으로 배포하고 실행 중인 이미지를 유지한다.
#   <커밋 SHA>   최신 develop의 설정으로 배포하고 이미지를 그 태그로 바꾼다.
set -euo pipefail
export LC_ALL=C

# git reset이 이 파일을 바꿔도 안전하도록, 전체를 함수로 읽은 뒤 실행한다.
main() {
  local app_dir request
  app_dir="$(cd "$(dirname "$0")" && pwd)"
  request="${SSH_ORIGINAL_COMMAND:-}"

  if [ "$request" != "ping" ] && [ -n "$request" ] && ! [[ "$request" =~ ^[0-9a-f]{40}$ ]]; then
    echo "허용되지 않은 요청입니다." >&2
    exit 1
  fi

  # shellcheck source=infra/common.sh
  . "$app_dir/../common.sh"

  if [ "$request" = "ping" ]; then
    docker version --format 'Docker {{.Server.Version}} 응답 확인'
    exit 0
  fi

  cd "$app_dir"
  git fetch origin develop
  git reset --hard origin/develop
  if [ -n "$request" ]; then
    exec "$app_dir/deploy.sh" "$request"
  fi
  exec "$app_dir/deploy.sh"
}

main
