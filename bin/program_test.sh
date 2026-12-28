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
# $3: the expected prints, one "line:text" per line
run_program() {
  local dir calls=() prints="" moves=0 name line code output expected_calls
  dir=$(mktemp -d /tmp/program_XXXXXXXXXX)
  cp program_test/maze/* "${dir}"
  mkfifo "${dir}/calls" "${dir}/replies"

  INTEROP_CALLS="${dir}/calls" INTEROP_REPLIES="${dir}/replies" \
    bin/run-program.sh "${dir}" > "${dir}/output" 2> "${dir}/error_log" &

  exec 3< "${dir}/calls" 4> "${dir}/replies"
  while IFS=$'\t' read -r name line <&3; do
    if [[ "${name}" == "@stdout_written" ]]; then
      prints+="${line/$'\t'/:}"$'\n'
      continue
    fi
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
  expected_calls=$'@launched:tests.results_per_test\ttests.task_ids\tprograms.stdout\tprograms.stdout_per_line program_started:0 can_move:4 move:4 can_move:4 move:4 can_move:4 turn_left:5'

  if [[ "${calls[*]}" != "${expected_calls}" || "${code}" != "$2" || "${prints}" != "$3"$'\n' || -n "${output}" ]]; then
    echo "run-program.sh failed with the reply '$1' to turn_left"
    echo "  calls:     ${calls[*]}"
    echo "  exit code: ${code} (expected $2)"
    echo "  prints:    $(printf '%q' "${prints}")"
    echo "  output:    ${output}"
    cat "${dir}/error_log"
    failures=$((failures + 1))
  fi
}

run_program "ok" 0 $'3:Starting\\n\n6:Finished\\n'
run_program "done" 0 '3:Starting\n'
run_program $'error\tYou walked into a wall' 1 '3:Starting\n'

# $1: the program's main.exs
# $2: the expected lines on the calls pipe, after @launched, leaving out the line tracer's events
# Answers every call with "ok".
print_program() {
  local dir line calls=""
  dir=$(mktemp -d /tmp/program_XXXXXXXXXX)
  cp program_test/maze/* "${dir}"
  printf '%s' "$1" > "${dir}/main.exs"
  mkfifo "${dir}/calls" "${dir}/replies"

  INTEROP_CALLS="${dir}/calls" INTEROP_REPLIES="${dir}/replies" \
    bin/run-program.sh "${dir}" > "${dir}/output" 2> "${dir}/error_log" &

  exec 3< "${dir}/calls" 4> "${dir}/replies"
  IFS= read -r line <&3
  while IFS= read -r line <&3; do
    case "${line}" in
      @line_started* | @variable_changed* | @lines_stopped*) continue ;;
    esac
    calls+="${line}"$'\n'
    case "${line}" in
      @*) ;;
      *) printf 'ok\n' >&4 ;;
    esac
  done
  exec 3<&- 4>&-
  wait $!

  if [[ "${calls}" != "$2" || -s "${dir}/output" ]]; then
    echo "run-program.sh sent the wrong prints for:"
    echo "$1"
    echo "  expected: $(printf '%q' "$2")"
    echo "  got:      $(printf '%q' "${calls}")"
    echo "  output:   $(cat "${dir}/output")"
    cat "${dir}/error_log"
    failures=$((failures + 1))
  fi
}

print_program $'import Maze\n\ndefmodule Greeter do\n  def greet(name), do: IO.puts("Hello, #{name}")\n\n  def shout(name) do\n    IO.write("Hey\\t")\n    name |> String.upcase() |> IO.puts()\n  end\nend\n\nGreeter.greet("Ada")\nGreeter.shout("Bo")\nEnum.each([1, 2], &IO.puts/1)\nIO.puts(IO.inspect(:a))\n:io.format("~p and ~ts~n", [42, "é"])\ntask = Task.async(fn -> IO.puts("from a task") end)\nTask.await(task)\nmove()\nIO.binwrite("bytes é\\n")\nIO.puts("last")\n' \
  $'program_started\t0\n@stdout_written\t4\tHello, Ada\\n\n@stdout_written\t7\tHey\\t\n@stdout_written\t8\tBO\\n\n@stdout_written\t14\t1\\n\n@stdout_written\t14\t2\\n\n@stdout_written\t15\t:a\\n\n@stdout_written\t15\ta\\n\n@stdout_written\t16\t42 and é\\n\n@stdout_written\t17\tfrom a task\\n\nmove\t19\n@stdout_written\t20\tbytes Ã©\\n\n@stdout_written\t21\tlast\\n\n'

if (( failures > 0 )); then
  exit 1
fi
echo "run-program.sh passed"
