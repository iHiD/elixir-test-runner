#!/usr/bin/env bash

# Synopsis:
# Test bin/run-program.sh by standing in for its caller.
# It makes the two named pipes, runs the program in program_test/maze,
# answers each call, and checks the calls, the output and the exit code.

# Example:
# ./bin/program_test.sh

set -uo pipefail

failures=0

# $1: the reply to turn_left
# $2: the expected exit code
# $3: the expected output
run_program() {
  local dir calls=() moves=0 name line code output expected_calls
  dir=$(mktemp -d /tmp/program_XXXXXXXXXX)
  cp program_test/maze/* "${dir}"
  mkfifo "${dir}/calls" "${dir}/replies"

  INTEROP_CALLS="${dir}/calls" INTEROP_REPLIES="${dir}/replies" \
    bin/run-program.sh "${dir}" > "${dir}/output" 2> "${dir}/error_log" &

  exec 3< "${dir}/calls" 4> "${dir}/replies"
  while IFS=$'\t' read -r name line <&3; do
    calls+=("${name}:${line}")
    case "${name}" in
      @*)
        ;;
      can_move)
        if (( moves < 2 )); then printf 'ok\ttrue\n' >&4; else printf 'ok\tfalse\n' >&4; fi
        ;;
      move)
        moves=$((moves + 1))
        printf 'ok\n' >&4
        ;;
      turn_left)
        printf '%s\n' "$1" >&4
        ;;
      *)
        printf 'ok\n' >&4
        ;;
    esac
  done
  exec 3<&- 4>&-

  wait $!
  code=$?
  output=$(cat "${dir}/output")
  expected_calls=$'@launched:tests.results_per_test\ttests.task_ids\tprograms.stdout program_started:0 can_move:4 move:4 can_move:4 move:4 can_move:4 turn_left:5'

  if [[ "${calls[*]}" != "${expected_calls}" || "${code}" != "$2" || "${output}" != "$3" ]]; then
    echo "run-program.sh failed with the reply '$1' to turn_left"
    echo "  calls:     ${calls[*]}"
    echo "  exit code: ${code} (expected $2)"
    echo "  output:    ${output}"
    cat "${dir}/error_log"
    failures=$((failures + 1))
  fi
}

run_program "ok" 0 $'Starting\nFinished'
run_program "done" 0 "Starting"
run_program $'error\tYou walked into a wall' 1 "Starting"

if (( failures > 0 )); then
  exit 1
fi
echo "run-program.sh passed"
