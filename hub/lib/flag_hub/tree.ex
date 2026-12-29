defmodule FlagHub.Tree do
  @moduledoc """
  What was done to the map, as a tree (docs/bus.md#d-tree). The server says each change
  (`record/2`); here it goes to `steps`, a program of haskell_svgs that runs beside the
  hub, computes the tree anew and keeps nothing. Its rows are in `orders.tree.jsonl`,
  which the table shows, and the map's rows at each point in `orders.tree/j3.json`.

  A process of its own: a change is said, not waited for, and if `steps` is not there or
  fails, the map is edited as before, without a tree.
  """
  use GenServer
  require Logger
  alias FlagHub.Model

  @poll_ms 400
  @wait_ms 5000
  # how many points are kept, but for the named ones
  @most 200
  # how many of the changed rows a point names
  @most_ids 50

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "A change done: `%{verb, ids, view}`, and what the map has now (`Model.state/1`)."
  def record(change, state), do: GenServer.cast(__MODULE__, {:record, Map.put(change, "time", now()), state})

  @doc "The map as the hub found it: the start, or what was changed while no hub ran."
  def found(state, view), do: GenServer.cast(__MODULE__, {:found, state, view, now()})

  @doc "The rows of the tree, `{:ok, rows}`, or why there are none."
  def rows, do: ask(:rows)

  @doc "To a point: `{:ok, its row, the map's rows there}`."
  def go(id), do: ask({:go, id})

  @doc "Give the point that is here a name."
  def name(name), do: ask({:name, name})

  defp ask(what) do
    GenServer.call(__MODULE__, what, 2 * @wait_ms)
  catch
    :exit, _ -> {:error, "the tree does not answer"}
  end

  defp now, do: System.os_time(:millisecond)

  # --- the difference that a change made ---------------------------------------

  @doc """
  What was done between two states: `%{"verb", "ids"}`, nil if nothing was. By the rows:
  `add`, `delete`, `move` (one) or `place` (many), the column where only one was
  written, else `edit`.
  """
  def change(old, new) do
    {was, is} = {by_id(old), by_id(new)}
    order = for(r <- new["rows"] ++ old["rows"], do: r["id"]) |> Enum.uniq()
    added = for id <- order, not is_map_key(was, id), do: id
    gone = for id <- order, not is_map_key(is, id), do: id

    columns =
      for id <- order, a = was[id], b = is[id], a != b, into: %{} do
        {id, for(c <- Enum.uniq(Map.keys(a) ++ Map.keys(b)), a[c] != b[c], do: c)}
      end

    changed = Enum.filter(order, &is_map_key(columns, &1))

    written = columns |> Map.values() |> List.flatten() |> Enum.uniq()

    cond do
      added == [] and gone == [] and written == [] -> nil
      gone == [] and added != [] -> said("add", added)
      # (what held something else may have changed with it)
      added == [] and gone != [] -> said("delete", gone)
      added != [] -> said("edit", Enum.uniq(added ++ changed))
      written -- ["at", "node", "merge"] == [] -> said(if(length(changed) == 1, do: "move", else: "place"), changed)
      length(written) == 1 -> said(hd(written), changed)
      true -> said("edit", changed)
    end
  end

  defp said(verb, ids), do: %{"verb" => verb, "ids" => Enum.take(ids, @most_ids)}

  # (an empty cell and one that is not there say the same)
  defp by_id(state), do: Map.new(state["rows"], fn r -> {r["id"], Map.reject(r, fn {_, v} -> v in [nil, ""] end)} end)

  # --- the process ---------------------------------------------------------------

  @impl true
  def init(_) do
    :timer.send_interval(@poll_ms, :poll)
    {:ok, %{rows: read(), raw: raw(), port: nil}}
  end

  @impl true
  def handle_cast({:found, state, view, time}, st) do
    case {here(st.rows), here(st.rows) && state_of(here(st.rows)["id"])} do
      {nil, _} -> {:noreply, add(st, %{"verb" => "start", "ids" => [], "view" => view, "time" => time}, state)}
      {_, nil} -> {:noreply, add(st, %{"verb" => "edit", "ids" => [], "view" => view, "time" => time}, state)}
      {_, was} -> {:noreply, if(c = change(was, state), do: add(st, Map.merge(c, %{"view" => view, "time" => time}), state), else: st)}
    end
  end

  def handle_cast({:record, step, state}, st), do: {:noreply, add(st, step, state)}

  @impl true
  def handle_call(:rows, _, st) do
    st = poll(st)
    {:reply, if(st.rows == [], do: {:error, "no tree: the program `steps` (haskell_svgs) is not there, or failed"}, else: {:ok, st.rows}), st}
  end

  def handle_call({:go, id}, _, st) do
    st = poll(st)

    with %{} = row <- Enum.find(st.rows, &(&1["id"] == id and &1["from"] == id)) || {:error, "no point #{id} in the tree"},
         %{} = state <- state_of(id) || {:error, "what the map was at #{id} is not there"},
         {:ok, %{"tree" => rows}, st} <- steps(st, "steps.go", %{"tree" => st.rows, "id" => id}) do
      {:reply, {:ok, row, state}, written(st, rows)}
    else
      {:error, why} -> {:reply, {:error, why}, st}
      {:error, why, st} -> {:reply, {:error, why}, st}
    end
  end

  def handle_call({:name, name}, _, st) do
    st = poll(st)

    case here(st.rows) do
      nil -> {:reply, {:error, "no tree"}, st}
      %{"id" => id} -> name(st, id, %{"name" => name})
    end
  end

  defp name(st, id, columns) do
    case steps(st, "steps.write", %{"tree" => st.rows, "id" => id, "columns" => columns}) do
      {:ok, %{"tree" => rows}, st} -> {:reply, {:ok, id}, written(st, rows)}
      {:error, why, st} -> {:reply, {:error, why}, st}
    end
  end

  @impl true
  def handle_info(:poll, st), do: {:noreply, poll(st)}
  # (asked again at the next change)
  def handle_info({port, {:exit_status, _}}, %{port: port} = st), do: {:noreply, %{st | port: nil}}
  def handle_info(_, st), do: {:noreply, st}

  # A change more: the state's file first, so that no row is without one.
  defp add(st, step, state) do
    case steps(st, "steps.add", %{"tree" => st.rows, "step" => step, "most" => @most}) do
      {:ok, %{"tree" => rows, "here" => id, "gone" => gone}, st} ->
        File.mkdir_p!(states())
        Model.replace(state_path(id), JSON.encode!(state) <> "\n")
        st = written(st, rows)
        for g <- gone, do: File.rm(state_path(g))
        GenServer.cast(FlagHub.Server, :tree)
        st

      {:error, why, st} ->
        Logger.warning("flag-hub: not in the tree: #{why}")
        st
    end
  end

  # The table saved the tree: only a point's `name` and `go` are taken; the rest is
  # written as it was.
  defp poll(st) do
    current = raw()

    with true <- current not in ["", st.raw], {:ok, rows} <- Model.safe_parse(current) do
      typed = Map.new(rows, &{&1["id"], &1})

      st =
        for r <- st.rows, r["from"] == r["to"], t = typed[r["id"]], reduce: st do
          st ->
            new = for c <- ["name", "go"], is_map_key(t, c), v = to_string(t[c] || ""), v != (r[c] || ""), into: %{}, do: {c, v}

            with true <- new != %{}, {:ok, %{"tree" => rows}, st} <- steps(st, "steps.write", %{"tree" => st.rows, "id" => r["id"], "columns" => new}) do
              %{st | rows: rows}
            else
              {:error, why, st} -> Logger.warning("flag-hub: #{why}") && st
              _ -> st
            end
        end

      GenServer.cast(FlagHub.Server, :tree)
      written(st, st.rows)
    else
      _ -> st
    end
  end

  defp written(st, rows) do
    raw = Model.nodes_to_raw(for r <- rows, do: if(r["from"] == r["to"], do: Map.merge(%{"name" => nil, "go" => nil}, r), else: r))
    Model.replace(Model.tree_path(), raw)
    %{st | rows: rows, raw: raw}
  end

  defp here(rows), do: Enum.find(rows, &(&1["here"] == true))

  defp raw do
    case File.read(Model.tree_path()) do
      {:ok, s} -> s
      _ -> ""
    end
  end

  # (blank cells are the table's)
  defp read do
    for r <- Model.read_rows(raw()), do: Map.reject(r, fn {_, v} -> v == nil end)
  rescue
    e ->
      Logger.warning("flag-hub: the tree is not readable, a new one begins (the former beside it, *.old): #{Exception.message(e)}")
      File.rename(Model.tree_path(), Model.tree_path() <> ".old")
      []
  end

  defp states, do: Path.rootname(Model.tree_path())
  defp state_path(id), do: Path.join(states(), "#{id}.json")

  defp state_of(id) do
    with {:ok, s} <- File.read(state_path(id)), {:ok, %{"rows" => _} = state} <- JSON.decode(s), do: state, else: (_ -> nil)
  end

  # --- the program ---------------------------------------------------------------

  # one request, one answer: a line each
  defp steps(%{port: nil} = st, verb, params) do
    case System.find_executable(System.get_env("FLAGMAN_STEPS") || "steps") do
      nil -> {:error, "no program `steps` (haskell_svgs)", st}
      path -> steps(%{st | port: Port.open({:spawn_executable, path}, [:binary, :exit_status, line: 65536])}, verb, params)
    end
  end

  defp steps(%{port: port} = st, verb, params) do
    Port.command(port, JSON.encode!(%{"id" => 1, "verb" => verb, "params" => params}) <> "\n")

    case answer(port, []) do
      {:ok, line} ->
        case JSON.decode(line) do
          {:ok, %{"ok" => true, "value" => value}} -> {:ok, value, st}
          {:ok, %{"error" => why}} -> {:error, why, st}
          _ -> {:error, "`steps` said something else", closed(st)}
        end

      :error ->
        {:error, "`steps` did not answer", closed(st)}
    end
  rescue
    _ in ArgumentError -> {:error, "`steps` ended", %{st | port: nil}}
  end

  defp answer(port, parts) do
    receive do
      {^port, {:data, {:noeol, part}}} -> answer(port, [parts, part])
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
