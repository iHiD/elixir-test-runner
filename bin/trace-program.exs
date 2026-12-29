# Runs a student's main.exs, and sends each line it runs and the variables each
# line changes to the caller on the calls pipe in INTEROP_CALLS.
# The Dockerfile compiles LineTracer into ebin. Outside the image, compile it here.
unless Code.ensure_loaded?(LineTracer), do: Code.require_file("line_tracer.ex", __DIR__)
LineTracer.run(Path.expand("main.exs"))
