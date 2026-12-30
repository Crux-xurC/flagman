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
  @all @path |> File.read!() |> JSON.decode!()
  # (one that is not made yet is only in the tree)
  @list Enum.reject(@all, &(&1["ready"] == false))
  @uses Map.new(@list, &{&1["name"], &1})
  @names Enum.map(@list, & &1["name"])
  # every column over `map`, whose own are in its rows
  @upper for u <- @list, u["name"] != "map", {c, d} <- u["columns"], into: %{}, do: {c, d}

  @doc "Every use, as it is written, those not made yet too."
  def all, do: @all

  @doc "The uses that cannot be opened here, and why."
  def lacks do
    for u <- @all, why = lack(u), into: %{}, do: {u["name"], why}
  end

  defp lack(%{"ready" => false}), do: "not made yet"
  defp lack(use), do: Enum.find_value(use["needs"] || [], &(!FlagHub.Program.find(&1) && "no program `#{&1}` (haskell_svgs)"))

  @doc "Why a view cannot be opened here, if it cannot."
  def lack_of(view), do: Enum.find_value(String.split(view, "+"), &lacks()[&1])

  @doc "Do the arrows give the places there, and not the map (`flow`)?"
  def flow?(view), do: "flow" in String.split(view, "+")

  @doc "A view without the use `flow`: what is under it."
  def below_flow(view), do: view(Enum.join(["map" | List.delete(String.split(view, "+"), "flow")], "+"))

  @doc "The use that has the column; one of none is a person's own, and in `map`."
  def owner(column), do: Enum.find_value(@list, "map", &(is_map_key(&1["columns"], column) && &1["name"]))

  @doc "The uses there are, by name, `map` first."
  def names, do: @names

  @doc """
  A view as it is written here: its uses in their order, none that another stands on.
  Nil if it names something else, or two that would both say one column (`text+uid`); but
  a use may say one anew of what it stands on (`flow`, where a node is).
  """
  def view(text) when is_binary(text) do
    asked = text |> String.split("+") |> Enum.map(&String.trim/1)

    if Enum.all?(asked, &(&1 in @names)) do
      below = for a <- asked, use <- tl(Enum.reverse(under(a))), do: use["name"]
      view = Enum.join(for(n <- @names, n in asked and n not in below, do: n), "+")
      uses = chain(view)
      said = &(Map.keys(&1["columns"]) ++ Map.keys(&1["shown"]))
      apart? = fn a, b -> a not in under(b["name"]) and b not in under(a["name"]) end
      if Enum.all?(for(a <- uses, b <- uses, apart?.(a, b), c <- said.(a), do: c not in said.(b))), do: view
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
