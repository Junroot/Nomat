#!/usr/bin/env bash
# 데이터 스택(nomat-data)을 배포한다. CI가 아니라 사람이 실행한다.
# 정의가 바뀐 서비스는 멈췄다가 다시 뜨므로 점검 시간에 실행한다.
set -euo pipefail

DATA_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=infra/common.sh
. "$DATA_DIR/../common.sh"

load_env
cd "$DATA_DIR"
docker stack deploy --detach=true --prune -c compose.yml nomat-data
docker stack services nomat-data
