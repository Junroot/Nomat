# shellcheck shell=bash
# infra/test/*_test.sh 가 함께 쓰는 검사 함수. 직접 실행하지 않고 source 로 읽는다.

FAILURES=0
FINISHED=0

# 테스트가 만든 것을 지우는 함수. 필요한 테스트가 다시 정의한다.
cleanup() { :; }

# macOS의 bash 3.2는 EXIT 트랩이 있으면 set -u 오류로 죽어도 종료 코드가 0이 된다.
# finish까지 가지 못한 테스트가 통과로 보이지 않게 여기서 실패로 바꾼다.
on_exit() {
  cleanup
  if [ "$FINISHED" -ne 1 ]; then
    echo "테스트가 중간에 끝났습니다." >&2
    exit 1
  fi
}
trap on_exit EXIT

ok() {
  printf 'ok   - %s\n' "$1"
}

not_ok() {
  printf 'FAIL - %s\n' "$1"
  FAILURES=$((FAILURES + 1))
}

# check <설명> <명령...> : 명령이 성공해야 통과
check() {
  local name="$1"
  shift
  if "$@" >/dev/null 2>&1; then ok "$name"; else not_ok "$name"; fi
}

# check_not <설명> <명령...> : 명령이 실패해야 통과
check_not() {
  local name="$1"
  shift
  if "$@" >/dev/null 2>&1; then not_ok "$name"; else ok "$name"; fi
}

# check_eq <설명> <기대값> <실제값>
check_eq() {
  if [ "$2" = "$3" ]; then
    ok "$1"
  else
    not_ok "$1"
    printf '       기대: %s\n       실제: %s\n' "$2" "$3"
  fi
}

# has <고정 문자열> <텍스트>
has() {
  grep -qF -- "$1" <<<"$2"
}

finish() {
  FINISHED=1
  if [ "$FAILURES" -ne 0 ]; then
    printf '%s개 실패\n' "$FAILURES"
    exit 1
  fi
  echo "모두 통과"
}
