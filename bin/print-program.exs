# Runs a student's main.exs, and sends each print with the line that printed it
# to the caller on the calls pipe in INTEROP_CALLS.
# The Dockerfile compiles WorldsStdout into ebin. Outside the image, compile it here.
unless Code.ensure_loaded?(WorldsStdout), do: Code.require_file("worlds_stdout.ex", __DIR__)
WorldsStdout.run(Path.expand("main.exs"))
