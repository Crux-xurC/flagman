defmodule FlagHub.Uses do
  @moduledoc """
  The uses made of the plain map (`window/uses.json`, docs/ptopmap.md#d-adjoint): for
  each, what it stands `on`, its `columns`, which hold what a person gave, and what is
  `shown`, computed by the window. A shown column's name ends in `_`.
  """
  @path Path.expand("../../../window/uses.json", __DIR__)
  @external_resource @path
  @uses @path |> File.read!() |> JSON.decode!() |> Map.new(&{&1["name"], &1})

  @doc "The use `name` and those it stands on, the lowest first."
  def chain(name) do
    case @uses[name] do
      nil -> []
      use -> chain(use["on"]) ++ [use]
    end
  end

  @doc "The columns `name` adds, and the rows each is on."
  def columns(name), do: Map.new(@uses[name]["columns"], fn {c, d} -> {c, d["for"]} end)

  @doc "The shown columns of `name` and of what it stands on, and their rows."
  def shown(name), do: for(use <- chain(name), {c, d} <- use["shown"], into: %{}, do: {c, d["for"]})

  @doc "Is this the name of a computed column? It is not read back."
  def computed?(column), do: is_binary(column) and String.ends_with?(column, "_")
end
