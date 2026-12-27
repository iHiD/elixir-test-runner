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
    case "${name}" in
      @line_started|@variable_changed)
        continue
        ;;
    esac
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
  expected_calls=$'@launched:tests.results_per_test\ttests.task_ids\tprograms.stdout\tprograms.executed_lines program_started:0 can_move:4 move:4 can_move:4 move:4 can_move:4 turn_left:5'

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

# $1: the program's main.exs
# $2: the expected lines on the calls pipe, after @launched, or nothing to leave them in traced_calls unchecked
# Answers every call with "ok", or "ok<TAB>true" for can_move.
trace_program() {
  local dir line calls="" expected
  dir=$(mktemp -d /tmp/program_XXXXXXXXXX)
  cp program_test/maze/* "${dir}"
  printf '%s' "$1" > "${dir}/main.exs"
  mkfifo "${dir}/calls" "${dir}/replies"

  INTEROP_CALLS="${dir}/calls" INTEROP_REPLIES="${dir}/replies" \
    bin/run-program.sh "${dir}" > "${dir}/output" 2> "${dir}/error_log" &

  exec 3< "${dir}/calls" 4> "${dir}/replies"
  IFS= read -r line <&3
  while IFS= read -r line <&3; do
    calls+="${line}"$'\n'
    case "${line}" in
      @*) ;;
      can_move*) printf 'ok\ttrue\n' >&4 ;;
      *) printf 'ok\n' >&4 ;;
    esac
  done
  exec 3<&- 4>&-
  wait $!
  traced_calls="${calls}"

  if [[ -n "$2" && "${calls}" != "$2" ]]; then
    echo "run-program.sh sent the wrong lines for:"
    echo "$1"
    echo "  expected: $(printf '%q' "$2")"
    echo "  got:      $(printf '%q' "${calls}")"
    cat "${dir}/error_log"
    failures=$((failures + 1))
  fi
}

trace_program $'import Maze\n\ndefmodule Walker do\n  def walk(steps) do\n    for i <- 1..steps do\n      move()\n    end\n    steps\n  end\n\n  def turn do\n    turns = 0\n    turn_left()\n    turns = turns + 1\n  end\nend\n\nwalked = Walker.walk(2)\nWalker.turn()\nwalked = walked + 1\n' \
  $'program_started\t0\n@line_started\t1\n@line_started\t3\n@line_started\t18\n@line_started\t5\n@variable_changed\t5\tsteps\t2\n@variable_changed\t5\ti\t1\n@line_started\t6\nmove\t6\n@line_started\t5\n@variable_changed\t5\ti\t2\n@line_started\t6\nmove\t6\n@line_started\t8\n@variable_changed\t18\twalked\t2\n@line_started\t19\n@line_started\t12\n@variable_changed\t12\tturns\t0\n@line_started\t13\nturn_left\t13\n@line_started\t14\n@variable_changed\t14\tturns\t1\n@line_started\t20\n@variable_changed\t20\twalked\t3\n'

trace_program $'import Maze\n\nlabel =\n  if can_move?() do\n    word = "a\\tb"\n    word\n  else\n    :closed\n  end\n\nsquares = Enum.map(1..2, fn n -> n * n end)\nIO.puts([label | squares])\n' \
  $'program_started\t0\n@line_started\t1\n@line_started\t3\ncan_move\t4\n@line_started\t5\n@variable_changed\t5\tword\t"a\\\\tb"\n@line_started\t6\n@variable_changed\t3\tlabel\t"a\\\\tb"\n@line_started\t11\n@variable_changed\t11\tn\t1\n@variable_changed\t11\tn\t2\n@variable_changed\t11\tsquares\t[1, 4]\n@line_started\t12\n'

trace_program $'defmodule Count do\n  def up(n, count) when n > 0 do\n    count = count + 1\n    up(n - 1, count)\n  end\n\n  def up(_, count), do: count\nend\n\nCount.up(6000, 0)\n' \
  ""
if [[ "$(grep -c '^@line_started' <<< "${traced_calls}")" != 10000 || "${traced_calls}" != *$'\n@lines_stopped\t3\n' ]]; then
  echo "run-program.sh didn't stop sending lines after 10,000: $(grep -c "^@line_started" <<< "${traced_calls}") lines, ending $(tail -n 2 <<< "${traced_calls}" | tr "\t\n" "  ")"
  failures=$((failures + 1))
fi

if (( failures > 0 )); then
  exit 1
fi
echo "run-program.sh passed"
