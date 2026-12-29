# Runs a student's main.exs, and sends its error to the caller as data if it fails.
# The caller's calls pipe is in INTEROP_CALLS. The error still goes to the error
# output as Elixir prints it, and the program exits with code 1.

# The Dockerfile compiles these modules into ebin. Outside the image, compile them here.
unless Code.ensure_loaded?(LineTracer), do: Code.require_file("line_tracer.ex", __DIR__)
unless Code.ensure_loaded?(WorldsStdout), do: Code.require_file("worlds_stdout.ex", __DIR__)
unless Code.ensure_loaded?(RunProgram), do: Code.require_file("run_program.ex", __DIR__)
RunProgram.run()
