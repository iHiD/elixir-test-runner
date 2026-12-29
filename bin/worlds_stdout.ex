defmodule WorldsStdout do
  @moduledoc """
  Sends each print of main.exs to the caller on the calls pipe in
  INTEROP_CALLS, as `@stdout_written` with the line that printed it.

  Every print on the BEAM is a message to the printing process's group
  leader, which replies once the text is written. `capture/1` puts a group
  leader in front of the program that writes each print to the pipe before
  it replies, so a print reaches the pipe in order with the program's calls.

  The group leader can't see which line printed, because a print in the last
  position of a function leaves no frame for that function. So `rewrite/1`
  turns each print call in the program into `print_at/4`, which notes the
  call's line in the process dictionary while the print runs.
  """

  @printers %{
    IO => [:puts, :write, :inspect, :binwrite],
    :io => [:format, :fwrite, :put_chars, :nl, :write]
  }

  # These hold code that isn't run where it is written.
  @untraced [:quote, :defmacro, :defmacrop]

  @doc """
  Runs the program at `path` with its prints sent to the calls pipe. If
  there is no pipe or the program doesn't parse, it runs as written.
  """
  def run(path) do
    with calls when calls not in [nil, ""] <- System.get_env("INTEROP_CALLS"),
         {:ok, quoted} <- Code.string_to_quoted(File.read!(path), file: path, columns: true) do
      capture(path)
      Code.compile_quoted(rewrite(quoted), path)
    else
      _ -> Code.require_file(path)
    end
  end

  @doc """
  Makes a group leader that sends prints to the calls pipe, and sets it for
  the calling process. Processes it spawns inherit it.
  """
  def capture(path) do
    case System.get_env("INTEROP_CALLS") do
      calls when calls in [nil, ""] ->
        :ok

      calls ->
        original = Process.group_leader()
        leader = spawn(fn -> serve(open(calls), original, Path.expand(path)) end)
        Process.group_leader(self(), leader)
        :ok
    end
  end

  ## The rewrite

  @doc """
  Turns each print call in the program into a call to `print_at/4` with the
  call's line. If the rewrite fails, the program is left as it is.
  """
  def rewrite(quoted) do
    walk(quoted)
  rescue
    _ -> quoted
  end

  defp walk({name, _, _} = code) when name in @untraced, do: code

  # `x |> IO.puts()` passes `x` as the print's first argument.
  defp walk({:|>, meta, [left, {{:., _, [module, function]}, call_meta, args}]} = code) when is_list(args) do
    if printer?(module, function),
      do: print_at(call_meta[:line] || meta[:line], module, function, [walk(left) | walk(args)], call_meta),
      else: walk_call(code)
  end

  # `&IO.puts/1` becomes a function with no line of its own, so the line
  # tracer leaves it alone, as it leaves the capture.
  defp walk({:&, meta, [{:/, _, [{{:., _, [module, function]}, _, []}, arity]}]} = code) when is_integer(arity) do
    if printer?(module, function) do
      arguments = Macro.generate_arguments(arity, __MODULE__)
      {:fn, [], [{:->, [], [arguments, print_at(meta[:line], module, function, arguments, [])]}]}
    else
      code
    end
  end

  defp walk({{:., _, [module, function]}, meta, args} = code) when is_list(args) do
    if printer?(module, function),
      do: print_at(meta[:line], module, function, walk(args), meta),
      else: walk_call(code)
  end

  defp walk({_, _, args} = code) when is_list(args), do: walk_call(code)
  defp walk({left, right}), do: {walk(left), walk(right)}
  defp walk(list) when is_list(list), do: Enum.map(list, &walk/1)
  defp walk(code), do: code

  defp walk_call({form, meta, args}), do: {walk(form), meta, Enum.map(args, &walk/1)}

  defp printer?({:__aliases__, _, [:IO]}, function), do: function in @printers[IO]
  defp printer?(module, function) when is_atom(module), do: function in Map.get(@printers, module, [])
  defp printer?(_, _), do: false

  # The module stays as the program wrote it, so an alias still applies.
  defp print_at(line, module, function, args, meta) do
    {{:., [], [{:__aliases__, [alias: false], [:WorldsStdout]}, :print_at]}, meta, [line, module, function, args]}
  end

  ## The call the rewrite adds

  @doc false
  def print_at(line, module, function, args) do
    outer = Process.put({__MODULE__, :line}, line)

    try do
      apply(module, function, args)
    catch
      # The error names the program's own call, as it would without the rewrite.
      kind, reason -> :erlang.raise(kind, reason, Enum.reject(__STACKTRACE__, &(elem(&1, 0) == __MODULE__)))
    after
      if outer, do: Process.put({__MODULE__, :line}, outer), else: Process.delete({__MODULE__, :line})
    end
  end

  ## The group leader

  defp open(calls) do
    {:ok, pipe} = :file.open(calls, [:write, :raw])
    pipe
  end

  # A request that isn't a print, such as reading input, goes to the
  # original group leader, which replies straight to the program.
  defp serve(pipe, original, path) do
    receive do
      {:io_request, from, ref, request} = message ->
        case text(request) do
          {:ok, text} ->
            :ok = :file.write(pipe, ["@stdout_written\t", line(from, path), "\t", escape(text), "\n"])
            send(from, {:io_reply, ref, :ok})

          :forward ->
            send(original, message)
        end

      _ ->
        :ok
    end

    serve(pipe, original, path)
  end

  defp text({:put_chars, encoding, chars}), do: characters(chars, encoding)
  defp text({:put_chars, chars}), do: characters(chars, :latin1)
  defp text({:put_chars, encoding, module, function, args}), do: formatted(module, function, args, encoding)
  defp text({:put_chars, module, function, args}), do: formatted(module, function, args, :latin1)

  defp text({:requests, requests}) do
    Enum.reduce_while(requests, {:ok, ""}, fn request, {:ok, text} ->
      case text(request) do
        {:ok, more} -> {:cont, {:ok, text <> more}}
        :forward -> {:halt, :forward}
      end
    end)
  end

  defp text(_), do: :forward

  # A format that fails goes to the original group leader, so the program
  # gets the error it would get without the group leader.
  defp formatted(module, function, args, encoding) do
    characters(apply(module, function, args), encoding)
  rescue
    _ -> :forward
  end

  # A latin1 binary, such as one from IO.binwrite/1, holds one character per
  # byte, and the standard output writes each one in UTF-8.
  defp characters(chars, encoding) do
    case :unicode.characters_to_binary(chars, encoding) do
      text when is_binary(text) -> {:ok, text}
      _ -> :forward
    end
  rescue
    _ -> :forward
  end

  # The line noted by print_at/4, or else the innermost place in main.exs
  # that is running, or else no line.
  defp line(from, path) do
    case Process.info(from, {:dictionary, {__MODULE__, :line}}) do
      {_, line} when is_integer(line) -> Integer.to_string(line)
      _ -> stack_line(from, path)
    end
  end

  defp stack_line(from, path) do
    with {:current_stacktrace, stacktrace} <- Process.info(from, :current_stacktrace),
         {_, _, _, location} <- Enum.find(stacktrace, &in_program?(&1, path)) do
      Integer.to_string(location[:line])
    else
      _ -> ""
    end
  end

  defp in_program?({_, _, _, location}, path) do
    location[:line] != nil and location[:file] != nil and Path.expand(List.to_string(location[:file])) == path
  end

  defp escape(text) do
    text
    |> String.replace("\\", "\\\\")
    |> String.replace("\t", "\\t")
    |> String.replace("\n", "\\n")
    |> String.replace("\r", "\\r")
  end
end
