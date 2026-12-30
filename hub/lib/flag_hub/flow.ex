defmodule FlagHub.Flow do
  @moduledoc """
  The use `flow` (docs/ptopmap.md#d-back): where the arrows put each point, what is
  written when one is moved there, and the way back to the map. All of it is computed by
  `flow`, a program of haskell_svgs that runs beside the hub; here are the rows it is
  given, and what it says of them.
  """
  use GenServer
  alias FlagHub.{Model, Program}

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "What `flow` shows of each point, by id: `rank_`, `lane_` and `at_`. A container has none."
  def shown(model), do: ask("flow.show", model, %{}, %{})

  @doc "The columns to write for a point that was let go of at this place."
  def moved(model, id, at), do: ask("flow.move", model, %{}, %{"id" => id, "at" => at})

  @doc """
  The questions left on the way back: the pieces that `flow` has elsewhere than the map,
  with the points of each and the numbers to answer by. `answers` are those given, by
  a piece's first point.
  """
  def questions(model, answers), do: ask("flow.todo", model, answers, %{})

  @doc "What a number means for a piece: `{:ok, %{\"ok\" => true, \"value\" => %{\"back\" => answer}}}`, or not ok and what to `say`."
  def answer(model, answers, id, number), do: ask("flow.answer", model, answers, %{"id" => id, "answer" => number})

  @doc "The places to write in the map, by id: as one number has it for all, or by the `answers`."
  def back(model, answers, take) do
    with {:ok, places} <- ask("flow.back", model, answers, %{"take" => take}), do: {:ok, Map.new(places, fn {id, %{"at" => at}} -> {id, at} end)}
  end

  @doc "A person's own numbers, 1 to 9."
  def choices_path, do: Path.join(Model.data_dir(), "flow.choices.json")

  defp ask(verb, model, answers, params) do
    own = if File.exists?(choices_path()), do: %{"choices" => choices_path()}, else: %{}
    GenServer.call(__MODULE__, {verb, params |> Map.merge(own) |> Map.put("text", text(model, answers))}, 15_000)
  catch
    :exit, _ -> {:error, "`flow` does not answer"}
  end

  # The rows, with what `flow` reads of them. What contains is said as `contain` draws it: a
  # second container of a node is an arrow like the others. What is hidden counts as ever.
  defp text(model, answers) do
    {nodes, arrows} = Model.held(model)

    points =
      for %{"id" => id} = n <- nodes do
        lane = number(model.given[id]["lane"])
        own = %{"at" => n["at"], "lane" => lane, "back" => answers[id]}
        Map.merge(%{"id" => id, "from" => id, "to" => id}, Map.reject(own, fn {_, v} -> v in [nil, ""] end))
      end

    # (of no use but to say what holds what: a name that no row has)
    holds = for %{"id" => id, "within" => p} <- nodes, do: %{"id" => " in " <> id, "from" => p, "to" => id, "kind" => "contain"}
    said = for a <- arrows, do: if(Model.kind(model, a["id"]) == "iso", do: Map.put(a, "kind", "iso"), else: a)
    Enum.map_join(points ++ for(a <- said, do: Map.take(a, ["id", "from", "to", "kind"])) ++ holds, &(JSON.encode!(&1) <> "\n"))
  end

  # the table saves what is typed as text
  defp number(v) when is_binary(v) do
    case Float.parse(String.trim(v)) do
      {n, ""} -> n
      _ -> String.trim(v)
    end
  end

  defp number(v), do: v

  @impl true
  def init(_), do: {:ok, Program.new("flow")}

  @impl true
  def handle_info({port, {:exit_status, _}}, %{port: port} = p), do: {:noreply, %{p | port: nil}}
  def handle_info(_, p), do: {:noreply, p}

  @impl true
  def handle_call({verb, params}, _, p) do
    {said, value, p} = Program.run(p, verb, params)
    {:reply, {said, value}, p}
  end
end
