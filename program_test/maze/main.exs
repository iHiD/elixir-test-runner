import Maze

IO.puts("Starting")
for _ <- 1..3, can_move?(), do: move()
turn_left()
IO.puts("Finished")
