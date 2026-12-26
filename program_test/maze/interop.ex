defmodule Interop do
  def start do
    Process.register(spawn_link(&open/0), __MODULE__)
  end

  def exec(name, line, args \\ []) do
    ref = make_ref()
    send(__MODULE__, {self(), ref, Enum.join([name, line | args], "\t") <> "\n"})

    receive do
      {^ref, value} -> value
    end
  end

  # One process holds both pipes, because only the process that opens a raw file can use it.
  defp open do
    {:ok, calls} = :file.open(System.fetch_env!("INTEROP_CALLS"), [:write, :raw])
    {:ok, replies} = :file.open(System.fetch_env!("INTEROP_REPLIES"), [:read, :raw, :binary])
    serve(calls, replies)
  end

  defp serve(calls, replies) do
    receive do
      {from, ref, call} ->
        :ok = :file.write(calls, call)

        case String.split(read_line(replies, ""), "\t", parts: 2) do
          ["ok", value] -> send(from, {ref, value})
          ["ok"] -> send(from, {ref, ""})
          ["done" | _] -> System.halt(0)
          _ -> System.halt(1)
        end
    end

    serve(calls, replies)
  end

  # Erlang's line readers wait for 256 bytes or the end of the file, so they would never return a reply.
  defp read_line(replies, line) do
    case :file.read(replies, 1) do
      {:ok, "\n"} -> line
      {:ok, byte} -> read_line(replies, line <> byte)
      _ -> line
    end
  end
end

Interop.start()
Interop.exec("program_started", 0)
