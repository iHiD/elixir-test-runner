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

`bin/run-program.sh` starts by sending one line on the calls pipe, which names the runner's features: `@launched`, then `tests.results_per_test`, `tests.task_ids`, `programs.stdout`, `programs.executed_lines`, `programs.structured_errors` and `programs.stdout_per_line`, separated by tabs.

### Lines and variables (`programs.executed_lines`)

Elixir has no hook that runs on every line, so `RunProgram` runs `main.exs` through `LineTracer` in `bin/line_tracer.ex`.
`LineTracer` parses `main.exs` and adds a call before each expression of the top level and of each function, and of each block inside them, such as an `if` or a `case` clause.
Each added call carries its expression's line and reads the variables with `binding()`, and the world's macros still see the line of the code that calls them.
The program then runs with `Code.compile_quoted`, which runs a script as `Code.require_file` does.

The added calls read every variable, so Elixir would no longer warn about the unused ones.
So `LineTracer` first compiles the program as written without running it, and prints its warnings.
It compiles each module in the program, and the rest of the program as the body of a function.
If that fails, or the program doesn't parse, or the rewrite fails, the script runs `main.exs` as written, with no line events, and Elixir reports the error as it would without the script.

The script sends these events on the calls pipe:

- `@line_started` before each line of `main.exs` runs.
  A line that runs again straight after itself is sent once.
- `@variable_changed` for each variable a line changed, before the next `@line_started` in the same function call.
  A function's parameters are sent on its first line.
  An anonymous function sends only its own parameters, and not the variables around it.
  When a line calls a function and then sets a variable from the result, the change arrives after the called function's lines, and it names the calling line.
  The same goes for a variable set from a block, such as `x = if ...`.
- `@lines_stopped` in place of the 10,001st `@line_started`.
  After that, the program carries on with no more line or variable events.

A `for` line is sent each time the loop goes round, with the new values of its variables.
If a block's last expression sets a variable, its change is sent straight after it.
Any other last expression is left as it is, so a call in it stays a tail call.

A value is written as `inspect/2` writes it, and is cut at 100 characters.
Functions aren't sent.
Each process keeps its own count of lines, and opens the calls pipe for itself.
A run that sends 10,000 lines takes about 0.5 seconds more than the same run without the events.

### Errors (`programs.structured_errors`)

`bin/run-program.exs` runs `RunProgram` in `bin/run_program.ex`, which parses `main.exs` and then evaluates it.
When the program has an error that nothing catches, it sends an `error_raised` event on the calls pipe.
The error still goes to the error output, and the program exits with code 1.
The event's fields are the kind, the line of `main.exs`, the type and the message.

| Kind | When | Type |
|---|---|---|
| `syntax` | Elixir can't parse `main.exs` | The exception, such as `SyntaxError` or `MismatchedDelimiterError` |
| `compile` | Elixir can't compile part of it, for example because a function is undefined | `CompileError`, with one event for each error that Elixir reports |
| `runtime` | The program raises, throws or exits with a reason other than `:normal` or `:shutdown` | The exception, or `throw` or `exit` |

After those come pairs of a name and a value: `file`, which is `main.exs`, `start_column` where Elixir gives one, and `raw`, which is Elixir's message.

After a runtime error, an `error_frame_added` event follows for each place in `main.exs` that was running, innermost first.
Its fields are the line, the file and the function, written as `Module.function/arity`, which is empty at the top level of the script.
The stack trace in `raw` and in the error output stops at the outermost place in `main.exs`.

```
@error_raised	syntax	5	MismatchedDelimiterError	unexpected reserved word: end	file	main.exs	start_column	7	raw	** (MismatchedDelimiterError) mismatched delimiter found on main.exs:6:1:\n...
```

```
@error_raised	runtime	4	ArithmeticError	bad argument in arithmetic expression	file	main.exs	raw	** (ArithmeticError) bad argument in arithmetic expression\n    :erlang.div(10, 0)\n...
@error_frame_added	4	main.exs	Walker.steps_left/1
@error_frame_added	8	main.exs	Walker.walk/0
@error_frame_added	13	main.exs	
```

A program that the library stops after a failed call sends no error.

### Prints and their lines (`programs.stdout_per_line`)

`RunProgram` runs `main.exs` through `WorldsStdout` in `bin/worlds_stdout.ex` before `LineTracer`.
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
