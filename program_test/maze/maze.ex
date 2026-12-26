Code.require_file("interop.ex", __DIR__)

defmodule Maze do
  # Each function is a macro, so that a call carries the line of the code that makes it.

  defmacro move() do
    quote do
      Interop.exec("move", unquote(__CALLER__.line), [])
      :ok
    end
  end

  defmacro turn_left() do
    quote do
      Interop.exec("turn_left", unquote(__CALLER__.line), [])
      :ok
    end
  end

  defmacro can_move?() do
    quote do
      Interop.exec("can_move", unquote(__CALLER__.line), []) == "true"
    end
  end
end
