#!/usr/bin/env bash
# infra/.env.example 의 키가 스택과 백업 스크립트가 쓰는 변수와 같은지, 런북에 필요한 절차가 있는지 확인한다.
set -euo pipefail

INFRA="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=infra/test/lib.sh
. "$INFRA/test/lib.sh"

EXAMPLE="$INFRA/.env.example"
RUNBOOK="$INFRA/runbook/mac-mini.md"

# NOMAT_TAG는 deploy.sh가 정하므로 .env에 두지 않는다.
# shellcheck disable=SC2016
used="$({
  grep -vE '^ *#' "$INFRA/app/compose.yml" "$INFRA/data/compose.yml" -h | grep -oE '\$\{[A-Z0-9_]+' | tr -d '${'
  grep -oE '"\$R2_[A-Z_]+' "$INFRA/backup/backup-mysql.sh" | tr -d '"$'
} | grep -vx NOMAT_TAG | sort -u)"
listed="$(grep -oE '^[A-Z0-9_]+=' "$EXAMPLE" 2>/dev/null | tr -d = | sort || true)"
check_eq ".env.example의 키가 쓰는 변수와 같다" "$used" "$listed"

# 비밀값 자리는 비워 둔다.
check_not "비밀값이 들어 있지 않다" grep -qE "^[A-Z0-9_]*(PASSWORD|SECRET|TOKEN|KEY|KEY_ID)='[^']+'" "$EXAMPLE"
check_not "모든 값이 작은따옴표로 감싸여 있다(예외 없음)" grep -qE "^[A-Z0-9_]+=([^']|$)" "$EXAMPLE"

for title in "초기 설정" "DNS 이전" "리허설" "전환" "병합 전 되돌리기" "병합 후 되돌리기" "백업 복원" \
  "DB 접속" "계획된 재시작" "유령 방 정리" "도난" "AWS 정리" "공개 주소가 응답하지 않을 때"; do
  check "런북에 '$title' 절이 있다" grep -qE "^##+ .*$title" "$RUNBOOK"
done
finish
