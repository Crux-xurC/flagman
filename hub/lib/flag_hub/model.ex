defmodule FlagHub.Model do
  @moduledoc """
  The map model and the operations on it. The hub holds one model and writes the
  node rows JSONL back — the file both the map and VisiData read (the hub is the
  writer for map-origin edits; a VisiData save is picked up by the server's file
  watch). Pure functions over `%{cfg: map-config, nodes: [row, ...]}`.
  """

  @doc "Load the model from the canonical store."
  def load, do: %{cfg: map_config(), nodes: parse_nodes(read_nodes_raw())}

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
  `{:error, output}`. Source nodes keep their `at`; the new nodes have none, so
  the window's `place` positions them.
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
    nodes = Enum.map(model.nodes, &Map.take(&1, ["id", "label", "color", "within"]))
    arcs = Enum.map(model.cfg["arcs"] || [], fn a -> [a["from"], a["to"]] end)
    %{"map" => model.cfg["name"] || "map", "nodes" => nodes, "arcs" => arcs}
  end

  defp apply_directed(model, directed) do
    at_by_id = Map.new(model.nodes, fn n -> {n["id"], n["at"]} end)

    nodes =
      Enum.map(directed["nodes"], fn n ->
        case at_by_id[n["id"]] do
          nil -> n
          at -> Map.put(n, "at", at)
        end
      end)

    arcs = Enum.map(directed["arcs"], fn [f, t] -> %{"from" => f, "to" => t} end)
    %{model | nodes: nodes, cfg: Map.put(model.cfg, "arcs", arcs)}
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

  # --- the store ------------------------------------------------------------

  defp map_config do
    case File.read(map_path()) do
      {:ok, s} -> JSON.decode!(s)
      _ -> %{"name" => "map", "lattice" => "grid", "cell" => [64, 64], "arcs" => []}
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

  def map_path,
    do: System.get_env("FLAGMAN_MAP") || "../window/examples/orders.map.json"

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

      File.write!(store, seed)
    end

    store
  end
end
