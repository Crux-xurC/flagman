defmodule FlagHub.Model do
  @moduledoc """
  The map model and the operations on it. The hub holds one model (the single
  writer, docs/structure.md D-pane-view) and writes the node rows JSONL back —
  the file both the map and VisiData read. Pure functions over a model map:
  `%{cfg: map-config, nodes: [row, ...]}`.
  """

  @doc "Load the model from the canonical store."
  def load, do: %{cfg: read_config(), nodes: read_nodes()}

  @doc "The map pane message for a client (docs/ui.md pane contract)."
  def map_message(model, rev) do
    def_ = Map.put(model.cfg, "nodes", model.nodes)
    %{"pane" => "map", "rev" => rev, "def" => def_, "can" => ["node.move", "select"]}
  end

  @doc """
  Apply a pane event. Returns `{model, changed?}`; only model-changing events
  (a node move) set `changed?`, so the hub writes just when it must.
  """
  def apply(model, %{"on" => "node.move", "id" => id, "at" => at}) when is_binary(id) do
    {%{model | nodes: put_at(model.nodes, id, at)}, true}
  end

  def apply(model, _event), do: {model, false}

  defp put_at(nodes, id, at) do
    Enum.map(nodes, fn n -> if n["id"] == id, do: Map.put(n, "at", at), else: n end)
  end

  @doc "Write the node rows back, one JSON object per line (the single writer)."
  def write_nodes(model) do
    body = model.nodes |> Enum.map(&JSON.encode!/1) |> Enum.join("\n")
    File.write!(nodes_path(), body <> "\n")
  end

  defp read_config do
    case File.read(map_path()) do
      {:ok, s} -> JSON.decode!(s)
      _ -> %{"name" => "map", "lattice" => "grid", "cell" => [64, 64], "arcs" => []}
    end
  end

  defp read_nodes do
    case File.read(nodes_path()) do
      {:ok, s} ->
        s
        |> String.split("\n", trim: true)
        |> Enum.map(&String.trim/1)
        |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "//")))
        |> Enum.map(&JSON.decode!/1)

      _ ->
        []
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
