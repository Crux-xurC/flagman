defmodule FlagHub.Model do
  @moduledoc """
  The map model and the operations on it. The hub holds one model and writes the
  rows JSONL back — the file both the map and VisiData read (the hub is the
  writer for map-origin edits; a VisiData save is picked up by the server's file
  watch). Every row is an arrow, with `id`, `from` and `to`; one from itself to
  itself, all three the same, is a node (docs/ptopmap.md#d-identity). In the model
  the two are apart, as the panes take them: `nodes`, and the arcs in `cfg`.
  The base is the **plain** map, `id`, `from` and `to`, in a file of its own
  (`orders.plain.jsonl`). What is drawn and what the table shows is `map`, a
  complexification of it: the same rows, with places, names, colours
  (docs/ptopmap.md#d-complexify). A person's edit of rows, in either, is one of the
  plain map, and `map` follows. The view `direct` is computed from it each time it is
  shown, never written over it (docs/ptopmap.md#d-views).
  The map config (name, lattice, cell, view) is kept in a file beside the rows, so a
  guide change survives a restart; so is the activity, the log of what moved. Pure functions over
  `%{cfg: map-config, nodes: [row, ...], activity: [move, ...]}`.
  """

  # the committed example, which a new store starts from; taken in when compiled,
  # as an installed hub has no checkout beside it
  @examples Path.expand("../../../window/examples", __DIR__)
  @external_resource Path.join(@examples, "orders.map.json")
  @external_resource Path.join(@examples, "orders.nodes.jsonl")
  @example_map File.read!(Path.join(@examples, "orders.map.json"))
  @example_nodes File.read!(Path.join(@examples, "orders.nodes.jsonl"))

  # how many moves the activity keeps (the oldest are pushed out)
  @keep_moves 200

  @doc "Load the model from the canonical store."
  def load do
    # rows first: seeding them resets the config beside them
    rows = based(parse_nodes(read_nodes_raw()))
    {former, cfg} = Map.pop(map_config(), "arcs", [])
    model = %{cfg: Map.put(cfg, "arcs", []), nodes: [], activity: read_activity()}

    # a store from before the arcs were rows has them in the config
    if former != [] and Enum.all?(rows, &(&1["to"] == nil)) do
      ids = for r <- rows, do: r["id"]
      keep_former()
      model = take_rows(model, rows ++ Enum.filter(former, &(&1["from"] in ids and &1["to"] in ids)))
      written(model)
    else
      # so has one that said containment in a column
      if Enum.any?(rows, &(not blank?(&1["within"]))), do: keep_former()
      take_rows(model, rows)
    end
    |> plain_again()
    |> keep_last(cfg["last"])
    |> settled(rows)
  end

  # The plain map was edited since `map` was written: its rows it is. Else the
  # table's are, as they may have been edited with no hub there.
  defp based(rows) do
    with {:ok, %{mtime: plain}} <- File.stat(plain_path(), time: :posix),
         {:ok, %{mtime: map}} when plain > map <- File.stat(nodes_path(), time: :posix),
         {:ok, [_ | _] = base} <- safe_parse(read_plain_raw()) do
      follow(rows, base)
    else
      _ -> rows
    end
  end

  # both files as the model has them
  defp settled(model, rows) do
    if ends(rows) != ends(rows(model)), do: write_nodes(model)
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
  defp keep_last(model, stored) do
    if model.cfg["last"] != stored, do: write_map(model)
    model
  end

  # a store from before the views: `direct` was written over the plain map. Take it
  # back, and show it as the view it now is, its nodes where they were.
  defp plain_again(model) do
    {made, nodes} = Enum.split_with(model.nodes, &(&1["derived"] == true))

    {held, others} = held(model)

    with [_ | _] <- made, {:ok, %{"arcs" => arcs}} <- engine("undirect", held, others) do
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

      places = for %{"id" => id, "at" => at} <- made, place?(at), into: %{}, do: {id, at}
      cfg = Map.merge(model.cfg, %{"arcs" => arcs ++ inclusions, "view" => "direct", "places" => %{"direct" => places}})
      written(%{model | nodes: nodes, cfg: cfg})
    else
      _ -> model
    end
  end

  defp written(model) do
    write_nodes(model)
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

  # --- the rows: arrows, the nodes among them ---------------------------------

  @doc """
  The model with these rows as its nodes and arcs. A row typed without its ends is
  a node; an arrow without an id gets one. A node whose id was changed in the table
  still has the former one for its ends: what names it follows.
  """
  def take_rows(model, rows) do
    rows = rows |> rename() |> contain()
    {nodes, arcs} = Enum.split_with(rows, &node?/1)
    # blanks: the table gives every row every column
    arcs = Enum.map(arcs, fn a -> Map.reject(a, fn {_, v} -> v == nil end) end)
    ids = for r <- rows, r["id"], into: MapSet.new(), do: r["id"]

    nodes = Enum.map(nodes, &Map.drop(&1, ["from", "to"]))
    {arcs, last} = named(arcs, last_used(model, ids))
    %{model | nodes: nodes, cfg: Map.merge(model.cfg, %{"arcs" => arcs, "last" => last})}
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
  map is added to, by way of `map`; nil on another view.
  """
  def add_node(model, at) do
    if view(model) == "map" and place?(at) do
      n = model.cfg["last"]["n"] + 1
      model = put_in(model.cfg["last"]["n"], n)
      {%{model | nodes: model.nodes ++ [%{"id" => "n#{n}", "at" => at}]}, "n#{n}"}
    end
  end

  @doc """
  A new arrow between two nodes, or from one to itself: `{model, id}`. Another
  between the same two is another arrow. Nil on another view than `map`.
  """
  def add_arc(model, from, to) do
    ids = for n <- model.nodes, do: n["id"]

    if view(model) == "map" and from in ids and to in ids do
      n = model.cfg["last"]["f"] + 1
      model = put_in(model.cfg["last"]["f"], n)
      {update_in(model.cfg["arcs"], &(&1 ++ [%{"id" => "f#{n}", "from" => from, "to" => to}])), "f#{n}"}
    end
  end

  defp node?(row), do: blank?(row["from"]) and blank?(row["to"]) or (row["id"] == row["from"] and row["id"] == row["to"])
  defp blank?(v), do: v in [nil, ""]

  defp rename(rows) do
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

  # Containment is an arrow, marked `in`. One said in a `within` column becomes it.
  defp contain(rows) do
    said = for %{"within" => p, "id" => id} = r <- rows, node?(r), not blank?(p), p != id, into: %{}, do: {id, p}
    rows = for r <- rows, do: Map.delete(r, "within")

    {rows, left} =
      Enum.map_reduce(rows, said, fn r, left ->
        if yes?(r["in"]) and is_map_key(left, r["to"]),
          do: {Map.put(r, "from", left[r["to"]]), Map.delete(left, r["to"])},
          else: {r, left}
      end)

    rows ++ for(r <- rows, p = left[r["id"]], do: %{"from" => p, "to" => r["id"], "in" => true})
  end

  @doc """
  The nodes, each with the container it is in (`within`), and the arrows that are not
  containment. A node has one container and is in none that it holds: another arrow
  that says so is an arrow like the others, so that it is seen.
  """
  def held(model) do
    {arcs, within} =
      Enum.flat_map_reduce(whole_arcs(model), %{}, fn %{"from" => p, "to" => id} = a, within ->
        if yes?(a["in"]) and not is_map_key(within, id) and not above?(within, p, id),
          do: {[], Map.put(within, id, p)},
          else: {[Map.delete(a, "in")], within}
      end)

    nodes = for n <- model.nodes, do: if(p = within[n["id"]], do: Map.put(n, "within", p), else: n)
    {nodes, arcs}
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
    places = for {view, at} <- model.cfg["places"] || %{}, into: %{}, do: {view, Map.new(at, fn {id, v} -> {name(names, id), v} end)}

    cfg = Map.merge(model.cfg, %{"arcs" => arcs, "last" => %{"n" => 0, "f" => 0}})
    cfg = if places == %{}, do: cfg, else: Map.put(cfg, "places", places)

    # a former version has the former names, and is compared by these
    entry = %{"time" => System.os_time(:millisecond), "names" => names}
    cfg = if names == %{}, do: cfg, else: Map.update(cfg, "sorted", [entry], &(&1 ++ [entry]))

    model = %{model | nodes: nodes, activity: Enum.map(model.activity, &call.(&1, ["id"])), cfg: cfg}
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

  @doc "Every row, as the file has them: the nodes, then the arcs."
  def rows(model) do
    Enum.map(model.nodes, &Map.merge(&1, %{"from" => &1["id"], "to" => &1["id"]})) ++ model.cfg["arcs"]
  end

  @doc "The map pane message for a client (docs/ui.md pane contract)."
  def map_message(model, rev) do
    shown = shown(model)
    moves = Enum.filter(model.activity, &((&1["view"] || "map") == shown.view))
    arcs = for a <- shown.arcs, do: Map.new(a, &look/1)
    def_ = Map.merge(model.cfg, %{"view" => shown.view, "arcs" => arcs, "nodes" => shown.nodes, "activity" => moves})
    def_ = Map.drop(def_, ["places", "last"])
    # (`sorted` goes along: the window reads a former version by it)
    can = if shown.view == "map", do: ["node.move", "node.add", "arc.add", "select"], else: ["node.move", "select"]
    %{"pane" => "map", "rev" => rev, "def" => def_, "can" => can}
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
  def apply(model, %{"on" => "node.move", "id" => id, "at" => at} = event) when is_binary(id) do
    # a node the window placed has no `at` here: the window says where it was
    {place(model, %{id => at}, %{id => event["from"]}), true}
  end

  def apply(model, _event), do: {model, false}

  @doc """
  Take rows from the table (the file), as `take_rows/2`; a node's move is logged.
  A node stays one, whatever is typed over its ends: its arrows need it.
  """
  def put_rows(model, rows) do
    were = MapSet.new(model.nodes, & &1["id"])
    keep = &if(&1["id"] in were, do: Map.merge(&1, %{"from" => &1["id"], "to" => &1["id"]}), else: &1)
    new = take_rows(model, Enum.map(rows, keep))
    put_in(put_nodes(model, new.nodes).cfg["arcs"], new.cfg["arcs"])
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

  @doc """
  Give each node named in `at` its new place (nil: none of its own). On another
  view than `map` the place is that view's, and `map` keeps its own.
  """
  def place(model, at, origins) do
    case view(model) do
      "map" ->
        put = fn n -> if Map.has_key?(at, n["id"]), do: Map.put(n, "at", at[n["id"]]), else: n end
        put_nodes(model, Enum.map(model.nodes, put), origins)

      view ->
        plain = Map.new(model.nodes, &{&1["id"], &1["at"]})
        own = get_in(model.cfg, ["places", view]) || %{}
        places = own |> Map.merge(at) |> Map.reject(fn {_, v} -> v == nil end)
        cfg = Map.put(model.cfg, "places", Map.put(model.cfg["places"] || %{}, view, places))
        log(%{model | cfg: cfg}, at, &(own[&1] || plain[&1] || origins[&1]), %{"view" => view})
    end
  end

  @doc "Put a value in one cell; an empty one clears it. As a table edit would."
  def set_cell(model, id, column, value) do
    value = if value == "", do: nil, else: value
    set = fn row -> if row["id"] == id, do: Map.put(row, column, value), else: row end

    if Enum.any?(model.nodes, &(&1["id"] == id)),
      do: put_nodes(model, Enum.map(model.nodes, set)),
      else: update_in(model.cfg["arcs"], fn arcs -> Enum.map(arcs, set) end)
  end

  defp place?([a, b]) when is_number(a) and is_number(b), do: true
  defp place?(_), do: false

  # --- the views, computed from the plain map ---------------------------------

  @doc "What is shown: `map`, or `direct`, computed from it."
  def view(model), do: if(model.cfg["view"] == "direct", do: "direct", else: "map")

  @doc "Show another view. `{:ok, model}`, or `{:error, output}` if it cannot be made."
  def set_view(model, view) when view in ["map", "direct"] do
    model = %{model | cfg: Map.put(model.cfg, "view", view)}
    with {:ok, _} <- compute(model), do: {:ok, model}
  end

  @doc """
  What the map shows: `%{view, nodes, arcs}`. If the view cannot be made (the
  engine is not there), `map`.
  """
  def shown(model) do
    case compute(model) do
      {:ok, shown} -> shown
      {:error, _} -> as_map(model)
    end
  end

  defp as_map(model) do
    {nodes, arcs} = held(model)
    %{view: "map", nodes: nodes, arcs: arcs}
  end

  defp compute(model) do
    case view(model) do
      "direct" -> directed(model)
      _ -> {:ok, as_map(model)}
    end
  end

  # `flag-direct` over the whole map: each arrow a node of its own id, a merge
  # where several arrive, containment as arcs. A node keeps its row, an arrow's
  # node has the arrow's text and colour; a place given in this view comes first.
  # A new node without one is seated by the window.
  defp directed(model) do
    {held, arcs} = held(model)

    with {:ok, made} <- engine("direct", held, arcs) do
      said = fn row -> Map.reject(Map.take(row, ["label", "color"]), fn {_, v} -> blank?(v) end) end
      row = Map.new(arcs, &{&1["id"], said.(&1)}) |> Map.merge(Map.new(model.nodes, &{&1["id"], &1}))
      places = get_in(model.cfg, ["places", "direct"]) || %{}

      nodes =
        for %{"id" => id} = n <- made["nodes"] do
          # blanks do not hide the engine's defaults
          kept = Map.reject(row[id] || %{}, fn {_, v} -> v == nil end)
          at = if places[id], do: %{"at" => places[id]}, else: %{}
          n |> Map.merge(kept) |> Map.merge(at)
        end

      # an arrow's look goes to the two arcs by its node; what leaves a merge is
      # shared, so it takes the defaults
      look = Map.new(arcs, &{&1["id"], looks(&1)})
      arcs = for a <- made["arcs"], do: Map.merge(look[a["to"]] || look[a["from"]] || %{}, a)
      {:ok, %{view: "direct", nodes: nodes, arcs: arcs}}
    end
  end

  defp looks(arc), do: Map.drop(arc, ["id", "from", "to", "label", "color"])

  # run `flag-direct VERB` over nodes and arcs
  defp engine(verb, nodes, arcs) do
    ids = MapSet.new(nodes, & &1["id"])

    nodes =
      for n <- nodes do
        n = Map.take(n, ["id", "label", "color", "within", "derived"])
        if n["within"] in ids, do: n, else: Map.delete(n, "within")
      end

    l0 = %{"map" => "map", "nodes" => nodes, "arcs" => Enum.map(arcs, &Map.take(&1, ["id", "from", "to"]))}
    tmp = Path.join(System.tmp_dir!(), "flagman-l0-#{:erlang.unique_integer([:positive])}-#{System.pid()}.json")
    File.write!(tmp, JSON.encode!(l0))

    try do
      case System.cmd("flag-direct", [verb, tmp], stderr_to_stdout: true) do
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

  def read_nodes_raw do
    case File.read(nodes_path()) do
      {:ok, s} -> s
      _ -> ""
    end
  end

  def parse_nodes(raw) do
    raw
    |> String.split("\n", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "//")))
    |> Enum.map(&(&1 |> JSON.decode!() |> typed_place()))
  end

  # VisiData saves a retyped `at` cell as text ("[2, 3]"): read it as the place
  defp typed_place(%{"at" => text} = row) when is_binary(text) do
    with {:ok, at} <- JSON.decode(text), true <- place?(at) do
      %{row | "at" => at}
    else
      _ -> row
    end
  end

  defp typed_place(row), do: row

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
  @columns ["id", "from", "to", "label", "color", "at", "in", "derived"]
  defp row_to_raw(row) do
    rest = Enum.sort(Map.keys(row) -- @columns)
    keys = Enum.filter(@columns, &is_map_key(row, &1)) ++ rest
    "{" <> Enum.map_join(keys, ",", &(JSON.encode!(&1) <> ":" <> JSON.encode!(row[&1]))) <> "}"
  end

  def write_nodes(model) do
    raw = nodes_to_raw(rows(model))
    File.write!(nodes_path(), raw)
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

  @doc "Write the activity (`{\"moves\": [...]}`), beside the rows too."
  def write_activity(model),
    do: replace(activity_path(), JSON.encode!(%{"moves" => model.activity}) <> "\n")

  defp replace(path, text) do
    tmp = path <> ".tmp"
    File.write!(tmp, text)
    File.rename!(tmp, path)
  end

  # a log: a missing or unreadable one is an empty one
  defp read_activity do
    with {:ok, s} <- File.read(activity_path()),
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

  @doc "The movement log, beside the node rows (`orders.activity.json`)."
  def activity_path, do: beside(nodes_path(), "activity")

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
      File.rm(beside(store, "activity"))
      File.rm(Path.rootname(beside(store, "plain")) <> ".jsonl")
      File.write!(store, @example_nodes)
    end

    store
  end
end
