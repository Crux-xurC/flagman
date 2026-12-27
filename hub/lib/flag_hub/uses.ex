defmodule FlagHub.Uses do
  @moduledoc """
  The uses made of the plain map (`window/uses.json`, docs/ptopmap.md#d-adjoint): for
  each, what it stands `on`, its `columns`, which hold what a person gave, and what is
  `shown`, computed by the window. A shown column's name ends in `_`.

  A **view** is a use, or several joined over what they both stand on, written
  `color+direct`.
  """
  @path Path.expand("../../../window/uses.json", __DIR__)
  @external_resource @path
  @list @path |> File.read!() |> JSON.decode!()
  @uses Map.new(@list, &{&1["name"], &1})
  @names Enum.map(@list, & &1["name"])
  # every column over `map`, whose own are in its rows
  @upper for u <- @list, u["name"] != "map", {c, d} <- u["columns"], into: %{}, do: {c, d}

  @doc "The uses there are, by name, `map` first."
  def names, do: @names

  @doc """
  A view as it is written here: its uses in their order, none that another stands on.
  Nil if it names something else, or two that would both say one column (`text+uid`).
  """
  def view(text) when is_binary(text) do
    asked = text |> String.split("+") |> Enum.map(&String.trim/1)

    if Enum.all?(asked, &(&1 in @names)) do
      below = for a <- asked, use <- tl(Enum.reverse(under(a))), do: use["name"]
      view = Enum.join(for(n <- @names, n in asked and n not in below, do: n), "+")
      said = for use <- chain(view), c <- Map.keys(use["columns"]) ++ Map.keys(use["shown"]), do: c
      if said == Enum.uniq(said), do: view
    end
  end

  def view(_), do: nil

  @doc "The uses a view is made of and those they stand on, the lowest first, each once."
  def chain(view), do: view |> String.split("+") |> Enum.flat_map(&under/1) |> Enum.uniq()

  defp under(name) do
    case @uses[name] do
      nil -> []
      use -> under(use["on"]) ++ [use]
    end
  end

  @doc "The columns over `map`'s of a view, or of every use, and the rows each is on."
  def columns, do: for({c, d} <- @upper, into: %{}, do: {c, d["for"]})
  def columns(view), do: for(use <- chain(view), {c, d} <- use["columns"], is_map_key(@upper, c), into: %{}, do: {c, d["for"]})

  @doc "Every column that a use has in the rows, `map`'s too."
  def columns_of_rows, do: for(u <- @list, {c, d} <- u["columns"], d["for"] != "map", do: c)

  @doc "Does the column hold how far something is moved from its own place?"
  def shift?(column), do: @upper[column]["as"] == "shift"

  @doc "The shown columns of a view, and their rows; what is for the whole map is in none."
  def shown(view), do: for(use <- chain(view), {c, d} <- use["shown"], d["for"] != "map", into: %{}, do: {c, d["for"]})

  @doc "Is it drawn row by row, so that rows can be added and deleted there?"
  def rows?(view), do: Enum.all?(chain(view), &(&1["rows"] != "fixed"))

  @doc "Is this the name of a computed column? It is not read back."
  def computed?(column), do: is_binary(column) and String.ends_with?(column, "_")
end
