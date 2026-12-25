defmodule FlagHub.Model do
  @moduledoc """
  The map model, read from the canonical store the window also uses
  (docs/structure.md): the node rows JSONL and the map config JSON. For now
  the hub reads the files on demand; it becomes their single writer in the
  next slice, so a VisiData edit and a map move reflect each way.
  """

  @doc "The map pane message the hub sends a client (docs/ui.md pane contract)."
  def map_message do
    def_ = Map.put(map_config(), "nodes", nodes())
    %{"pane" => "map", "rev" => 1, "def" => def_, "can" => ["node.move", "select"]}
  end

  @doc "The map-level config: name, lattice, cell, arcs."
  def map_config do
    case File.read(map_path()) do
      {:ok, s} -> JSON.decode!(s)
      _ -> %{"name" => "map", "lattice" => "grid", "cell" => [64, 64], "arcs" => []}
    end
  end

  @doc "The node rows, one per non-empty line of the JSONL."
  def nodes do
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

  def nodes_path,
    do: System.get_env("FLAGMAN_NODES") || "../window/examples/orders.nodes.jsonl"

  def map_path,
    do: System.get_env("FLAGMAN_MAP") || "../window/examples/orders.map.json"
end
