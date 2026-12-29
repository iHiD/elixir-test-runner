# ElixirTestRunner

![](https://github.com/exercism/elixir-test-runner/workflows/Elixir%20CI/badge.svg)

Exercism Automated Test Runner for Elixir Exercises

## Environment

The test runner currently targets exercises supporting Elixir >= 1.16 and Erlang/OTP >= 26, but is running on Elixir 1.20.1 on hexpm's `elixir:1.20.1-erlang-29.0-debian-bookworm-20260610` image.

The `Dockerfile` also has added `bash`, `jo` and `jq` to the image.

## Testing

---

> It is recommended to test BEFORE submitting a PR. It will test your submission, ensure
> that the repository builds as a whole, and help guard against unintentional, unrelated changes.

---

## Smoke tests

There is a gotcha in the smoke test setup: for the tests to work as expected locally, your **global** Elixir and Erlang versions must also be set to the same values as locally via `.tool-versions`.

## Running a program

`bin/run-program.sh <path/to/program/folder>` runs `main.exs` in that folder once, with the folder as the working directory.
It is for a program that talks to a caller over two named pipes.
The caller sets `INTEROP_CALLS` and `INTEROP_REPLIES` to the pipes' paths before it starts the script, and the program's library uses them.
The script loads every `.ex` file in the folder before it runs `main.exs`, so the program can `import` a module from one of them.
The program's output, error output and exit code are the same as with `elixir -r "*.ex" main.exs`.

`bin/run-program.sh` starts by sending one line on the calls pipe, which names the runner's features: `@launched`, then `tests.results_per_test`, `tests.task_ids`, `programs.stdout` and `programs.stdout_per_line`, separated by tabs.

### Prints and their lines (`programs.stdout_per_line`)

`bin/run-program.sh` runs `bin/print-program.exs`, which runs `main.exs` through `WorldsStdout` in `bin/worlds_stdout.ex`.
It sends each print on the calls pipe as `@stdout_written`, with the line that printed it and the text, in place of writing it to stdout.

Every print on the BEAM is a message to the printing process's group leader, which replies once the text is written.
`WorldsStdout` sets its own group leader for the program, and processes the program spawns inherit it.
The group leader writes each print to the pipe before it replies, so the print arrives in order with the program's calls.
It passes every other request, such as reading input, to the original group leader.

A print in the last position of a function leaves no frame for that function on the stack, so the group leader can't find the line there.
So `WorldsStdout` parses `main.exs` and turns each call to `IO.puts`, `IO.write`, `IO.inspect`, `IO.binwrite`, `:io.format`, `:io.fwrite`, `:io.put_chars`, `:io.nl` and `:io.write` into a call to `WorldsStdout.print_at/4` with the call's line.
This covers pipes such as `x |> IO.puts()` and captures such as `&IO.puts/1`.
`print_at/4` notes the line in the process dictionary while the print runs, and the group leader reads it from there.
A print that the rewrite can't see, such as `dbg` or a bare `puts` after `import IO`, takes the innermost line of `main.exs` on the printing process's stack, or no line if there is none.
Writes to `:stderr` aren't prints, and still go to the error output.

If the program doesn't parse, the script runs `main.exs` as written, so Elixir reports the error as it would without the script.

`bin/program_test.sh` stands in for the caller, and runs the program in `program_test/maze`.
`bin/run-tests-in-docker.sh` runs it after the smoke tests.

## Contributing Guide

For an in-depth discussion of how exercism language tracks and exercises work, please see [CONTRIBUTING.md](https://github.com/exercism/elixir-test-runner/blob/master/CONTRIBUTING.md)

## Documentation "How does this thing work?"

For a -- hopefully -- in-depth discussion of how this repo fits inside of the larger automated testing framework, see [exercism's automated testing repo](https://github.com/exercism/automated-tests)

- The interface the tester needs to satisfy --> [interface](https://exercism.org/docs/building/tooling/test-runners/interface)
- The docker interface the tester needs to satisfy --> [docker](https://exercism.org/docs/building/tooling/test-runners/docker)

For documentation about the internals of this repo, please see:

- How this works --> [how-this-works.md](https://github.com/exercism/elixir-test-runner/blob/master/how-this-works.md)
