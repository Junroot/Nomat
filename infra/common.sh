# shellcheck shell=bash
# 맥 미니에서 도는 배포·백업 스크립트의 공통 환경. 직접 실행하지 않고 source 로 읽는다.

# 비대화형 SSH와 launchd의 PATH에는 docker가 없다.
export PATH="$PATH:/usr/local/bin"
# Docker Desktop의 기본 설정은 키체인을 쓰는데, SSH 세션에서는 키체인이 잠겨 있다.
export DOCKER_CONFIG="$HOME/nomat/docker-config"
export DOCKER_HOST="unix://$HOME/.docker/run/docker.sock"

# ~/nomat/.env 의 값을 환경변수로 내보낸다. 값은 작은따옴표로 감싸 두어야 그대로 전달된다.
load_env() {
  local file="$HOME/nomat/.env"
  if [ ! -f "$file" ]; then
    echo "$file 이 없습니다." >&2
    return 1
  fi
  set -a
  # shellcheck disable=SC1090
  . "$file"
  set +a
}
