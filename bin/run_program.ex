# Runs a student's main.exs, and sends its error to the caller as data if it fails.
# The caller's calls pipe is in INTEROP_CALLS. The error still goes to the error
# output as Elixir prints it, and the program exits with code 1.

defmodule RunProgram do
  @main "main.exs"

  def run do
    path = Path.expand(@main)
    source = File.read!(path)

    quoted =
      try do
        Code.string_to_quoted!(source, file: path, columns: true)
      rescue
        error in [SyntaxError, TokenMissingError, MismatchedDelimiterError] ->
          fail(:syntax, error, [], path)
      end

    # Elixir logs each compile error as a diagnostic, and then raises one CompileError for them all.
    {result, diagnostics} =
      Code.with_diagnostics([log: true], fn ->
        try do
          WorldsStdout.capture(path)
          LineTracer.eval_quoted(WorldsStdout.rewrite(quoted), path)
          :ok
        rescue
          error in CompileError -> {:compile, error, __STACKTRACE__}
          error -> {:error, error, __STACKTRACE__}
        catch
          kind, reason -> {kind, reason, __STACKTRACE__}
        end
      end)

    case result do
      :ok -> :ok
      {:compile, error, stacktrace} -> fail_to_compile(error, stacktrace, diagnostics, path)
      {:exit, reason, _} when reason in [:normal, :shutdown] -> System.halt(0)
      {kind, reason, stacktrace} -> fail(kind, reason, stacktrace, path)
    end
  end

  defp fail_to_compile(error, stacktrace, diagnostics, path) do
    errors = for %{severity: :error, file: ^path} = diagnostic <- diagnostics, do: diagnostic
    if errors == [], do: fail(:compile, error, stacktrace, path)
    IO.write(:stderr, Exception.format(:error, error, []) <> "\n")

    for %{message: message, position: position} <- errors do
      {line, column} = if is_tuple(position), do: position, else: {position, nil}
      pairs = if column, do: ["start_column", column], else: []
      place = Enum.join(Enum.reject([@main, line, column], &is_nil/1), ":")
      send_event(["error_raised", "compile", line, "CompileError", message, "file", @main] ++ pairs ++ ["raw", "error: #{message}\n└─ #{place}"])
    end

    System.halt(1)
  end

  defp fail(kind, reason, stacktrace, path) do
    # Everything after the last place in main.exs is Elixir running the script.
    stacktrace =
      stacktrace
      |> Enum.reverse()
      |> Enum.drop_while(&(location(&1) != path))
      |> Enum.reverse()
    raw = Exception.format(if(kind in [:syntax, :compile], do: :error, else: kind), reason, stacktrace)
    IO.write(:stderr, raw)
    report(kind, reason, stack(stacktrace, path), String.trim_trailing(raw) |> String.replace(Path.dirname(path) <> "/", ""))
    System.halt(1)
  end

  defp report(kind, error, _stack, raw) when kind in [:syntax, :compile] do
    pairs = if Map.get(error, :column), do: ["start_column", error.column], else: []
    send_event(["error_raised", Atom.to_string(kind), Map.get(error, :line), type(error), description(error), "file", @main] ++ pairs ++ ["raw", raw])
  end

  defp report(kind, reason, stack, raw) do
    {type, message} =
      case kind do
        :error -> {type(reason), Exception.message(reason)}
        _ -> {Atom.to_string(kind), inspect(reason)}
      end

    line =
      case stack do
        [{line, _} | _] -> line
        [] -> nil
      end

    send_event(["error_raised", "runtime", line, type, message, "file", @main, "raw", raw])
    Enum.each(stack, fn {line, function} -> send_event(["error_frame_added", line, @main, function]) end)
  end

  # The places in main.exs that were running, innermost first. Elixir names the top level of a script (file).
  defp stack(stacktrace, path) do
    for {module, function, arity, location} = entry <- stacktrace, location(entry) == path, location[:line] do
      name = if function == :__FILE__, do: "", else: Exception.format_mfa(module, function, arity)
      {location[:line], name}
    end
  end

  defp location({_, _, _, location}), do: location[:file] && Path.expand(List.to_string(location[:file]))
  defp location(_), do: nil

  defp type(error), do: error.__struct__ |> inspect()

  defp description(%{description: description}) when is_binary(description), do: description
  defp description(error), do: Exception.message(error)

  defp send_event(fields) do
    case System.get_env("INTEROP_CALLS") do
      calls when calls in [nil, ""] ->
        :ok

      calls ->
        {:ok, pipe} = :file.open(calls, [:write, :raw])
        :ok = :file.write(pipe, "@" <> Enum.map_join(fields, "\t", &escape/1) <> "\n")
        :file.close(pipe)
    end
  end

  defp escape(nil), do: ""

  defp escape(field) do
    field
    |> to_string()
    |> String.replace("\\", "\\\\")
    |> String.replace("\t", "\\t")
    |> String.replace("\n", "\\n")
    |> String.replace("\r", "\\r")
  end
end
