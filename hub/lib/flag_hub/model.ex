defmodule FlagHub.Model do
  @moduledoc """
  The map model and the operations on it. The hub holds one model and writes the
  node rows JSONL back — the file both the map and VisiData read (the hub is the
  writer for map-origin edits; a VisiData save is picked up by the server's file
  watch). The map config (name, lattice, arcs) is kept in a file beside the rows,
  so a `direct` or a guide change survives a restart. Pure functions over
  `%{cfg: map-config, nodes: [row, ...]}`.
  """

  @doc "Load the model from the canonical store."
  def load do
    # rows first: seeding them resets the config beside them
    nodes = parse_nodes(read_nodes_raw())
    %{cfg: map_config(), nodes: nodes}
  end

  @doc "The map pane message for a client (docs/ui.md pane contract)."
  def map_message(model, rev) do
    def_ = Map.put(model.cfg, "nodes", model.nodes)
    %{"pane" => "map", "rev" => rev, "def" => def_, "can" => ["node.move", "select"]}
  end

  @doc "Apply a pane event; `{model, changed?}` — only a node move changes it."
  def apply(model, %{"on" => "node.move", "id" => id, "at" => at}) when is_binary(id) do
    nodes = Enum.map(model.nodes, fn n -> if n["id"] == id, do: Map.put(n, "at", at), else: n end)
    {%{model | nodes: nodes}, true}
  end

  def apply(model, _event), do: {model, false}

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
    arcs = Enum.map(model.cfg["arcs"] || [], fn a -> [a["from"], a["to"]] end)
    %{"map" => model.cfg["name"] || "map", "nodes" => nodes, "arcs" => arcs}
  end

  defp apply_directed(model, directed) do
    row_by_id = Map.new(model.nodes, fn n -> {n["id"], n} end)

    nodes =
      Enum.map(directed["nodes"], fn n ->
        # `within` is the engine's to say; blanks do not hide its defaults
        kept =
          for {k, v} <- row_by_id[n["id"]] || %{}, k != "within", v != nil, into: %{}, do: {k, v}

        Map.merge(n, kept)
      end)

    arcs = carry_looks(directed, model.cfg["arcs"] || [])
    %{model | nodes: nodes, cfg: Map.put(model.cfg, "arcs", arcs)}
  end

  # The engine's arcs are bare pairs; give each its look (`dash`, `head`) back. An
  # arc that was there keeps its own. A relation node (one arc in, from A) passes
  # on the look of A's arc to it, or, when just reified, of the arc A -> B it
  # stands for. What leaves a merge is shared, so it takes the defaults.
  defp carry_looks(directed, old_arcs) do
    old = Map.new(old_arcs, fn a -> {{a["from"], a["to"]}, Map.drop(a, ["from", "to"])} end)
    derived = for n <- directed["nodes"], n["derived"], into: MapSet.new(), do: n["id"]
    ins = Enum.group_by(directed["arcs"], fn [_, t] -> t end, fn [f, _] -> f end)
    out = Map.new(directed["arcs"], fn [f, t] -> {f, t} end)

    relation_look = fn id ->
      with true <- id in derived, [a] <- ins[id] do
        old[{a, id}] || old[{a, target(id, out, derived)}]
      else
        _ -> nil
      end
    end

    Enum.map(directed["arcs"], fn [f, t] ->
      look = old[{f, t}] || relation_look.(t) || relation_look.(f) || %{}
      Map.merge(look, %{"from" => f, "to" => t})
    end)
  end

  # the source node a derived node leads to (each has one arc out)
  defp target(id, out, derived),
    do: if(id in derived, do: target(out[id], out, derived), else: id)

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
    |> Enum.map(&JSON.decode!/1)
  end

  @doc "Try to parse; `{:ok, nodes}` or `:error` (e.g. a half-written file)."
  def safe_parse(raw) do
    {:ok, parse_nodes(raw)}
  rescue
    _ -> :error
  end

  def nodes_to_raw(nodes) do
    (nodes |> Enum.map(&JSON.encode!/1) |> Enum.join("\n")) <> "\n"
  end

  def write_nodes(model) do
    raw = nodes_to_raw(model.nodes)
    File.write!(nodes_path(), raw)
    raw
  end

  @doc "Write the map config (all but the rows) beside them, replacing it whole."
  def write_map(model) do
    path = map_path()
    tmp = path <> ".tmp"
    File.write!(tmp, JSON.encode!(model.cfg) <> "\n")
    File.rename!(tmp, path)
  end

  # --- the store ------------------------------------------------------------

  # the working copy, else the committed example (read, never written)
  defp map_config do
    with {:error, _} <- File.read(map_path()),
         {:error, _} <- File.read("../window/examples/orders.map.json") do
      %{"name" => "map", "lattice" => "grid", "cell" => [64, 64], "arcs" => []}
    else
      {:ok, s} -> JSON.decode!(s)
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
  def map_path, do: System.get_env("FLAGMAN_MAP") || beside(nodes_path())

  defp beside(nodes),
    do: (nodes |> String.replace_suffix(".jsonl", "") |> String.replace_suffix(".nodes", "")) <> ".map.json"

  defp default_store do
    base = System.get_env("XDG_DATA_HOME") || Path.join(System.user_home!(), ".local/share")
    Path.join([base, "flagman", "orders.nodes.jsonl"])
  end

  defp ensure_store do
    store = default_store()

    unless File.exists?(store) do
      File.mkdir_p!(Path.dirname(store))

      seed =
        case File.read("../window/examples/orders.nodes.jsonl") do
          {:ok, s} -> s
          _ -> ""
        end

      # fresh rows start from the example's arcs, not a former map's
      File.rm(beside(store))
      File.write!(store, seed)
    end

    store
  end
end
