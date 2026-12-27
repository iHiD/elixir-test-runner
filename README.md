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

`bin/run-program.sh` starts by sending one line on the calls pipe, which names the runner's features: `@launched`, then `tests.results_per_test`, `tests.task_ids` and `programs.stdout`, separated by tabs.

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
