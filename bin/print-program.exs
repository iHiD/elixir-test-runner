# Runs a student's main.exs, and sends each print with the line that printed it
# to the caller on the calls pipe in INTEROP_CALLS.
Code.require_file("worlds_stdout.ex", __DIR__)
WorldsStdout.run(Path.expand("main.exs"))
