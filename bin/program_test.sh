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
  expected_calls=$'@launched:tests.results_per_test\ttests.task_ids\tprograms.stdout\tprograms.structured_errors program_started:0 can_move:4 move:4 can_move:4 move:4 can_move:4 turn_left:5'

  if [[ "${calls[*]}" != "${expected_calls}" || "${code}" != "$2" || "${output}" != "$3" ]]; then
    echo "run-program.sh failed with the reply '$1' to turn_left"
    echo "  calls:     ${calls[*]}"
    echo "  exit code: ${code} (expected $2)"
    echo "  output:    ${output}"
    cat "${dir}/error_log"
    failures=$((failures + 1))
  fi
}

# Runs main.exs ($1) with every call answered "ok", and checks the error events
# it sends ($2) and the exit code ($3).
check_errors() {
  local dir events="" code
  dir=$(mktemp -d /tmp/program_XXXXXXXXXX)
  cp program_test/maze/* "${dir}"
  printf '%s' "$1" > "${dir}/main.exs"
  mkfifo "${dir}/calls" "${dir}/replies"

  INTEROP_CALLS="${dir}/calls" INTEROP_REPLIES="${dir}/replies" \
    bin/run-program.sh "${dir}" > "${dir}/output" 2> "${dir}/error_log" &

  exec 4<> "${dir}/replies" 3< "${dir}/calls"
  while IFS= read -r line <&3; do
    case "${line}" in
      @error*) events+="${line}"$'\n' ;;
      @*) ;;
      *) printf 'ok\n' >&4 ;;
    esac
  done
  exec 3<&- 4>&-

  wait $!
  code=$?
  if [[ "${events}" != "$2" || "${code}" != "$3" ]]; then
    echo "run-program.sh sent the wrong errors for:"
    echo "$1"
    echo "  events:    $(printf '%q' "${events}")"
    echo "  expected:  $(printf '%q' "$2")"
    echo "  exit code: ${code} (expected $3)"
    cat "${dir}/error_log"
    failures=$((failures + 1))
  fi
}

run_program "ok" 0 $'Starting\nFinished'
run_program "done" 0 "Starting"
run_program $'error\tYou walked into a wall' 1 "Starting"

check_errors $'import Maze\n\nmove()\nif can_move?() do\n  move(\nend\n' \
  $'@error_raised\tsyntax\t5\tMismatchedDelimiterError\tunexpected reserved word: end\tfile\tmain.exs\tstart_column\t7\traw\t** (MismatchedDelimiterError) mismatched delimiter found on main.exs:6:1:\\n    error: unexpected reserved word: end\\n    │\\n  5 │   move(\\n    │       └ unclosed delimiter\\n  6 │ end\\n    │ └ mismatched closing delimiter (expected ")")\\n    │\\n    └─ main.exs:6:1\n' 1

check_errors $'import Maze\n\nmove()\njump()\n' \
  $'@error_raised\tcompile\t4\tCompileError\tundefined function jump/0 (there is no such import)\tfile\tmain.exs\tstart_column\t1\traw\terror: undefined function jump/0 (there is no such import)\\n└─ main.exs:4:1\n' 1

check_errors $'import Maze\n\ndefmodule Walker do\n  def steps_left(walls), do: div(10, walls)\n\n  def walk do\n    move()\n    steps = steps_left(0)\n    steps + 1\n  end\nend\n\nWalker.walk()\n' \
  $'@error_raised\truntime\t4\tArithmeticError\tbad argument in arithmetic expression\tfile\tmain.exs\traw\t** (ArithmeticError) bad argument in arithmetic expression\\n    :erlang.div(10, 0)\\n    main.exs:4: Walker.steps_left/1\\n    main.exs:8: Walker.walk/0\\n    main.exs:13: (file)\n@error_frame_added\t4\tmain.exs\tWalker.steps_left/1\n@error_frame_added\t8\tmain.exs\tWalker.walk/0\n@error_frame_added\t13\tmain.exs\t\n' 1

check_errors $'import Maze\n\ntry do\n  raise "caught"\nrescue\n  _ -> :ok\nend\n\nthrow("a\\tb\\nc\\\\d")\n' \
  $'@error_raised\truntime\t9\tthrow\t"a\\\\tb\\\\nc\\\\\\\\d"\tfile\tmain.exs\traw\t** (throw) "a\\\\tb\\\\nc\\\\\\\\d"\\n    main.exs:9: (file)\n@error_frame_added\t9\tmain.exs\t\n' 1

check_errors $'import Maze\n\nmove()\nexit(:normal)\n' "" 0

if (( failures > 0 )); then
  exit 1
fi
echo "run-program.sh passed"
