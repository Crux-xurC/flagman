defmodule FlagHub.Model do
  @moduledoc """
  The map model and the operations on it. The hub holds one model and writes the
  rows JSONL back — the file both the map and VisiData read (the hub is the
  writer for map-origin edits; a VisiData save is picked up by the server's file
  watch). Every row is an arrow, with `id`, `from` and `to`; one from itself to
  itself, all three the same, is a node (docs/ptopmap.md#d-identity). In the model
  the two are apart, as the panes take them: `nodes`, and the arcs in `cfg`.
  The map config (name, lattice, cell) is kept in a file beside the rows, so a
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
    rows = parse_nodes(read_nodes_raw())
    {former, cfg} = Map.pop(map_config(), "arcs", [])
    model = %{cfg: Map.put(cfg, "arcs", []), nodes: [], activity: read_activity()}

    # a store from before the arcs were rows has them in the config
    if former != [] and Enum.all?(rows, &(&1["to"] == nil)) do
      ids = for r <- rows, do: r["id"]
      keep_former()
      model = take_rows(model, rows ++ Enum.filter(former, &(&1["from"] in ids and &1["to"] in ids)))
      write_nodes(model)
      write_map(model)
      model
    else
      take_rows(model, rows)
    end
  end

  # the files as they were, once, beside the new ones
  defp keep_former do
    for path <- [nodes_path(), map_path()], File.exists?(path), do: File.cp(path, path <> ".old")
  end

  # --- the rows: arrows, the nodes among them ---------------------------------

  @doc """
  The model with these rows as its nodes and arcs. A row typed without its ends is
  a node; an arrow without an id gets one. A node whose id was changed in the table
  still has the former one for its ends: what names it follows.
  """
  def take_rows(model, rows) do
    rows = rename(rows)
    {nodes, arcs} = Enum.split_with(rows, &node?/1)
    # blanks: the table gives every row every column
    arcs = Enum.map(arcs, fn a -> Map.reject(a, fn {_, v} -> v == nil end) end)
    ids = for r <- rows, r["id"], into: MapSet.new(), do: r["id"]

    nodes = Enum.map(nodes, &Map.drop(&1, ["from", "to"]))
    %{model | nodes: nodes, cfg: Map.put(model.cfg, "arcs", named(arcs, ids))}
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

  # `f1`, `f2` ... past those there are
  defp named(arcs, ids) do
    last = for "f" <> n <- ids, {n, ""} <- [Integer.parse(n)], reduce: 0, do: (max -> max(max, n))

    {arcs, _} =
      Enum.map_reduce(arcs, last, fn a, n ->
        if blank?(a["id"]), do: {Map.put(a, "id", "f#{n + 1}"), n + 1}, else: {a, n}
      end)

    arcs
  end

  @doc "Every row, as the file has them: the nodes, then the arcs."
  def rows(model) do
    Enum.map(model.nodes, &Map.merge(&1, %{"from" => &1["id"], "to" => &1["id"]})) ++ model.cfg["arcs"]
  end

  @doc "The map pane message for a client (docs/ui.md pane contract)."
  def map_message(model, rev) do
    arcs = for a <- whole_arcs(model), do: Map.new(a, &look/1)
    def_ = Map.merge(model.cfg, %{"arcs" => arcs, "nodes" => model.nodes, "activity" => model.activity})
    %{"pane" => "map", "rev" => rev, "def" => def_, "can" => ["node.move", "select"]}
  end

  # an arc typed in the table may lack an end yet
  defp whole_arcs(model), do: Enum.filter(model.cfg["arcs"], &(is_binary(&1["from"]) and is_binary(&1["to"])))

  # and its yes or no may be text
  defp look({k, v}) when k in ["dash", "thick", "both", "head"],
    do: {k, v in [true, 1] or (is_binary(v) and String.downcase(v) in ["true", "yes", "1"])}

  defp look({"label", v}) when not is_binary(v), do: {"label", to_string(v)}
  defp look(pair), do: pair

  @doc "Apply a pane event; `{model, changed?}` — only a node move changes it."
  def apply(model, %{"on" => "node.move", "id" => id, "at" => at} = event) when is_binary(id) do
    nodes = Enum.map(model.nodes, fn n -> if n["id"] == id, do: Map.put(n, "at", at), else: n end)
    # a node the window placed has no `at` here: the window says where it was
    {put_nodes(model, nodes, %{id => event["from"]}), true}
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
    moved = put_nodes(model, new.nodes)
    # an arc changed by hand is as it was typed; else it follows its container
    arcs = if new.cfg["arcs"] == model.cfg["arcs"], do: moved.cfg["arcs"], else: new.cfg["arcs"]
    put_in(moved.cfg["arcs"], arcs)
  end

  @doc """
  Take new nodes, logging each node whose place changed as a move
  (`id`, `from`, `to`, `time` in ms). `origins` gives a former place for nodes
  whose row had none; without one there is nothing to draw from, so no move.
  """
  def put_nodes(model, nodes, origins \\ %{}) do
    old = Map.new(model.nodes, fn n -> {n["id"], n["at"]} end)
    now = System.os_time(:millisecond)

    moves =
      for %{"id" => id, "at" => to} <- nodes,
          Map.has_key?(old, id),
          from = old[id] || origins[id],
          place?(from) and place?(to) and from != to,
          do: %{"id" => id, "from" => from, "to" => to, "time" => now}

    activity = Enum.take(model.activity ++ moves, -@keep_moves)
    %{recontain(model, nodes) | nodes: nodes, activity: activity}
  end

  # In a directed map containment is also an arc P -> child. When a row's `within`
  # changes the arc must follow, or the next `direct` takes the old one for a
  # relation.
  defp recontain(model, nodes) do
    old = Map.new(model.nodes, fn n -> {n["id"], n} end)

    changed =
      for n <- nodes, o = old[n["id"]], !n["derived"], o["within"] != n["within"], do: {n["id"], o["within"], n["within"]}

    if changed != [] and Enum.any?(model.nodes, & &1["derived"]) do
      gone = for {id, p, _} <- changed, do: {p, id}
      new = for {id, _, p} <- changed, is_binary(p), do: %{"id" => "#{p}_#{id}", "from" => p, "to" => id}
      kept = Enum.reject(model.cfg["arcs"], &({&1["from"], &1["to"]} in gone))
      put_in(model.cfg["arcs"], kept ++ new)
    else
      model
    end
  end

  @doc "Give each node named in `at` its new place (nil: none of its own)."
  def place(model, at, origins) do
    put = fn n -> if Map.has_key?(at, n["id"]), do: Map.put(n, "at", at[n["id"]]), else: n end
    put_nodes(model, Enum.map(model.nodes, put), origins)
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

  # --- the pipeline, run through the hub (verbs from the button / palette) --

  @doc """
  Run `direct` over the whole map: assemble L0 from the model, pass it to the
  `flag-direct` binary, and take the directed graph back (reified relation /
  merge nodes, containment arcs). `{:ok, model}` with the new nodes and arcs, or
  `{:error, output}`. A node that was already there keeps its row (`at`, colour,
  any extra column); the new nodes have no `at`, so the window's `place`
  positions them. Running it again changes nothing.
  """
  def run_direct(model) do
    l0 = to_l0(model)
    tmp = Path.join(System.tmp_dir!(), "flagman-l0-#{:erlang.unique_integer([:positive])}.json")
    File.write!(tmp, JSON.encode!(l0))

    try do
      case System.cmd("flag-direct", ["direct", tmp], stderr_to_stdout: true) do
        {out, 0} -> {:ok, apply_directed(model, JSON.decode!(out))}
        {out, _} -> {:error, out}
      end
    rescue
      e -> {:error, Exception.message(e)}
    after
      File.rm(tmp)
    end
  end

  defp to_l0(model) do
    nodes = Enum.map(model.nodes, &Map.take(&1, ["id", "label", "color", "within", "derived"]))
    arcs = Enum.map(whole_arcs(model), &Map.take(&1, ["id", "from", "to"]))
    %{"map" => model.cfg["name"] || "map", "nodes" => nodes, "arcs" => arcs}
  end

  defp apply_directed(model, directed) do
    row_by_id = Map.new(model.nodes, fn n -> {n["id"], n} end)
    # an arrow that is now a node says there what it said
    said = for %{"label" => l} = a <- model.cfg["arcs"], into: %{}, do: {a["id"], %{"label" => l}}

    nodes =
      Enum.map(directed["nodes"], fn n ->
        # `within` is the engine's to say; blanks do not hide its defaults
        kept =
          for {k, v} <- row_by_id[n["id"]] || said[n["id"]] || %{}, k != "within", v != nil, into: %{}, do: {k, v}

        Map.merge(n, kept)
      end)

    arcs = carry_looks(directed, model.cfg["arcs"])
    %{model | nodes: nodes, cfg: Map.put(model.cfg, "arcs", arcs)}
  end

  # The engine's arcs are bare; give each its look (`dash`, `head`) back. An arc
  # that was there keeps its own. A relation node (one arc in, from A) passes on
  # the look of A's arc to it, or, when just reified, of the arrow it was. What
  # leaves a merge is shared, so it takes the defaults.
  defp carry_looks(directed, old_arcs) do
    look = &Map.drop(&1, ["id", "from", "to", "label"])
    old = Map.new(old_arcs, fn a -> {{a["from"], a["to"]}, look.(a)} end)
    was = Map.new(old_arcs, fn a -> {a["id"], look.(a)} end)
    derived = for n <- directed["nodes"], n["derived"], into: MapSet.new(), do: n["id"]
    ins = Enum.group_by(directed["arcs"], & &1["to"], & &1["from"])

    relation_look = fn id ->
      with true <- id in derived, [a] <- ins[id] do
        was[id] || old[{a, id}]
      else
        _ -> nil
      end
    end

    Enum.map(directed["arcs"], fn %{"from" => f, "to" => t} = arc ->
      Map.merge(old[{f, t}] || relation_look.(t) || relation_look.(f) || %{}, arc)
    end)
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
  @columns ["id", "from", "to", "label", "color", "at", "within", "derived"]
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
      File.write!(store, @example_nodes)
    end

    store
  end
end
