defmodule FlagHub.CLI do
  @moduledoc """
  The entry point of the packaged hub (an escript). Its application is already
  started when `main` is called; stay as long as it lives, and end with it.
  """

  def main(_args) do
    ref = Process.monitor(FlagHub.Supervisor)

    receive do
      {:DOWN, ^ref, _, _, _} -> System.halt(1)
    end
  end
end
