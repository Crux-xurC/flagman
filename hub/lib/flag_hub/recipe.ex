defmodule FlagHub.Recipe do
  @moduledoc """
  What was made of a map and saved, by the map's id (docs/bus.md#d-recipe): one file for
  every map, `recipes.jsonl` at the top of the data folder. What the map has now is
  provisional, in its own files; here is what `save` and `branch` put over it.

  What is laid over what, what differs, and the tree of it all with how far each use is
  come from `recipe`, a program of haskell_svgs that runs beside the hub and keeps
  nothing. If it is not there the map is edited as ever, without these. The tree is only
  looked at: it is made anew each time, and `orders.tree.jsonl` is its file for the table.
  """
  use GenServer
  require Logger
  alias FlagHub.{Model, Uses}

  @wait_ms 5000
  @look Path.expand("../../../window/tree.look.json", __DIR__)
  @external_resource @look
  @usual_look @look |> File.read!() |> JSON.decode!()

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "The tree's rows, and is there something not saved: `{:ok, rows, unsaved?}`."
  def tree(model), do: ask({:tree, model})

  @doc "Save the map over the trunk, or over the branch it is in."
  def save(model), do: ask({:keep, model, model.cfg["branch"], %{}})

  @doc "Save it as a new branch of where it is."
  def branch(model, name), do: ask({:keep, model, name, %{"of" => model.cfg["branch"], "use" => Model.view(model)}})

  @doc "The state as it was saved in a branch, or the trunk (`\"\"`)."
  def over(model, id), do: ask({:over, model, id})

  @doc "A picture of it was written: the state goes with it, and it is said in the recipe where it is."
  def reflected(model, path), do: ask({:reflected, model, path})

  @doc "The state that a reflected file has, by the name of its point in the tree."
  def file(model, id), do: ask({:file, model, id})

  @doc "The row of the recipe of that name."
  def row(model, id), do: ask({:row, model, id})

  defp ask(what) do
    GenServer.call(__MODULE__, what, 3 * @wait_ms)
  catch
    :exit, _ -> {:error, "the recipe does not answer"}
  end

  def path, do: Path.join(Model.data_dir(), "recipes.jsonl")

  # --- the process ---------------------------------------------------------------

  @impl true
  def init(_), do: {:ok, %{port: nil}}

  # (one that ends is started again when it is asked)
  @impl true
  def handle_info({port, {:exit_status, _}}, %{port: port} = st), do: {:noreply, %{st | port: nil}}
  def handle_info(_, st), do: {:noreply, st}

  @impl true
  def handle_call(what, _, st) do
    with {:ok, lines} <- lines() do
      map = model_of(what).cfg["map_id"]
      mine = for {%{"map" => ^map} = row, _} <- lines, do: Map.delete(row, "map")
      {said, st} = answer(what, mine, st)

      case said do
        {:write, rows, value} ->
          others = for {row, line} <- lines, row["map"] != map, do: line
          File.mkdir_p!(Model.data_dir())
          Model.replace(path(), Enum.map_join(others ++ for(r <- rows, do: JSON.encode!(Map.put(r, "map", map))), &(&1 <> "\n")))
          {:reply, value, st}

        value ->
          {:reply, value, st}
      end
    else
      {:error, why} -> {:reply, {:error, why}, st}
    end
  end

  defp model_of(what), do: elem(what, 1)

  # each with its text, so that another map's are written as they were
  defp lines do
    case File.read(path()) do
      {:ok, text} -> {:ok, for(l <- String.split(text, "\n", trim: true), String.trim(l) != "", do: {%{} = JSON.decode!(l), l})}
      {:error, :enoent} -> {:ok, []}
      {:error, why} -> {:error, "#{path()}: #{:file.format_error(why)}"}
    end
  rescue
    _ -> {:error, "#{path()} is not understood: nothing is saved over it"}
  end

  defp answer({:tree, model}, recipe, st) do
    asked = %{"state" => Model.state(model), "here" => model.cfg["branch"], "view" => Model.view(model), "lacks" => Uses.lacks(), "files" => files(recipe), "look" => look()}

    case run(st, "recipe.tree", Map.merge(asked, given(recipe))) do
      {:ok, %{"tree" => rows, "unsaved" => unsaved}, st} -> {{:ok, rows, unsaved}, st}
      {:error, why, st} -> {{:error, why}, st}
    end
  end

  defp answer({:over, _, id}, recipe, st) do
    case run(st, "recipe.over", Map.put(given(recipe), "id", id)) do
      {:ok, %{"state" => nil}, st} -> {{:error, "never saved: there is nothing to go back to"}, st}
      {:ok, %{"state" => state}, st} -> {{:ok, state}, st}
      {:error, why, st} -> {{:error, why}, st}
    end
  end

  defp answer({:keep, model, id, new}, recipe, st) do
    state = Model.state(model)
    # rows renamed since it was saved are renamed in what is made of it
    {names, st} =
      with true <- new == %{}, {{:ok, was}, st} <- answer({:over, model, id}, recipe, st) do
        {renamed(was["sorted"], state["sorted"]), st}
      else
        {_, st} -> {%{}, st}
        _ -> {%{}, st}
      end

    case run(st, "recipe.keep", recipe |> given() |> Map.merge(new) |> Map.merge(%{"id" => id, "state" => state, "names" => names})) do
      {:ok, %{"recipe" => rows}, st} -> {{:write, rows, :ok}, st}
      {:error, why, st} -> {{:error, why}, st}
    end
  end

  defp answer({:reflected, model, path}, recipe, st) do
    id = if model.cfg["branch"] == "", do: Model.view(model), else: model.cfg["branch"]

    with {:ok, text} <- File.read(path), {:ok, %{"map_id" => _} = doc} <- JSON.decode(text) do
      text = JSON.encode!(Map.put(doc, "state", Model.state(model)))
      Model.replace(path, text)
      said = %{"id" => id, "path" => Path.relative_to(path, Model.data_dir()), "open" => "take #{id}", "stamp" => stamp(text)}
      there = Enum.any?(recipe, &(&1["id"] == id))
      rows = if there, do: for(r <- recipe, do: if(r["id"] == id, do: Map.merge(r, said), else: r)), else: recipe ++ [said]
      {{:write, rows, :ok}, st}
    else
      _ -> {{:error, "#{path} is not one of this map's"}, st}
    end
  end

  defp answer({:file, model, id}, recipe, st) do
    map = model.cfg["map_id"]

    said =
      with %{"path" => path} <- Enum.find(recipe, &(&1["id"] == id)),
           {:ok, text} <- File.read(Path.expand(path, Model.data_dir())),
           {:ok, %{"map_id" => ^map, "state" => %{"rows" => [_ | _]} = state}} <- JSON.decode(text) do
        {:ok, state}
      else
        nil -> {:error, "no #{id} in the tree"}
        %{} -> {:error, "#{id} was never reflected"}
        {:error, :enoent} -> {:error, "the file of #{id} is gone: the last 8 are kept"}
        _ -> {:error, "the file of #{id} is not understood"}
      end

    {said, st}
  end

  defp answer({:row, _, id}, recipe, st), do: {{:ok, Enum.find(recipe, &(&1["id"] == id))}, st}

  defp given(recipe), do: %{"uses" => Uses.all(), "recipe" => recipe}

  # what became of the files that were reflected
  defp files(recipe) do
    for %{"path" => path, "stamp" => stamp} = r <- recipe, now = now(path), now != stamp, into: %{}, do: {r["id"], if(now == :gone, do: "gone", else: "changed")}
  end

  defp now(path) do
    case File.read(Path.expand(path, Model.data_dir())) do
      {:ok, text} -> stamp(text)
      _ -> :gone
    end
  end

  defp stamp(text), do: :crypto.hash(:sha256, text) |> Base.encode16(case: :lower) |> binary_part(0, 16)

  # the names given after the first of these, one after another
  defp renamed(was, is) do
    if List.starts_with?(is, was) do
      for %{"names" => names} <- Enum.drop(is, length(was)), reduce: %{} do
        all -> Map.merge(names, Map.new(all, fn {former, new} -> {former, names[new] || new} end))
      end
    else
      %{}
    end
  end

  # how the tree looks: a person's rules, before the usual ones
  defp look do
    file = Path.join(Model.data_dir(), "tree.look.json")

    with {:ok, text} <- File.read(file) do
      case JSON.decode(text) do
        {:ok, rules} when is_list(rules) ->
          if Enum.all?(rules, &match?(%{"set" => %{}}, &1)), do: rules ++ @usual_look, else: usual(file)

        _ ->
          usual(file)
      end
    else
      _ -> @usual_look
    end
  end

  defp usual(file) do
    Logger.warning("flag-hub: #{file} is no list of {match, set}: the usual look")
    @usual_look
  end

  # --- the program ---------------------------------------------------------------

  # one request, one answer: a line each
  defp run(%{port: nil} = st, verb, params) do
    case System.find_executable(System.get_env("FLAGMAN_RECIPE") || "recipe") do
      nil -> {:error, "no program `recipe` (haskell_svgs)", st}
      path -> run(%{st | port: Port.open({:spawn_executable, path}, [:binary, :exit_status, line: 65536])}, verb, params)
    end
  end

  defp run(%{port: port} = st, verb, params) do
    Port.command(port, JSON.encode!(%{"id" => 1, "verb" => verb, "params" => params}) <> "\n")

    case heard(port, []) do
      {:ok, line} ->
        case JSON.decode(line) do
          {:ok, %{"ok" => true, "value" => value}} -> {:ok, value, st}
          {:ok, %{"error" => why}} -> {:error, why, st}
          _ -> {:error, "`recipe` said something else", closed(st)}
        end

      :error ->
        {:error, "`recipe` did not answer", closed(st)}
    end
  rescue
    _ in ArgumentError -> {:error, "`recipe` ended", %{st | port: nil}}
  end

  defp heard(port, parts) do
    receive do
      {^port, {:data, {:noeol, part}}} -> heard(port, [parts, part])
      {^port, {:data, {:eol, part}}} -> {:ok, IO.iodata_to_binary([parts, part])}
      {^port, {:exit_status, _}} -> :error
    after
      @wait_ms -> :error
    end
  end

  # (a late answer would be taken for the next one's)
  defp closed(st) do
    if Port.info(st.port), do: Port.close(st.port)
    %{st | port: nil}
  end
end
