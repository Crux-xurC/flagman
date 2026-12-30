defmodule FlagHub.Model do
  @moduledoc """
  The map model and the operations on it. The hub holds one model and writes the
  rows JSONL back — the file both the map and VisiData read (the hub writes
  what is done on the map, VisiData what is typed in the table; the server settles
  between them, docs/bus.md#two-writers). Every row is an arrow, with `id`, `from` and `to`; one from itself to
  itself, all three the same, is a node (docs/ptopmap.md#d-identity). In the model
  the two are apart, as the panes take them: `nodes`, and the arcs in `cfg`.
  The base is the **plain** map, `id`, `from` and `to`, in a file of its own
  (`orders.plain.jsonl`). What is drawn and what the table shows is `map`, a
  complexification of it: the same rows, with places and names
  (docs/ptopmap.md#d-complexify). A person's edit of rows, in either, is one of the
  plain map, and `map` follows. The other uses (`FlagHub.Uses`) stand on `map` in the
  same way: a view has a file (`orders.color.jsonl`), with every row and column of
  `map`, and its own. In the model these are `given`, by the row's id.
  """

  # the committed example, which a new store starts from; taken in when compiled,
  # as an installed hub has no checkout beside it
  @examples Path.expand("../../../window/examples", __DIR__)
  @external_resource Path.join(@examples, "orders.map.json")
  @external_resource Path.join(@examples, "orders.nodes.jsonl")
  @example_map File.read!(Path.join(@examples, "orders.map.json"))
  @example_nodes File.read!(Path.join(@examples, "orders.nodes.jsonl"))

  alias FlagHub.Uses

  # the columns of the uses over `map`
  @upper Map.keys(Uses.columns())

  # how many moves the activity keeps (the oldest are pushed out)
  @keep_moves 200

  @doc "Load the model from the canonical store."
  def load do
    # rows first: seeding them resets the config beside them
    raw = read_view("map")
    {former, stored} = Map.pop(Map.delete(map_config(), "places"), "arcs", [])
    # a store from before `color` was a use of its own had the colours in `map`: what
    # was seen is seen again
    mixed = not File.exists?(view_path("color")) and Enum.any?(parse_nodes(raw), &(not blank?(&1["color"])))
    was = Uses.view(stored["view"])
    view = if mixed, do: Uses.view("color+" <> (was || "map")), else: was || "color"
    # (a map with no id was never saved: nothing of it is begun)
    cfg = Map.merge(%{"map_id" => new_id(), "branch" => "", "seen" => %{}}, Map.put(stored, "view", view))
    rows = based(parse_nodes(raw), view)
    model = %{cfg: Map.put(cfg, "arcs", []), nodes: [], activity: read_activity(), given: %{}, drawn: %{}, placed: nil}

    # a store from before the arcs were rows has them in the config
    if former != [] and Enum.all?(rows, &(&1["to"] == nil)) do
      ids = for r <- rows, do: r["id"]
      keep_former()
      model = take_rows(model, rows ++ Enum.filter(former, &(&1["from"] in ids and &1["to"] in ids)))
      written(model)
    else
      # so has one that said containment in a column
      # or one name for two rows
      ids = for r <- rows, not blank?(r["id"]), do: r["id"]
      # or colours in `map`
      parted = mixed and raw != @example_nodes and Enum.any?(rows, &(not blank?(&1["color"])))
      if parted or Enum.any?(rows, &(not blank?(&1["within"]))) or ids != Enum.uniq(ids), do: keep_former()
      take_rows(model, rows)
    end
    |> plain_again()
    |> keep_config(stored)
    |> settled()
  end

  # The files may have been edited with no hub there: the one written last says
  # which rows there are. (The hub writes all with the same.) For what a use gives, the
  # last one that has its columns.
  defp based(rows, view) do
    files =
      for v <- Enum.uniq(Uses.names() ++ [view]), {:ok, [_ | _] = there} <- [if(v == "map", do: {:ok, rows}, else: safe_parse(read_view(v)))] do
        {written_at(view_path(v)), v, there}
      end

    files = Enum.sort_by(files, &elem(&1, 0))
    # (a column that is not of the view, as `color` once was in `map`, says what no other does)
    strays = for {_, v, there} <- files, r <- there, reduce: %{} do
      all -> Map.update(all, r["id"], own(Map.drop(r, Map.keys(Uses.columns(v)))), &Map.merge(&1, own(Map.drop(r, Map.keys(Uses.columns(v))))))
    end

    given =
      for {_, v, there} <- files, r <- there, reduce: strays do
        all ->
          # (one hidden in the table is in no row)
          columns = for {c, _} <- Uses.columns(v), Enum.any?(there, &is_map_key(&1, c)), do: c
          Map.put(all, r["id"], Map.merge(Map.drop(all[r["id"]] || %{}, columns), own(Map.take(r, columns))))
      end

    map = written_at(nodes_path())
    # (of files as old as each other `map`'s is the one)
    {last, _, there} = Enum.find(Enum.reverse(files), {map, "map", rows}, fn {time, _, _} -> time > map end)
    rows = attach(Enum.map(there, &Map.drop(&1, @upper)), given, [])

    case safe_parse(read_plain_raw()) do
      {:ok, [_ | _] = base} -> if written_at(plain_path()) > last, do: follow(rows, base), else: rows
      _ -> rows
    end
  end

  # four letters and digits, none taken for another
  defp new_id, do: for(_ <- 1..4, into: "", do: <<Enum.random(~c"abcdefghjkmnpqrstuvwxyz23456789")>>)

  defp written_at(path) do
    case File.stat(path, time: :posix) do
      {:ok, %{mtime: time}} -> time
      _ -> 0
    end
  end

  # the files as the model has them (`map`'s last: what it had may go to the others)
  defp settled(model) do
    for v <- Enum.reverse(views(model)), safe_parse(read_view(v)) != {:ok, view_rows(model, v)}, do: write_view(model, v)
    if read_plain_raw() != plain_to_raw(model), do: write_plain(model)
    model
  end

  @doc """
  The rows of `map` over another plain map: a row that was there keeps its columns, a
  new one has none yet, one that is not there is gone.
  """
  def follow(rows, base) do
    columns = Map.new(rows, &{&1["id"], &1})
    ids = MapSet.new(base, & &1["id"])

    for %{"id" => id} = row <- base do
      # (a node renamed there has its former name for its ends)
      was = if row["from"] == row["to"] and row["from"] not in ids, do: row["from"], else: id
      Map.merge(columns[id] || columns[was] || %{}, Map.take(row, ["id", "from", "to"]))
    end
  end

  @doc "What of the rows is the plain map's."
  def ends(rows), do: Enum.sort(for r <- rows, do: {r["id"], r["from"], r["to"]})

  # numbers found at the start are used ones: kept before a row can be deleted
  defp keep_config(model, stored) do
    if Map.delete(model.cfg, "arcs") != stored, do: write_map(model)
    model
  end

  # a store from before the views: `direct` was written over the plain map. Take it
  # back, and show it as the view it now is.
  defp plain_again(model) do
    {made, nodes} = Enum.split_with(model.nodes, &(&1["derived"] == true))

    {held, others} = held(model)

    with [_ | _] <- made, {:ok, %{"arcs" => arcs}} <- undirect(held, others) do
      keep_former()
      kept = MapSet.new(nodes, & &1["id"])
      inclusions = Enum.filter(model.cfg["arcs"] -- others, &(&1["from"] in kept and &1["to"] in kept))
      node = Map.new(made, &{&1["id"], &1})
      look = Map.new(model.cfg["arcs"], &{{&1["from"], &1["to"]}, looks(&1)})

      arcs =
        for %{"id" => id, "from" => from} = arc <- arcs do
          # what was said on the arrow's node is said on the arrow
          own = Map.reject(node[id] || %{}, fn {k, v} -> k in ["at", "derived"] or v in [nil, "grey"] end)
          own |> Map.merge(look[{from, id}] || look[{from, arc["to"]}] || %{}) |> Map.merge(arc)
        end

      cfg = Map.merge(model.cfg, %{"arcs" => arcs ++ inclusions, "view" => Uses.view("color+direct")})
      # (grey is what an arrow's node was unless someone said another)
      there = for r <- nodes ++ arcs ++ inclusions, do: r["id"]
      given = Map.reject(Map.take(model.given, there), fn {id, own} -> is_map_key(node, id) and own == %{"color" => "grey"} end)
      written(%{model | nodes: nodes, cfg: cfg, given: given})
    else
      _ -> model
    end
  end

  defp written(model) do
    write_view(model, "map")
    write_map(model)
    model
  end

  # the files as they were, beside the new ones; a copy from before stays
  defp keep_former do
    for path <- [nodes_path(), map_path()], File.exists?(path) do
      names = Stream.concat([path <> ".old"], Stream.map(Stream.iterate(2, &(&1 + 1)), &"#{path}.old#{&1}"))
      File.cp(path, Enum.find(names, &(not File.exists?(&1))))
    end
  end

  # --- provisional, and saved (docs/bus.md#d-recipe) ----------------------------

  @doc "What the map has now, as it is saved: every row with what every use gave, what was looked at, the cells."
  def state(model) do
    rows = for r <- rows(model), do: Map.merge(r, model.given[r["id"]] || %{})
    %{"rows" => rows, "seen" => model.cfg["seen"], "with" => Map.take(model.cfg, ["cell", "lattice"]), "sorted" => model.cfg["sorted"] || []}
  end

  @doc """
  The map as it was saved. A number given since is not used again, the moves logged stay,
  and a use that was opened stays opened.
  """
  def back_to(model, %{"rows" => rows} = state) do
    model = take_rows(%{model | given: %{}}, rows)
    opened = Map.new(model.cfg["seen"], fn {use, _} -> {use, []} end)
    cfg = Map.merge(model.cfg, Map.take(state["with"] || %{}, ["cell", "lattice"]))
    %{model | cfg: Map.merge(cfg, %{"sorted" => state["sorted"] || [], "seen" => Map.merge(opened, state["seen"] || %{})})}
  end

  @doc "These uses were opened, or something was decided in them: they are begun."
  def begin(model, uses), do: update_in(model.cfg["seen"], &Map.merge(Map.new(uses, fn u -> {u, []} end), &1))

  @doc "The uses whose columns differ in two states of the map."
  def decided(old, new) do
    by = fn model -> Map.new(state(model)["rows"], &{&1["id"], Map.reject(&1, fn {_, v} -> blank?(v) end)}) end
    {was, is} = {by.(old), by.(new)}

    if was == is do
      []
    else
      for({id, r} <- is, o = was[id] || %{}, o != r, c <- Map.keys(Map.merge(o, r)), c not in ["id", "from", "to"], o[c] != r[c], do: Uses.owner(c)) |> Enum.uniq()
    end
  end

  @doc "These points were looked at in a use, and may be left empty; `:all` of them."
  def look_at(model, use, :all), do: look_at(model, use, for(n <- model.nodes, do: n["id"]))
  def look_at(model, use, ids), do: update_in(model.cfg["seen"], &Map.update(&1, use, ids, fn was -> Enum.uniq(was ++ ids) end))

  @doc "The message that shows the tree in the map's pane: a map like another, only looked at."
  def tree_message(model, tree, rev) do
    {points, arrows} = Enum.split_with(tree, &(&1["from"] == &1["to"]))
    nodes = for p <- points, do: %{"id" => p["id"], "at" => p["at_"], "label" => p["what_"], "color" => p["color"], "icon" => p["icon"]}
    here = Enum.find_value(points, &(&1["here"] == true && &1["id"]))
    def_ = %{"name" => model.cfg["name"], "lattice" => "grid", "view" => "tree", "cell" => [116, 72], "sorted" => model.cfg["sorted"] || []}
    def_ = Map.merge(def_, %{"nodes" => nodes, "arcs" => for(a <- arrows, do: Map.take(a, ["id", "from", "to"])), "here" => here})
    files = model |> views() |> Map.new(&{&1, view_path(&1)}) |> Map.put("tree", tree_path())
    %{"pane" => "map", "rev" => rev, "def" => def_, "can" => ["select"], "files" => files}
  end

  # --- the rows: arrows, the nodes among them ---------------------------------

  @doc """
  The model with these rows as its nodes and arcs. A row typed without its ends is
  a node; an arrow without an id gets one. A node whose id was changed in the table
  still has the former one for its ends: what names it follows.
  """
  def take_rows(model, rows) do
    rows = rows |> Enum.map(&names_as_text/1) |> rename() |> contain()
    rows = own_names(rows, last_used(model, for(r <- rows, do: r["id"])))
    {nodes, arcs} = Enum.split_with(rows, &node?/1)
    # blanks: the table gives every row every column
    arcs = Enum.map(arcs, fn a -> Map.reject(a, fn {_, v} -> v == nil end) end)
    ids = for r <- rows, r["id"], into: MapSet.new(), do: r["id"]
    {arcs, last} = named(arcs, last_used(model, ids))
    # (each has its id now, by which it is kept)
    given = given(nodes ++ arcs)
    nodes = Enum.map(nodes, &Map.drop(&1, ["from", "to" | @upper]))
    arcs = Enum.map(arcs, &Map.drop(&1, @upper))
    %{model | given: given, nodes: nodes, cfg: Map.merge(model.cfg, %{"arcs" => arcs, "last" => last})}
  end

  # a name of digits may be typed, and saved, as a number
  defp names_as_text(row) do
    Map.new(row, fn {k, v} -> {k, if(k in ["id", "from", "to", "within"] and is_number(v), do: to_string(v), else: v)} end)
  end

  # Each row its own name, the nodes first: a node without one, or with another's, gets
  # the next number; so does an arrow (`named/2`), if it has none here.
  defp own_names(rows, last) do
    {rows, {_, taken}} =
      Enum.map_reduce(rows, {last["n"], MapSet.new()}, fn r, {n, taken} ->
        cond do
          not node?(r) -> {r, {n, taken}}
          blank?(r["id"]) or r["id"] in taken -> {Map.merge(r, %{"id" => "n#{n + 1}", "from" => nil, "to" => nil}), {n + 1, taken}}
          true -> {r, {n, MapSet.put(taken, r["id"])}}
        end
      end)

    {rows, _} =
      Enum.map_reduce(rows, taken, fn r, taken ->
        cond do
          node?(r) or blank?(r["id"]) -> {r, taken}
          r["id"] in taken -> {Map.put(r, "id", nil), taken}
          true -> {r, MapSet.put(taken, r["id"])}
        end
      end)

    rows
  end

  # what the uses over `map` have in these rows, by id
  defp given(rows) do
    for %{"id" => id} = r <- rows, own = own(r), own != %{}, into: %{}, do: {id, own}
  end

  # of a row, what someone gave: nothing is no colour, and no shift
  defp own(row) do
    Map.filter(Map.take(row, @upper), fn {c, v} -> if Uses.shift?(c), do: place?(v) and v != [0, 0], else: not blank?(v) end)
  end

  # Rows with what the uses gave to each, but for the columns `said` in them. (A node
  # renamed in the table has its former name for its ends; of two rows of one name the
  # first has it.)
  defp attach(rows, given, said) do
    {rows, _} =
      Enum.map_reduce(rows, given, fn r, left ->
        was = if r["from"] == r["to"], do: r["from"]
        id = Enum.find([r["id"], was], &is_map_key(left, &1))
        {Map.merge(Map.drop(left[id] || %{}, said), r, fn _, kept, typed -> if blank?(typed), do: kept, else: typed end), Map.delete(left, id)}
      end)

    rows
  end

  # The last number given to a node (`n1`, `n2` ...) and to an arrow (`f1` ...). It
  # is kept with the map, so that a deleted one's number is not used again.
  defp last_used(model, ids) do
    for letter <- ["n", "f"], into: %{} do
      there = for id <- ids, is_binary(id), [_, n] <- [Regex.run(~r/^#{letter}(\d+)$/, id)], do: String.to_integer(n)
      {letter, Enum.max([get_in(model.cfg, ["last", letter]) || 0 | there])}
    end
  end

  @doc """
  A new node at `at`, with an id and nothing else: `{model, id}`. Only the plain
  map is added to, by way of `map`; nil on a view that has more nodes than rows.
  """
  def add_node(model, at) do
    if Uses.rows?(view(model)) and place?(at) do
      n = model.cfg["last"]["n"] + 1
      model = put_in(model.cfg["last"]["n"], n)
      {%{model | nodes: model.nodes ++ [%{"id" => "n#{n}", "at" => at}]}, "n#{n}"}
    end
  end

  @doc """
  A new arrow between two nodes, or from one to itself: `{model, id}`. Another
  between the same two is another arrow. Nil on such a view too.
  """
  def add_arc(model, from, to) do
    ids = for n <- model.nodes, do: n["id"]

    if Uses.rows?(view(model)) and from in ids and to in ids do
      n = model.cfg["last"]["f"] + 1
      model = put_in(model.cfg["last"]["f"], n)
      {update_in(model.cfg["arcs"], &(&1 ++ [%{"id" => "f#{n}", "from" => from, "to" => to}])), "f#{n}"}
    end
  end

  @doc """
  Delete rows by id, a node with the arrows that join it: `{model, ids}`, the ids of
  all that went. What a node contains stays. Nil on such a view too.
  """
  def delete(model, ids) do
    nodes = for n <- model.nodes, n["id"] in ids, do: n["id"]
    arrows = for a <- model.cfg["arcs"], a["id"] in ids or a["from"] in nodes or a["to"] in nodes, do: a["id"]
    gone = nodes ++ arrows

    if Uses.rows?(view(model)) and gone != [] do
      rest = fn rows -> Enum.reject(rows, &(&1["id"] in gone)) end
      model = %{model | nodes: rest.(model.nodes), given: Map.drop(model.given, gone)}
      {update_in(model.cfg["arcs"], rest), gone}
    end
  end

  @doc "Bring back rows `ids` of a former model, each to its place among the others."
  def restore(model, former, ids) do
    place = former |> rows() |> Enum.with_index() |> Map.new(fn {r, i} -> {r["id"], i} end)
    there = for r <- rows(model), do: r["id"]
    back = for r <- rows(former), r["id"] in ids and r["id"] not in there, do: r
    model = %{model | given: Map.merge(Map.take(former.given, ids), model.given)}
    # (what was made since comes after)
    put_rows(model, Enum.sort_by(rows(model) ++ back, &(place[&1["id"]] || map_size(place))))
  end

  defp node?(row), do: blank?(row["from"]) and blank?(row["to"]) or (row["id"] == row["from"] and row["id"] == row["to"])
  defp blank?(v), do: v in [nil, ""]

  defp rename(rows) do
    # a node whose id was emptied keeps the name that its ends still say
    there = for r <- rows, not blank?(r["id"]), into: MapSet.new(), do: r["id"]

    rows =
      for r <- rows do
        if blank?(r["id"]) and not blank?(r["from"]) and r["from"] == r["to"] and r["from"] not in there,
          do: Map.put(r, "id", r["from"]),
          else: r
      end

    ids = for r <- rows, node?(r), into: MapSet.new(), do: r["id"]
    # both ends one node that is not there: the row was that node
    new =
      for %{"id" => id, "from" => was, "to" => was} <- rows,
          is_binary(id) and is_binary(was) and was not in ids and id not in ids,
          into: %{},
          do: {was, id}

    if new == %{} do
      rows
    else
      for r <- rows, do: Map.new(r, fn {k, v} -> {k, if(k in ["from", "to", "within"], do: new[v] || v, else: v)} end)
    end
  end

  # Containment is an arrow of kind `contain`. One said in a `within` column becomes it.
  defp contain(rows) do
    said = for %{"within" => p, "id" => id} = r <- rows, node?(r), not blank?(p), p != id, into: %{}, do: {id, p}
    rows = for r <- rows, do: Map.delete(r, "within")

    {rows, left} =
      Enum.map_reduce(rows, said, fn r, left ->
        if r["kind"] == "contain" and is_map_key(left, r["to"]),
          do: {Map.put(r, "from", left[r["to"]]), Map.delete(left, r["to"])},
          else: {r, left}
      end)

    rows ++ for(r <- rows, p = left[r["id"]], do: %{"from" => p, "to" => r["id"], "kind" => "contain"})
  end

  @doc "What a row stands for (docs/ptopmap.md#d-kind): `contain`, `iso`, `whole`, a word of a person's own, or nil."
  def kind(model, id) do
    with word when is_binary(word) <- model.given[id]["kind"], word when word != "" <- String.trim(word), do: word, else: (_ -> nil)
  end

  @doc """
  The nodes, each with the container it is in (`within`), and the arrows that are not
  containment. A node has one container and is in none that it holds: another arrow
  that says so is an arrow like the others, so that it is seen (`doubled/1` says why).
  """
  def held(model) do
    {arcs, within} =
      Enum.flat_map_reduce(whole_arcs(model), %{}, fn %{"from" => p, "to" => id} = a, within ->
        if kind(model, a["id"]) == "contain" and not is_map_key(within, id) and not above?(within, p, id),
          do: {[], Map.put(within, id, p)},
          else: {[a], within}
      end)

    nodes = for n <- model.nodes, do: if(p = within[n["id"]], do: Map.put(n, "within", p), else: n)
    {nodes, arcs}
  end

  @doc """
  The arrows that say a node is in a second container, `{id, why}`: one only follows from
  the others (a composite, which no row says), or the node is to be two, joined by an `iso`.
  """
  def doubled(model) do
    {nodes, arcs} = held(model)
    within = for %{"id" => id, "within" => p} <- nodes, into: %{}, do: {id, p}

    for %{"id" => id, "from" => p, "to" => x} <- arcs, kind(model, id) == "contain" do
      cond do
        above?(within, p, x) -> {id, "#{x} would be in itself"}
        above?(within, within[x], p) -> {id, "#{x} is in #{p} already, by #{within[x]}"}
        true -> {id, "#{x} is in #{within[x]}; if in #{p} too, let it be two nodes, one in each, with an `iso` between"}
      end
    end
  end

  @doc "The nodes that hold several others and have no kind: to be marked `whole`, if a person says so."
  def unmarked(model) do
    {nodes, _} = held(model)
    holds = Enum.frequencies(for %{"within" => p} <- nodes, do: p)
    for %{"id" => id} <- nodes, (holds[id] || 0) > 1, kind(model, id) == nil, do: id
  end

  # is `top` the node `id`, or a container it is in, near or far
  defp above?(_within, id, id), do: true
  defp above?(within, id, top), do: if(p = within[id], do: above?(within, p, top), else: false)

  defp yes?(v), do: v in [true, 1] or (is_binary(v) and String.downcase(v) in ["true", "yes", "1"])

  defp named(arcs, last) do
    {arcs, f} =
      Enum.map_reduce(arcs, last["f"], fn a, n ->
        if blank?(a["id"]), do: {Map.put(a, "id", "f#{n + 1}"), n + 1}, else: {a, n}
      end)

    {arcs, %{last | "f" => f}}
  end

  # --- sort: the numbers closed up --------------------------------------------

  @doc """
  Close up the numbers (docs/ptopmap.md#d-sort): the nodes `n1`, `n2` ... in their
  order, then the arrows, by the nodes they join, `f1`, `f2` ... Other names stay.
  `{:ok, model, names}` with what each renamed one was called and is, or
  `{:error, alone, open}` and nothing changed: the nodes that are joined to
  nothing, not even a container, and the arrows that lack an end.
  """
  def sort(model) do
    arcs = whole_arcs(model)
    open = for a <- model.cfg["arcs"] -- arcs, do: a["id"]

    case {alone(model.nodes, arcs), open} do
      {[], []} -> {:ok, closed_up(model, arcs), names(model, arcs)}
      {alone, open} -> {:error, alone, open}
    end
  end

  # An arrow back to its own node is one: only the identity is nothing.
  defp alone(nodes, arcs) do
    joined = MapSet.new(for a <- arcs, id <- [a["from"], a["to"]], do: id)
    for n <- nodes, n["id"] not in joined, do: n["id"]
  end

  defp in_order(nodes, arcs) do
    place = nodes |> Enum.with_index() |> Map.new(fn {n, i} -> {n["id"], i} end)
    Enum.sort_by(arcs, &{place[&1["from"]], place[&1["to"]]})
  end

  # former name => new one, of those that change
  defp names(model, arcs) do
    groups = [{"n", model.nodes}, {"f", in_order(model.nodes, arcs)}]
    counted? = fn letter, row -> is_binary(row["id"]) and row["id"] =~ ~r/^#{letter}\d+$/ end
    kept = for {letter, rows} <- groups, r <- rows, !counted?.(letter, r), into: MapSet.new(), do: r["id"]

    for {letter, rows} <- groups,
        was = for(r <- rows, counted?.(letter, r), do: r["id"]),
        free = Stream.iterate(1, &(&1 + 1)) |> Stream.map(&"#{letter}#{&1}") |> Stream.reject(&(&1 in kept)),
        {old, new} <- Enum.zip(was, free),
        old != new,
        into: %{},
        do: {old, new}
  end

  defp closed_up(model, arcs) do
    names = names(model, arcs)
    call = fn row, keys -> Map.new(row, fn {k, v} -> {k, if(k in keys, do: name(names, v), else: v)} end) end
    nodes = Enum.map(model.nodes, &call.(&1, ["id"]))
    arcs = Enum.map(in_order(model.nodes, arcs), &call.(&1, ["id", "from", "to"]))
    given = Map.new(model.given, fn {id, v} -> {name(names, id), v} end)
    # a deleted one's number may now be another's: its moves are not
    taken = MapSet.new(Map.values(names))
    moves = Enum.reject(model.activity, &(name(names, &1["id"]) == &1["id"] and node_of(&1["id"]) in taken))

    cfg = Map.merge(model.cfg, %{"arcs" => arcs, "last" => %{"n" => 0, "f" => 0}})

    # a former version has the former names, and is compared by these
    entry = %{"time" => System.os_time(:millisecond), "names" => names}
    cfg = if names == %{}, do: cfg, else: Map.update(cfg, "sorted", [entry], &(&1 ++ [entry]))

    cfg = Map.update!(cfg, "seen", &Map.new(&1, fn {use, ids} -> {use, for(id <- ids, do: names[id] || id)} end))
    model = %{model | nodes: nodes, activity: Enum.map(moves, &call.(&1, ["id"])), cfg: cfg, given: given, drawn: Map.new(model.drawn, fn {id, v} -> {name(names, id), v} end)}
    put_in(model.cfg["last"], last_used(model, for(r <- nodes ++ arcs, do: r["id"])))
  end

  # the merge before a node is named after it, on a view
  defp name(names, id) when is_binary(id) do
    case Regex.run(~r/^(.+)(_merge(?:_\d+)?)$/, id) do
      [_, node, rest] when is_map_key(names, node) -> names[node] <> rest
      _ -> names[id] || id
    end
  end

  defp name(_names, id), do: id

  # (a merge goes by its node)
  defp node_of(id), do: String.replace(id, ~r/_merge(_\d+)?$/, "")

  @doc "Every row, as the file has them: the nodes, then the arcs."
  def rows(model) do
    Enum.map(model.nodes, &Map.merge(&1, %{"from" => &1["id"], "to" => &1["id"]})) ++ model.cfg["arcs"]
  end

  @doc "The map pane message for a client (docs/ui.md pane contract)."
  def map_message(model, rev) do
    shown = shown(model)
    # a view has the moves of `map`, and those of its uses
    # (where `flow` places the nodes, those of `map` lead nowhere)
    uses = for u <- Uses.chain(shown.view), not (u["name"] == "map" and Uses.flow?(shown.view)), do: u["name"]
    moves = Enum.filter(model.activity, &((&1["view"] || "map") in uses))
    arcs = for a <- shown.arcs, do: Map.new(a, &look/1)
    def_ = Map.merge(model.cfg, %{"view" => shown.view, "arcs" => arcs, "nodes" => shown.nodes, "activity" => moves})
    # (of the kinds that are hidden, how many arrows are)
    hidden = Enum.frequencies(for a <- shown.arcs, a["hidden"], do: kind(model, a["id"]))
    def_ = def_ |> Map.drop(["last", "seen", "branch"]) |> Map.put("hidden", hidden)
    # (`sorted` goes along: the window reads a former version by it)
    can = if Uses.rows?(shown.view), do: ["node.move", "node.add", "arc.add", "row.delete", "select"], else: ["node.move", "select"]
    # the table shows the file of what the map shows
    files = Map.new(views(model), &{&1, view_path(&1)})
    %{"pane" => "map", "rev" => rev, "def" => def_, "can" => can, "files" => files}
  end

  # an arc typed in the table may lack an end yet, or name one that is not there
  defp whole_arcs(model) do
    ids = MapSet.new(model.nodes, & &1["id"])
    Enum.filter(model.cfg["arcs"], &(&1["from"] in ids and &1["to"] in ids))
  end

  # and its yes or no may be text
  defp look({k, v}) when k in ["dash", "thick", "both", "head"],
    do: {k, yes?(v)}

  defp look({"label", v}) when not is_binary(v), do: {"label", to_string(v)}
  defp look(pair), do: pair

  @doc "Apply a pane event; `{model, changed?}` — only a node move changes it."
  def apply(model, %{"on" => "node.move", "id" => id, "by" => %{} = by} = event) when is_binary(id),
    do: {shift(model, %{id => by}, %{id => event["from"]}), true}

  def apply(model, %{"on" => "node.move", "id" => id, "at" => at} = event) when is_binary(id) do
    # a node the window placed has no `at` here: the window says where it was
    {place(model, %{id => at}, %{id => event["from"]}), true}
  end

  def apply(model, _event), do: {model, false}

  @doc """
  Take rows from the table, saved while it had the file of `view`: every column is
  there, and each goes to its own. What the other uses gave stays, by the row's id. A
  node's move is logged. A node stays one, whatever is typed over its ends: its
  arrows need it. A column that no row has was hidden in the table, not emptied.
  """
  def put_rows(model, rows, view \\ "map") do
    rows = unhide(model, rows, view)
    rows = attach(rows, model.given, Map.keys(Uses.columns(view)))
    were = MapSet.new(model.nodes, & &1["id"])
    keep = &if(&1["id"] in were, do: Map.merge(&1, %{"from" => &1["id"], "to" => &1["id"]}), else: &1)
    new = take_rows(model, Enum.map(rows, keep))
    model = put_nodes(%{model | given: new.given}, new.nodes)
    %{model | cfg: Map.merge(model.cfg, Map.take(new.cfg, ["arcs", "last"]))}
  end

  # The table saves the columns it shows. One that is hidden there is in no row, where
  # an empty one is in all: it is as it was. (One of no use may have been renamed:
  # then there is another.)
  defp unhide(model, rows, view) do
    case hidden(model, rows, view) do
      [] ->
        rows

      ["id" | _] ->
        view_rows(model, view)

      columns ->
        was = Map.new(view_rows(model, view), &{&1["id"], Map.take(&1, columns)})
        for r <- rows, do: Map.merge(was[r["id"]] || %{}, r)
    end
  end

  defp hidden(_model, [], _view), do: []

  defp hidden(model, rows, view) do
    there = for r <- rows, {c, _} <- r, into: MapSet.new(), do: c
    ours = for r <- view_rows(model, view), {c, v} <- r, v != nil, into: MapSet.new(), do: c
    known = ["id", "from", "to" | Uses.columns_of_rows()]
    renamed = Enum.any?(there, &(&1 not in known and &1 not in ours))
    gone = for c <- ours, c not in there, c in known or not renamed, do: c
    if "id" in gone, do: ["id" | gone], else: gone
  end

  @doc """
  Take new nodes, logging each node whose place changed as a move
  (`id`, `from`, `to`, `time` in ms). `origins` gives a former place for nodes
  whose row had none; without one there is nothing to draw from, so no move.
  """
  def put_nodes(model, nodes, origins \\ %{}) do
    old = Map.new(model.nodes, fn n -> {n["id"], n["at"]} end)
    to = for %{"id" => id, "at" => at} <- nodes, Map.has_key?(old, id), do: {id, at}
    log(%{model | nodes: nodes}, to, &(old[&1] || origins[&1]), %{})
  end

  defp log(model, to, from, more) do
    now = System.os_time(:millisecond)

    moves =
      for {id, at} <- to, was = from.(id), place?(was) and place?(at) and was != at do
        Map.merge(more, %{"id" => id, "from" => was, "to" => at, "time" => now})
      end

    %{model | activity: Enum.take(model.activity ++ moves, -@keep_moves)}
  end

  @doc "Give each node named in `at` its new place (nil: none of its own)."
  def place(model, at, origins) do
    put = fn n -> if Map.has_key?(at, n["id"]), do: Map.put(n, "at", at[n["id"]]), else: n end
    put_nodes(model, Enum.map(model.nodes, put), origins)
  end

  @doc """
  Move what `direct` draws and `map` does not: an arrow's node (the column `node` of
  the arrow's row) or the merge before a node (`merge` of the node's). By its name
  there, `%{"row", "column", "by", "at"}`: `by` is how far it is from where it would
  stand by itself, so that it follows what it is between; `at` is for the log.
  """
  def shift(model, moves, origins) do
    ids = MapSet.new(rows(model), & &1["id"])

    model =
      for {_, %{"row" => row, "column" => c, "by" => by}} <- moves, row in ids and Uses.shift?(c), reduce: model do
        model -> give(model, row, c, by)
      end

    log(model, for({id, m} <- moves, do: {id, m["at"]}), &origins[&1], %{"view" => "direct"})
  end

  @doc "Put a value in one cell; an empty one clears it. As a table edit would."
  def set_cell(model, id, column, value) do
    value = if value == "", do: nil, else: value
    set = fn row -> if row["id"] == id, do: Map.put(row, column, value), else: row end

    cond do
      column in @upper -> give(model, id, column, value)
      Enum.any?(model.nodes, &(&1["id"] == id)) -> put_nodes(model, Enum.map(model.nodes, set))
      true -> update_in(model.cfg["arcs"], fn arcs -> Enum.map(arcs, set) end)
    end
  end

  # one value of a use over `map`
  defp give(model, id, column, value) do
    own = own(Map.put(model.given[id] || %{}, column, value))
    %{model | given: if(own == %{}, do: Map.delete(model.given, id), else: Map.put(model.given, id, own))}
  end

  defp place?([a, b]) when is_number(a) and is_number(b), do: true
  defp place?(_), do: false

  # --- what is shown: `map`, or what stands on it --------------------------------

  @doc "What is shown: a use, or several (`color+direct`)."
  def view(model), do: Uses.view(model.cfg["view"]) || "map"

  @doc "Show another."
  def set_view(model, view) do
    case Uses.view(view) do
      nil -> model
      # (what was drawn is of other places)
      v -> put_in((if Uses.flow?(v) == Uses.flow?(view(model)), do: model, else: %{model | drawn: %{}}).cfg["view"], v)
    end
  end

  @doc """
  Ask `flow` for the places, if the view has it: they are in `placed`, by id, or
  `{:error, why}`, and then the map's own are shown.
  """
  def flowed(model) do
    placed =
      if Uses.flow?(view(model)) do
        with {:ok, by_id} <- FlagHub.Flow.shown(model), do: by_id
      end

    %{model | placed: placed}
  end

  # each drawn where `flow` has it; a container has no place there
  defp put_placed(nodes, placed) when is_map(placed) do
    for n <- nodes, do: if(p = placed[n["id"]], do: Map.put(n, "at", p["at_"]), else: Map.delete(n, "at"))
  end

  defp put_placed(nodes, _), do: nodes

  @doc """
  What the map shows, `%{view, nodes, arcs}`: the same rows in any view, with the
  columns of its uses. In `direct` an arrow is drawn as a node, and has the column
  `node`; where two or more arrive they are merged, and that node has the column
  `merge`; both are empty until it is moved. The window draws the rest from these
  (docs/ptopmap.md#d-views). What holds others has a `within` on each of them where
  `contain` is shown; elsewhere it is a node with its arrows. What is hidden (`hide`) is
  there, marked `hidden`, for the places are found with it.
  """
  def shown(model) do
    view = view(model)
    {nodes, arcs} = if Uses.contain?(view), do: held(model), else: {model.nodes, whole_arcs(model)}
    {nodes, arcs} = hide(model, nodes, arcs)
    more = extra(model, view)
    # (an empty shift says that there is something to move; an empty colour nothing)
    full = fn rows -> for r <- rows, do: Map.merge(r, Map.reject(more.(r["id"]), fn {c, v} -> v == nil and not Uses.shift?(c) end)) end
    %{view: view, nodes: put_placed(full.(nodes), model.placed), arcs: full.(arcs)}
  end

  # The arrows of a kind that is hidden, and what holds others and is left with no arrow in
  # sight, unless it is marked `whole`. (An `iso` leads both ways.)
  defp hide(model, nodes, arcs) do
    kinds = model.cfg["hidden"] || []
    arcs = for a <- arcs, k = {kind(model, a["id"])} do
      a = if elem(k, 0) in kinds, do: Map.put(a, "hidden", true), else: a
      if k == {"iso"}, do: Map.put(a, "both", true), else: a
    end

    seen = for a <- arcs, !a["hidden"], id <- [a["from"], a["to"]], into: MapSet.new(), do: id
    holds = for a <- arcs, a["hidden"], kind(model, a["id"]) == "contain", into: MapSet.new(), do: a["from"]
    nodes = for %{"id" => id} = n <- nodes, do: if(id in holds and id not in seen and kind(model, id) != "whole", do: Map.put(n, "hidden", true), else: n)
    {nodes, arcs}
  end

  # by a row's id, the columns that the uses of a view have there, empty ones too
  defp extra(model, view) do
    on = on(model)
    columns = Uses.columns(view)
    # (a row that a column is not for now keeps what it had)
    fn id -> for {c, for_} <- columns, v = {model.given[id][c]}, id in on[for_] or v != {nil}, into: %{}, do: {c, elem(v, 0)} end
  end

  # the ids of the rows that a column may be for (docs/ptopmap.md#d-adjoint)
  defp on(model) do
    relations = for a <- whole_arcs(model), kind(model, a["id"]) not in ["contain", "iso"], do: a
    arrive = Enum.frequencies_by(relations, & &1["to"])
    ids = fn rows -> for r <- rows, into: MapSet.new(), do: r["id"] end

    %{
      "node" => ids.(model.nodes),
      "arrow" => ids.(model.cfg["arcs"]),
      "row" => ids.(rows(model)),
      "relation" => ids.(relations),
      "merged" => for({id, n} <- arrive, n >= 2, into: MapSet.new(), do: id)
    }
  end

  @doc "Every row, with the columns a view has over those of `map`."
  def view_rows(model, view) do
    more = extra(model, view)
    for r <- rows(model), do: Map.merge(r, more.(r["id"]))
  end

  @doc """
  The rows as the table has them in a view: with the shown columns, whose values the
  window computes and says (`drawn`, by id), or `flow` (`placed`). Other views may have
  the nodes elsewhere: what is drawn now is not said of them.
  """
  def table_rows(model, view) do
    on = on(model)
    shown = Uses.shown(view)
    drawn = if Uses.flow?(view) == Uses.flow?(view(model)), do: model.drawn, else: %{}
    placed = if Uses.flow?(view) and is_map(model.placed), do: model.placed, else: %{}

    for r <- view_rows(model, view) do
      # an arrow may still bear a node's name for an instant: a node's row is a node's
      for {c, for_} <- shown, r["id"] in on[for_], into: r, do: {c, placed[r["id"]][c] || drawn[r["id"]][c]}
    end
  end

  @doc "Do these rows, saved in a view, say of its uses what the model has?"
  def same_columns?(model, rows, view) do
    columns = Map.keys(Uses.columns(view))
    whole = hidden(model, rows, view) == []
    said = fn rows, columns -> Enum.sort(for r <- rows, own = Map.reject(Map.take(r, columns), fn {_, v} -> v == nil end), own != %{}, do: {r["id"], own}) end
    whole and said.(rows, @upper) == said.(view_rows(model, view), columns)
  end

  @doc "Does this text of a file say these rows, the shown columns too?"
  def says?(raw, rows) do
    full = fn rows -> for r <- rows, do: Map.reject(r, fn {_, v} -> v == nil end) end
    full.(read_rows(raw)) == full.(rows)
  rescue
    _ -> false
  end

  @doc "Take what the window computed, `%{id => %{column => value}}`."
  def draw(model, drawn) do
    known = Map.keys(Uses.shown(view(model)))
    %{model | drawn: for({id, row} <- drawn, is_map(row), into: %{}, do: {id, Map.take(row, known)})}
  end

  defp looks(arc), do: Map.drop(arc, ["id", "from", "to", "label"])

  # `undirect` (haskell_svgs) over nodes and arcs
  defp undirect(nodes, arcs) do
    ids = MapSet.new(nodes, & &1["id"])

    nodes =
      for n <- nodes do
        n = Map.take(n, ["id", "label", "within", "derived"])
        if n["within"] in ids, do: n, else: Map.delete(n, "within")
      end

    l0 = %{"map" => "map", "nodes" => nodes, "arcs" => Enum.map(arcs, &Map.take(&1, ["id", "from", "to"]))}
    tmp = Path.join(System.tmp_dir!(), "flagman-l0-#{:erlang.unique_integer([:positive])}-#{System.pid()}.json")
    File.write!(tmp, JSON.encode!(l0))

    try do
      case System.cmd("undirect", ["--once", "undirect.map", JSON.encode!(%{"path" => tmp})], stderr_to_stdout: true) do
        {out, 0} -> {:ok, JSON.decode!(out)}
        {out, _} -> {:error, out}
      end
    rescue
      e -> {:error, Exception.message(e)}
    after
      File.rm(tmp)
    end
  end

  # --- the node rows as raw text (the shared file) --------------------------

  @doc "The rows in a file's text, without the columns that are computed."
  def parse_nodes(raw) do
    for row <- read_rows(raw), do: row |> Map.reject(fn {c, _} -> Uses.computed?(c) end) |> typed_place()
  end

  @doc "The rows of a file's text, as they are."
  def read_rows(raw) do
    raw
    |> String.split("\n", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "//")))
    |> Enum.map(&JSON.decode!/1)
  end

  # VisiData saves a retyped `at` cell as text ("[2, 3]"): read it as the place
  defp typed_place(row) do
    Map.new(row, fn {k, v} ->
      with true <- (k == "at" or Uses.shift?(k)) and is_binary(v), {:ok, at} <- JSON.decode(v), true <- place?(at) do
        {k, at}
      else
        _ -> {k, v}
      end
    end)
  end

  @doc "Try to parse; `{:ok, nodes}` or `:error` (e.g. a half-written file)."
  def safe_parse(raw) do
    {:ok, parse_nodes(raw)}
  rescue
    _ -> :error
  end

  def nodes_to_raw(nodes) do
    (nodes |> Enum.map(&row_to_raw/1) |> Enum.join("\n")) <> "\n"
  end

  # Keys in one order, whatever the row: the table takes its columns from the
  # rows, and they must not shift under the cursor when the hub writes.
  @columns ["id", "from", "to", "kind", "name", "what_", "go_", "open_", "path", "file_", "state_", "left_", "can_", "why_", "here", "icon", "label", "color", "at", "at_", "lane", "rank_", "lane_", "size_", "uid_", "node", "node_at_", "merge", "merge_at_", "derived", "use", "also", "branch"]
  defp row_to_raw(row) do
    rest = Enum.sort(Map.keys(row) -- @columns)
    keys = Enum.filter(@columns, &is_map_key(row, &1)) ++ rest
    "{" <> Enum.map_join(keys, ",", &(JSON.encode!(&1) <> ":" <> JSON.encode!(row[&1]))) <> "}"
  end

  @doc "The views whose files are kept: each use's, and the one shown."
  def views(model), do: Enum.uniq(Uses.names() ++ [view(model)])

  @doc "The file of a view: `map`'s is the node store, the others are beside it (`orders.color.jsonl`)."
  def view_path("map"), do: nodes_path()
  def view_path(view), do: String.replace_suffix(beside(nodes_path(), view), ".json", ".jsonl")

  def read_view(view) do
    case File.read(view_path(view)) do
      {:ok, s} -> s
      _ -> ""
    end
  end

  @doc "Write the file of a view; what was written."
  def write_view(model, view) do
    raw = nodes_to_raw(table_rows(model, view))
    File.write!(view_path(view), raw)
    raw
  end

  @doc "The plain map's file, beside the rows of `map` (`orders.plain.jsonl`)."
  def plain_path, do: String.replace_suffix(beside(nodes_path(), "plain"), ".json", ".jsonl")

  def read_plain_raw do
    case File.read(plain_path()) do
      {:ok, s} -> s
      _ -> ""
    end
  end

  defp plain_to_raw(model), do: nodes_to_raw(for r <- rows(model), do: Map.take(r, ["id", "from", "to"]))

  @doc "Write the plain map; what was written."
  def write_plain(model) do
    raw = plain_to_raw(model)
    replace(plain_path(), raw)
    raw
  end

  @doc "Write the map config (all but the rows) beside them, replacing it whole."
  def write_map(model), do: replace(map_path(), JSON.encode!(Map.delete(model.cfg, "arcs")) <> "\n")

  @doc "Write the movement log (`{\"moves\": [...]}`), beside the rows too."
  def write_activity(model),
    do: replace(moves_path(), JSON.encode!(%{"moves" => model.activity}) <> "\n")

  @doc "Write a file whole, in the place of the former."
  def replace(path, text) do
    tmp = path <> ".tmp"
    File.write!(tmp, text)
    File.rename!(tmp, path)
  end

  # a log: a missing or unreadable one is an empty one
  defp read_activity do
    # (its name until 2026-12-30, which is another thing's in tezcatl)
    former = beside(nodes_path(), "activity")
    if not File.exists?(moves_path()) and File.exists?(former), do: File.rename(former, moves_path())

    with {:ok, s} <- File.read(moves_path()),
         {:ok, %{"moves" => moves}} when is_list(moves) <- JSON.decode(s) do
      moves
    else
      _ -> []
    end
  end

  # --- the store ------------------------------------------------------------

  # the working copy, else the committed example (read, never written)
  defp map_config do
    case File.read(map_path()) do
      {:ok, s} -> JSON.decode!(s)
      _ -> JSON.decode!(@example_map)
    end
  end

  @doc """
  The node store, shared with the window: `$FLAGMAN_NODES`, else the default
  store the window also computes (`$XDG_DATA_HOME/flagman/orders.nodes.jsonl`),
  seeded from the committed example when missing so a plain run never writes it.
  """
  def nodes_path do
    case System.get_env("FLAGMAN_NODES") do
      nil -> ensure_store()
      path -> path
    end
  end

  @doc """
  The map config: `$FLAGMAN_MAP`, else the file beside the node rows
  (`orders.nodes.jsonl` -> `orders.map.json`). The window computes the same path.
  """
  def map_path, do: System.get_env("FLAGMAN_MAP") || beside(nodes_path(), "map")

  @doc "The movement log, beside the node rows (`orders.moves.json`)."
  def moves_path, do: beside(nodes_path(), "moves")

  @doc "The draft for tezcatl's `activity.json`, a person's (`orders.effects.jsonl`, `FlagHub.Activity`)."
  def effects_path, do: String.replace_suffix(beside(nodes_path(), "effects"), ".json", ".jsonl")

  @doc "The tree of what was made of the map, for the table (`orders.tree.jsonl`)."
  def tree_path, do: tree_of(nodes_path())
  defp tree_of(nodes), do: String.replace_suffix(beside(nodes, "tree"), ".json", ".jsonl")

  defp beside(nodes, what) do
    stem = nodes |> String.replace_suffix(".jsonl", "") |> String.replace_suffix(".nodes", "")
    "#{stem}.#{what}.json"
  end

  defp default_store, do: Path.join(data_dir(), "orders.nodes.jsonl")

  @doc "Where flagman keeps its data."
  def data_dir do
    base = System.get_env("XDG_DATA_HOME") || Path.join(System.user_home!(), ".local/share")
    Path.join(base, "flagman")
  end

  defp ensure_store do
    store = default_store()

    unless File.exists?(store) do
      File.mkdir_p!(Path.dirname(store))

      # fresh rows start from the example's arcs, not a former map's, unmoved
      File.rm(beside(store, "map"))
      for(what <- ["moves", "activity"], do: File.rm(beside(store, what)))
      File.rm(tree_of(store))
      for what <- ["plain" | tl(Uses.names())], do: File.rm(Path.rootname(beside(store, what)) <> ".jsonl")
      File.write!(store, @example_nodes)
    end

    store
  end
end
