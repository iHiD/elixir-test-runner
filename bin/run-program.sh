#!/bin/bash

# Synopsis:
# Run a student's program once.

# Arguments:
# $1: path to the folder that holds the program, which starts in main.exs

# The caller sets INTEROP_CALLS and INTEROP_REPLIES to the paths of two named
# pipes, and the program's library uses them.

# Output:
# The program's output, error output and exit code.

# Example:
# INTEROP_CALLS=/tmp/calls INTEROP_REPLIES=/tmp/replies ./bin/run-program.sh path/to/program/folder

if [ -z "$1" ]; then
  echo "usage: run-program.sh path/to/program/folder" >&2
  exit 1
fi

# The program inherits this open end of the calls pipe, so a caller that reads
# the pipe until it closes also reads the program's calls.
if [ -n "${INTEROP_CALLS:-}" ]; then
    exec 9> "${INTEROP_CALLS}"
    printf '@launched\ttests.results_per_test\ttests.task_ids\tprograms.stdout\tprograms.executed_lines\tprograms.structured_errors\tprograms.stdout_per_line\n' >&9
fi

bin_dir="$(cd "$(dirname "$0")" && pwd)"
cd "$1" || exit 1
exec elixir -pa "$bin_dir/../ebin" -r "*.ex" "$bin_dir/run-program.exs"
