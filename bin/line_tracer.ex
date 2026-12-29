defmodule LineTracer do
  @moduledoc """
  Sends each line of main.exs that runs, and the variables each line changes,
  to the caller on the calls pipe in INTEROP_CALLS.

  Elixir has no hook that runs on every line, so `rewrite/1` adds a call
  before each expression of the parsed program. Each added call carries its
  expression's line, so errors and the world's macros report the same lines
  as before.
  """

  @line_limit 10_000
  @value_limit 100

  # These take a block of code that runs in the same function.
  @blocks [:if, :unless, :case, :cond, :for, :with, :try, :receive]
  @block_keys [:do, :else, :after, :rescue, :catch]

  # These hold code that isn't run where it is written.
  @untraced [:quote, :defmacro, :defmacrop, :defguard, :defguardp, :defdelegate, :@, :&]

  @doc """
  Runs the program at `path`. If it doesn't parse or doesn't compile as
  written, or the rewrite fails, it runs as written with no line events.
  """
  def run(path) do
    with {:ok, quoted} <- Code.string_to_quoted(File.read!(path), file: path, columns: true),
         {:ok, traced} <- traced(quoted, path) do
      run_traced(traced, path)
    else
      _ -> Code.require_file(path)
    end
  end

  @doc """
  Runs the parsed program at `path` as `run/1` does, or with
  `Code.eval_quoted/3` if it can't be traced.
  """
  def eval_quoted(quoted, path) do
    case traced(quoted, path) do
      {:ok, traced} -> run_traced(traced, path)
      _ -> Code.eval_quoted(quoted, [], file: path)
    end
  end

  defp traced(quoted, path) do
    with calls when calls not in [nil, ""] <- System.get_env("INTEROP_CALLS"),
         :ok <- compile_as_written(quoted, path) do
      safely(fn -> rewrite(quoted) end)
    end
  end

  # Compiling the program as written already printed its warnings.
  # Code.compile_quoted runs the top level as Code.require_file does.
  defp run_traced(traced, path) do
    Code.with_diagnostics([log: false], fn -> Code.compile_quoted(traced, path) end)
    :ok
  end

  # Compiles every module in the program, and the rest of it as the body of a
  # function, without running it. The added calls would hide Elixir's
  # warnings about unused variables, so this prints the warnings of the
  # program as written. Elixir checks no types at the top level, so the
  # function's type warnings are left out.
  defp compile_as_written(quoted, path) do
    {modules, script} = Enum.split_with(expressions(quoted), &module_level?/1)
    dry_run = modules ++ [quote(do: defmodule(LineTracer.DryRun, do: def(run, do: unquote({:__block__, [], script}))))]
    before = MapSet.new(:code.all_loaded(), &elem(&1, 0))

    {result, diagnostics} =
      Code.with_diagnostics([log: false], fn ->
        safely(fn -> Code.compile_quoted({:__block__, [], dry_run}, path) end)
      end)

    for {module, _} <- :code.all_loaded(), not MapSet.member?(before, module) do
      :code.purge(module)
      :code.delete(module)
    end

    case result do
      {:ok, _} ->
        # Elixir compiles the top level before it runs it and so defines its modules.
        {top_level, modules} = Enum.split_with(diagnostics, &Enum.any?(&1.stacktrace, fn entry -> dry_run?(entry) end))

        for diagnostic <- top_level ++ modules, not top_level_type_warning?(diagnostic) do
          Code.print_diagnostic(%{diagnostic | stacktrace: Enum.reject(diagnostic.stacktrace, &dry_run?/1)})
        end

        :ok

      error ->
        error
    end
  end

  defp module_level?({name, _, _}) when name in [:defmodule, :import, :alias, :require], do: true
  defp module_level?(_), do: false

  defp top_level_type_warning?(%{severity: :warning, message: message, stacktrace: stacktrace}) do
    Enum.any?(stacktrace, &dry_run?/1) and
      (String.contains?(message, "type warning") or String.starts_with?(message, "incompatible types"))
  end

  defp top_level_type_warning?(_), do: false

  defp dry_run?(entry), do: elem(entry, 0) == LineTracer.DryRun

  defp safely(fun) do
    {:ok, fun.()}
  rescue
    error -> {:error, error}
  catch
    kind, reason -> {kind, reason}
  end

  ## The rewrite

  @doc "Adds a call before each expression of the program, and of each function in it."
  def rewrite(quoted), do: frame(quoted, nil, nil)

  defp frame_var, do: {:line_tracer_frame, [], __MODULE__}
  defp result_var, do: {:line_tracer_result, [], __MODULE__}

  # A function's body, or the program's top level, starts a frame. An
  # anonymous function can see the variables around it, and sends only its
  # parameters on its first line.
  defp frame(body, parameters, fallback) do
    enter =
      if parameters,
        do: quote(do: unquote(frame_var()) = LineTracer.enter(binding(), unquote(parameters))),
        else: quote(do: unquote(frame_var()) = LineTracer.enter())

    case at_depth(0, fn -> block(body, [], fallback) end) do
      {:traced, expressions} ->
        {:__block__, [], [enter | expressions]}

      :untraced ->
        walk(body)
    end
  end

  # Each added call names how deeply its expression is nested in blocks of
  # its function, so the tracer can tell when a block has finished. A change
  # that arrives after a block, such as the variable set by `x = if ...`,
  # belongs to the line that holds the block. The rewrite keeps the depth in
  # the process dictionary.
  defp depth, do: Process.get({__MODULE__, :depth}, 0)

  defp at_depth(depth, fun) do
    outer = depth()
    Process.put({__MODULE__, :depth}, depth)

    try do
      fun.()
    after
      Process.put({__MODULE__, :depth}, outer)
    end
  end

  # A block in the current frame. `first` is put before its first
  # expression. A block of one value with no line of its own, such as the
  # `:ok` in `def f, do: :ok`, takes the `fallback` line of its clause.
  defp block(body, first, fallback) do
    expressions = expressions(body)
    last = length(expressions) - 1

    lines =
      case expressions do
        [expression] -> [line(expression) || fallback]
        _ -> Enum.map(expressions, &line/1)
      end

    traced =
      [expressions, lines, 0..last//1]
      |> Enum.zip_with(fn [expression, line, index] -> traced(expression, line, index == last) end)
      |> Enum.concat()

    if Enum.any?(lines) do
      {:traced, first ++ traced}
    else
      :untraced
    end
  end

  defp traced(expression, line, last?) do
    walked = walk(expression)

    case line do
      nil ->
        [walked]

      line ->
        call = quote(line: line, do: LineTracer.line(unquote(frame_var()), unquote(line), unquote(depth()), binding()))
        [call | last_expression(walked, last? and match?({:=, _, _}, expression), line)]
    end
  end

  # A block's last expression has no expression after it, so if it sets a
  # variable, its changes are sent straight after it. Any other last
  # expression is left as it is, so a call in it stays a tail call.
  defp last_expression(walked, false, _line), do: [walked]

  defp last_expression(walked, true, line) do
    [
      quote(line: line, do: unquote(result_var()) = unquote(walked)),
      quote(line: line, do: LineTracer.flush(unquote(frame_var()), unquote(depth()), binding())),
      result_var()
    ]
  end

  defp traced_block(body, first, fallback) do
    case at_depth(depth() + 1, fn -> block(body, first, fallback) end) do
      {:traced, [expression]} -> expression
      {:traced, expressions} -> {:__block__, [], expressions}
      :untraced -> walk(body)
    end
  end

  defp walk({name, _, _} = code) when name in @untraced, do: code

  defp walk({name, meta, [head, options]}) when name in [:def, :defp] and is_list(options) do
    {name, meta, [head, Enum.map(options, &function_option(&1, meta[:line]))]}
  end

  defp walk({:fn, meta, clauses}) do
    {:fn, meta,
     Enum.map(clauses, fn {:->, clause_meta, [args, body]} ->
       {:->, clause_meta, [args, frame(body, variables(args), clause_meta[:line])]}
     end)}
  end

  defp walk({:for, meta, args} = code) when is_list(args) do
    {options, generators} = List.pop_at(args, -1)

    if Keyword.keyword?(options) and Keyword.has_key?(options, :do) and line(code) do
      # A reduce's accumulator is set by the `for` line too.
      clauses = for {:->, _, [args, _]} <- List.wrap(options[:do]), do: args
      variables = for pattern <- generator_patterns(generators) ++ clauses, variable <- variables(pattern), uniq: true, do: variable
      loop = quote(line: line(code), do: LineTracer.loop(unquote(frame_var()), unquote(line(code)), unquote(depth() + 1), binding(), unquote(variables)))
      {:for, meta, Enum.map(generators, &walk/1) ++ [Enum.map(options, &block_option(&1, [loop]))]}
    else
      {:for, meta, Enum.map(args, &walk/1)}
    end
  end

  defp walk({name, meta, args}) when name in @blocks and is_list(args) do
    {options, rest} = List.pop_at(args, -1)

    if Keyword.keyword?(options) and options != [] do
      {name, meta, Enum.map(rest, &walk/1) ++ [Enum.map(options, &block_option(&1, []))]}
    else
      {name, meta, Enum.map(args, &walk/1)}
    end
  end

  defp walk({form, meta, args}) when is_list(args), do: {walk(form), meta, Enum.map(args, &walk/1)}
  defp walk({left, right}), do: {walk(left), walk(right)}
  defp walk(list) when is_list(list), do: Enum.map(list, &walk/1)
  defp walk(code), do: code

  defp function_option({key, clauses}, fallback) when is_list(clauses) and clauses != [] do
    if Enum.all?(clauses, &match?({:->, _, _}, &1)) do
      {key, Enum.map(clauses, fn {:->, meta, [args, body]} -> {:->, meta, [args, frame(body, nil, meta[:line])]} end)}
    else
      {key, frame(clauses, nil, fallback)}
    end
  end

  defp function_option({key, body}, fallback), do: {key, frame(body, nil, fallback)}

  defp generator_patterns(generators), do: for({:<-, _, [pattern, _]} <- generators, do: pattern)

  defp block_option({key, _} = option, _first) when key not in @block_keys, do: walk(option)

  defp block_option({key, clauses}, first) when is_list(clauses) and clauses != [] do
    if Enum.all?(clauses, &match?({:->, _, _}, &1)) do
      {key, Enum.map(clauses, fn {:->, meta, [args, body]} -> {:->, meta, [args, traced_block(body, first, meta[:line])]} end)}
    else
      {key, traced_block(clauses, first, nil)}
    end
  end

  defp block_option({key, body}, first), do: {key, traced_block(body, first, nil)}

  defp expressions({:__block__, _, expressions}), do: expressions
  defp expressions(nil), do: []
  defp expressions(expression), do: [expression]

  defp line({_, meta, _}) when is_list(meta), do: meta[:line]
  defp line(_), do: nil

  defp variables(pattern) do
    {_, variables} =
      Macro.prewalk(pattern, [], fn
        {:^, _, _}, acc -> {nil, acc}
        {name, _, context} = var, acc when is_atom(name) and is_atom(context) -> {var, [name | acc]}
        code, acc -> {code, acc}
      end)

    variables |> Enum.reject(&String.starts_with?(Atom.to_string(&1), "_")) |> Enum.reverse()
  end

  ## The calls the rewrite adds

  # Each run of a function, and the program's top level, is a frame. A frame
  # remembers the line it is on and its variables as they were when it last
  # looked, so the next look can tell what that line changed. Frames live in
  # the process dictionary, because a call in the last position of a function
  # never returns to it.

  @doc false
  def enter do
    enter([], [])
  end

  @doc false
  def enter(binding, parameters) do
    if stopped?() do
      nil
    else
      frame = make_ref()
      Process.put({__MODULE__, frame}, {:entered, Map.drop(Map.new(binding), parameters)})
      frame
    end
  end

  @doc false
  def line(frame, line, depth, binding), do: line_started(frame, line, depth, binding, [])

  @doc false
  def loop(frame, line, depth, binding, variables), do: line_started(frame, line, depth, binding, variables)

  # A frame is {lines, depth, values}, where `lines` holds the line last
  # started at each depth, and `depth` is the depth of the last line. A new
  # frame is {:entered, values}.
  @doc false
  def flush(nil, _depth, _binding), do: :ok

  def flush(frame, depth, binding) do
    case not stopped?() and Process.get({__MODULE__, frame}) do
      {lines, last_depth, values} ->
        {events, values} = changes(line_of(lines, last_depth, depth), values, binding, [])
        Process.put({__MODULE__, frame}, {lines, depth, values})
        write(events)

      _ ->
        :ok
    end
  end

  defp line_started(nil, _line, _depth, _binding, _keep), do: :ok

  defp line_started(frame, line, depth, binding, keep) do
    if stopped?(), do: :ok, else: line_started(frame, line, depth, binding, keep, Process.get({__MODULE__, frame}))
  end

  defp line_started(frame, line, depth, binding, keep, state) do
    case state do
      {:entered, values} ->
        # A function written on the line that calls it, such as one passed
        # to Enum.map, runs as part of that line. A function's parameters are
        # sent on its first line.
        started = if Process.get({__MODULE__, :line}) == line, do: [], else: started(line)
        {changes, values} = changes(line, values, binding, [])
        Process.put({__MODULE__, frame}, {%{depth => line}, depth, values})
        write(if stopped?(), do: started, else: started ++ changes)

      {lines, last_depth, values} ->
        last = Map.fetch!(lines, last_depth)
        {changes, values} = changes(line_of(lines, last_depth, depth), values, binding, keep)
        started = if last == line, do: [], else: started(line)
        lines = lines |> Map.reject(fn {at, _} -> at > depth end) |> Map.put(depth, line)
        Process.put({__MODULE__, frame}, {lines, depth, values})
        write(changes ++ started)
    end
  end

  # Changes made since a block finished belong to the line that holds the block.
  defp line_of(lines, last_depth, depth) when last_depth > depth, do: Map.get(lines, depth, Map.fetch!(lines, last_depth))
  defp line_of(lines, last_depth, _depth), do: Map.fetch!(lines, last_depth)

  defp started(line) do
    sent = Process.get({__MODULE__, :sent}, 0) + 1
    Process.put({__MODULE__, :sent}, sent)
    Process.put({__MODULE__, :line}, line)

    if sent > @line_limit do
      Process.put({__MODULE__, :stopped}, true)
      ["@lines_stopped\t#{line}\n"]
    else
      ["@line_started\t#{line}\n"]
    end
  end

  defp stopped?(), do: Process.get({__MODULE__, :stopped}, false)

  # The events for the variables that changed since the frame last looked,
  # except the ones in `keep`, which stay to be sent with the next line. A
  # function isn't a value the student set.
  defp changes(line, values, binding, keep) do
    Enum.reduce(binding, {[], values}, fn {name, value}, {events, values} ->
      if is_function(value) or name in keep or Map.get(values, name, :line_tracer_unset) === value do
        {events, values}
      else
        event = ["@variable_changed\t", Integer.to_string(line), "\t", escape(Atom.to_string(name)), "\t", escape(describe(value)), "\n"]
        {[event | events], Map.put(values, name, value)}
      end
    end)
    |> then(fn {events, values} -> {Enum.reverse(events), values} end)
  end

  defp describe(value) do
    value
    |> inspect(limit: 20, printable_limit: @value_limit, width: :infinity)
    |> String.slice(0, @value_limit)
  end

  defp escape(field) do
    field
    |> String.replace("\\", "\\\\")
    |> String.replace("\t", "\\t")
    |> String.replace("\n", "\\n")
    |> String.replace("\r", "\\r")
  end

  # Each process opens the pipe for itself, because only the process that
  # opens a raw file can write to it. The events reach the pipe before the
  # line's own calls to the world.
  defp write([]), do: :ok

  defp write(events) do
    pipe =
      case Process.get({__MODULE__, :pipe}) do
        nil ->
          {:ok, pipe} = :file.open(System.fetch_env!("INTEROP_CALLS"), [:write, :raw])
          Process.put({__MODULE__, :pipe}, pipe)
          pipe

        pipe ->
          pipe
      end

    :ok = :file.write(pipe, events)
  end
end
