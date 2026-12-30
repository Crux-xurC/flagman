defmodule FlagHub.Activity do
  @moduledoc """
  The command `activity` (docs/bus.md#d-activity-draft): a draft to write tezcatl's
  `activity.json` from, `orders.effects.jsonl` beside the rows. A line for each node and
  each arrow of the map, which have these ids in a reflected SVG too, with room for what
  happens to it. It is a person's to write in; the lines are made by `activity`, a program
  of haskell_svgs, which keeps what was written. Nothing is drawn of it.
  """
  use GenServer
  alias FlagHub.{Model, Program}

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Make the draft, or bring it up to date: `{:ok, what to say}`."
  def draft(model), do: write(model, %{})

  @doc "The draft goes along when the map's rows are given other ids. Nothing if there is none."
  def renamed(model, names) do
    if names != %{} and File.exists?(Model.effects_path()), do: write(model, names), else: :ok
  end

  defp write(model, names) do
    path = Model.effects_path()

    with {:ok, had} <- had(path),
         params = Map.merge(%{"text" => text(model), "names" => names}, had),
         {:ok, %{"text" => text} = d} <- GenServer.call(__MODULE__, {"activity.draft", params}, 15_000) do
      if text != had["had"], do: Model.replace(path, text)
      {:ok, said(d, path)}
    end
  catch
    :exit, _ -> {:error, "`activity` does not answer"}
  end

  defp had(path) do
    case File.read(path) do
      {:ok, text} -> if String.valid?(text), do: {:ok, %{"had" => text}}, else: {:error, "#{path}: not UTF-8"}
      {:error, :enoent} -> {:ok, %{}}
      {:error, why} -> {:error, "#{path}: #{:file.format_error(why)}"}
    end
  end

  defp said(d, path) do
    gone = if d["gone"] == [], do: "", else: "; not in the picture now: #{Enum.join(d["gone"], " ")}"
    "activity: #{d["lines"]} lines, #{d["new"]} new, #{d["written"]} written in#{gone}: #{path}"
  end

  # what is drawn, for only that has its id in the SVG: nothing that is hidden, and no arrow
  # for what a region says
  defp text(model) do
    %{nodes: nodes, arcs: arrows} = Model.shown(model)
    [nodes, arrows] = for rows <- [nodes, arrows], do: Enum.reject(rows, & &1["hidden"])
    named = &Map.merge(&1, Map.take(model.given[&1["id"]] || %{}, ["name"]))
    points = for %{"id" => id} = n <- nodes, do: n |> named.() |> Map.take(["id", "name", "label"]) |> Map.merge(%{"from" => id, "to" => id})
    Enum.map_join(points ++ for(a <- arrows, do: a |> named.() |> Map.take(["id", "name", "label", "from", "to"])), &(JSON.encode!(&1) <> "\n"))
  end

  @impl true
  def init(_), do: {:ok, Program.new("activity")}

  @impl true
  def handle_info({port, {:exit_status, _}}, %{port: port} = p), do: {:noreply, %{p | port: nil}}
  def handle_info(_, p), do: {:noreply, p}

  @impl true
  def handle_call({verb, params}, _, p) do
    {said, value, p} = Program.run(p, verb, params)
    {:reply, {said, value}, p}
  end
end
