defmodule FlagHub.Dictionary do
  @moduledoc """
  The candidates for one cell of the table (docs/ui.md, "The dictionary"): pure
  suggestions, chosen by a person. The source follows the cell's column: the
  colours the map draws, the nodes an arrow may join (or that may contain a
  node), the icons that were imported (`$XDG_DATA_HOME/flagman/icons`), or words.

  Words come from `$FLAGMAN_DICT`, else `$XDG_DATA_HOME/flagman/dict.json`, in the
  shape of tezcatl's dictionary (`{"lists": {<name>: [{"word", "note"}]}}`, every
  list is read), then from what the column already holds.
  """

  # Thousands of icons may be there: this many are offered before anything is typed.
  # They start as these, and what is picked comes to the front and pushes the last out.
  @few 16
  @first ~w(file folder database terminal user box shield network code braces git-branch search settings globe lock play)

  # the names the window's `rgb` knows
  @colours ["blue", "green", "amber", "grey"]

  # an id is what arcs refer to, a place is the map's to give
  @closed ["id", "from", "to", "at", "node", "merge", "derived"]

  @doc "The dictionary pane's `def` for a cell, or nil if there is no such row."
  def definition(model, id, column) do
    with %{} = row <- Enum.find(FlagHub.Model.view_rows(model, FlagHub.Model.view(model)), &(&1["id"] == id)) do
      {source, candidates} =
        cond do
          FlagHub.Uses.computed?(column) -> {"none", []}
          arrow?(row) -> for_arrow(model, row, column)
          true -> candidates(model, id, column)
        end

      %{
        "id" => id,
        "column" => column,
        "value" => if(is_binary(row[column]), do: row[column], else: ""),
        "source" => source,
        "candidates" => for({word, note} <- candidates, do: %{"word" => word, "note" => note}),
        # so many are shown until something is typed; nil: all
        "few" => if(source == "icons", do: Enum.count(candidates, &(elem(&1, 1) != "")))
      }
    end
  end

  defp arrow?(row), do: !(row["id"] == row["from"] and row["id"] == row["to"])

  # what may contain a node is none that it contains
  defp for_arrow(model, %{"id" => arrow, "to" => id}, column) when column in ["from", "to"] do
    {nodes, _} = FlagHub.Model.held(model)
    contains = column == "from" and FlagHub.Model.kind(model, arrow) == "contain"
    inside = if contains, do: descendants(nodes, [id], MapSet.new()), else: []
    {"nodes", for(n <- nodes, n["id"] not in inside, do: {n["id"], n["label"] || ""})}
  end

  defp for_arrow(model, _row, "kind"),
    do: {"kinds", kinds(model, [{"contain", "its first end holds its second"}, {"iso", "its ends are one thing, written twice"}, {"", "an arrow, and no more"}], &(&1 != "whole"))}

  defp for_arrow(_model, _row, column) when column in ["dash", "thick", "both"],
    do: {"looks", [{"true", ""}, {"", "no"}]}

  # (the colour of its node, in the view that makes it one)
  defp for_arrow(model, _row, "color"), do: candidates(model, nil, "color")
  defp for_arrow(model, _row, column) when column in ["label", "name"], do: candidates(model, nil, column)
  defp for_arrow(_model, _row, _column), do: {"none", []}

  defp candidates(_model, _id, column) when column in @closed, do: {"none", []}
  defp candidates(_model, _id, "color"), do: {"colours", Enum.map(@colours, &{&1, ""})}

  defp candidates(model, _id, "kind"),
    do: {"kinds", kinds(model, [{"whole", "what it holds is one whole"}, {"", "a node, and no more"}], &(&1 not in ["contain", "iso"]))}

  defp candidates(_model, _id, "icon") do
    files = Path.wildcard(Path.join([FlagHub.Model.data_dir(), "icons", "*.svg"]))
    names = files |> Enum.map(&Path.basename(&1, ".svg")) |> Enum.sort()
    there = MapSet.new(names)
    known = Enum.filter(few(), &(&1 in there))
    {few, rest} = Enum.split(known ++ (names -- known), @few)
    {"icons", if(names == [], do: [], else: [{"", "none"}] ++ for(n <- few, do: {n, "at hand"}) ++ for(n <- rest, do: {n, ""}))}
  end

  defp candidates(model, _id, column) do
    used = for n <- FlagHub.Model.view_rows(model, FlagHub.Model.view(model)), is_binary(n[column]), n[column] != "", do: {n[column], "used"}
    {"words", Enum.uniq_by(words() ++ used, &elem(&1, 0))}
  end

  # those that mean something, and a person's own words for others
  defp kinds(model, known, fits?) do
    used = for r <- FlagHub.Model.rows(model), k = FlagHub.Model.kind(model, r["id"]), fits?.(k), do: {k, "used"}
    Enum.uniq_by(known ++ used, &elem(&1, 0))
  end

  @doc "An icon was picked: it is offered first from now on, and the last of the few goes."
  def picked("icon", name) when name != "" do
    names = Enum.take([name | List.delete(few(), name)], @few)
    File.mkdir_p!(Path.dirname(few_path()))
    File.write!(few_path() <> ".tmp", JSON.encode!(names))
    File.rename!(few_path() <> ".tmp", few_path())
  end

  def picked(_column, _value), do: :ok

  # one list for every map; one that cannot be read is as none
  defp few do
    with {:ok, text} <- File.read(few_path()),
         {:ok, [_ | _] = names} <- JSON.decode(text),
         true <- Enum.all?(names, &is_binary/1) do
      names
    else
      _ -> @first
    end
  end

  defp few_path, do: Path.join(FlagHub.Model.data_dir(), "icons.few.json")

  # a node and all it contains: none of them can contain it
  defp descendants(_nodes, [], seen), do: seen

  defp descendants(nodes, [id | rest], seen) do
    if id in seen do
      descendants(nodes, rest, seen)
    else
      kids = for n <- nodes, n["within"] == id, do: n["id"]
      descendants(nodes, kids ++ rest, MapSet.put(seen, id))
    end
  end

  defp words do
    with {:ok, text} <- File.read(path()),
         {:ok, %{"lists" => %{} = lists}} <- JSON.decode(text) do
      for {_name, list} <- lists, is_list(list), %{"word" => w} = e <- list, is_binary(w) do
        {w, if(is_binary(e["note"]), do: e["note"], else: "")}
      end
    else
      _ -> []
    end
  end

  defp path,
    do: System.get_env("FLAGMAN_DICT") || Path.join(FlagHub.Model.data_dir(), "dict.json")
end
