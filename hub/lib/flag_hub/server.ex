defmodule FlagHub.Server do
  @moduledoc """
  The hub: a Unix-socket server (newline-delimited JSON, docs/ui.md pane
  contract) that owns the one map model and keeps the connected panes in step.

  - on a pane's connect it sends the current map `def`;
  - on a `node.move` it updates the model, writes the rows, and broadcasts a
    fresh `def` to every pane (the map's own echo is harmless);
  - it watches the plain map's file too: rows edited there are edited in `map`;
  - and `direct`'s, which the table has while that is shown;
  - it watches the node file; an external change (a VisiData save) is reloaded
    and broadcast too. The hub tells its own writes from outside ones by the raw
    text it last knows, so there is no loop;
  - it runs the dictionary's round: the table opens a cell (`cell.open`), the
    dictionary pane gets its candidates, and a `pick` is written to that cell.
    The hub says which pane has the focus, as it knows the layout;
  - a node selected on the map is passed on to the table (`select`), and one made
    there (`node.add`) is selected in both.
  """
  use GenServer
  require Logger

  @poll_ms 400
  # how many deletions can be taken back, while the hub runs
  @keep_deleted 50

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(_) do
    path = socket_path()

    # a socket that answers is another hub's: two would both write the store. One
    # that does not is left from a hub that was killed.
    case :gen_tcp.connect({:local, path}, 0, [:binary, active: false], 1000) do
      {:ok, sock} ->
        :gen_tcp.close(sock)
        {:stop, {:already_running, path}}

      _ ->
        File.rm(path)
        listen(path)
    end
  end

  defp listen(path) do
    case :gen_tcp.listen(0,
           mode: :binary,
           ifaddr: {:local, path},
           packet: :line,
           active: false,
           reuseaddr: true,
           backlog: 4
         ) do
      {:ok, lsock} ->
        Logger.info("flag-hub listening on #{path}")
        spawn_link(fn -> accept_loop(lsock) end)
        model = FlagHub.Model.load()
        raw = FlagHub.Model.read_nodes_raw()
        :timer.send_interval(@poll_ms, :poll)
        {:ok, %{lsock: lsock, path: path, model: model, raw: raw, plain: FlagHub.Model.read_plain_raw(), direct: FlagHub.Model.read_direct_raw(), panes: [], rev: 1, cell: nil, deleted: []}}

      {:error, reason} ->
        {:stop, {:listen_failed, path, reason}}
    end
  end

  @impl true
  def terminate(_reason, %{path: path}), do: File.rm(path)

  # --- panes & the model ----------------------------------------------------

  @impl true
  def handle_cast({:connect, sock}, st) do
    :gen_tcp.send(sock, line(st.model, st.rev))
    {:noreply, %{st | panes: [sock | st.panes]}}
  end

  @impl true
  def handle_cast({:disconnect, sock}, st) do
    {:noreply, %{st | panes: List.delete(st.panes, sock)}}
  end

  @impl true
  def handle_cast({:event, %{"on" => "run", "verb" => "view", "args" => %{"view" => view}}}, st)
      when view in ["map", "direct"] do
    {:noreply, configure(st, "view", view)}
  end

  @impl true
  def handle_cast({:event, %{"on" => "run", "verb" => "guide", "args" => %{"lattice" => l}}}, st)
      when is_binary(l) do
    {:noreply, configure(st, "lattice", l)}
  end

  # the cell size `fit` found, in the window where the labels are measured
  @impl true
  def handle_cast({:event, %{"on" => "run", "verb" => "cell", "args" => %{"cell" => [w, h]}}}, st)
      when is_number(w) and is_number(h) and w >= 8 and h >= 8 do
    {:noreply, configure(st, "cell", [w, h])}
  end

  # new places for many nodes at once, computed in the window
  @impl true
  def handle_cast({:event, %{"on" => "run", "verb" => "place", "args" => %{"at" => at} = args}}, st)
      when is_map(at) do
    Logger.info("flag-hub: place #{map_size(at)} nodes")
    from = args["from"] || %{}
    model = st.model |> FlagHub.Model.place(at, from) |> FlagHub.Model.shift(args["by"] || %{}, from)
    {:noreply, commit(st, model)}
  end

  # done, or refused with the rows to look at: either way the map says so
  @impl true
  def handle_cast({:event, %{"on" => "run", "verb" => "sort"}}, st) do
    case FlagHub.Model.sort(st.model) do
      {:ok, model, names} ->
        same = model == st.model
        # (what was deleted before has the former names)
        st = if same, do: st, else: commit(%{st | deleted: []}, model)
        say(st, if(same, do: "sorted already", else: "sorted, #{map_size(names)} renamed"), [])
        {:noreply, st}

      {:error, alone, open} ->
        why = for {text, [_ | _] = ids} <- [{"joined to nothing", alone}, {"arrows that lack an end", open}], do: "#{text}: #{few(ids)}"
        say(st, "not sorted, #{Enum.join(why, "; ")}", alone)
        tell(st, %{"pane" => "table", "on" => "select", "id" => hd(alone ++ open)})
        {:noreply, st}
    end
  end

  # a new node: the hub names it, and tells both panes which it is
  @impl true
  def handle_cast({:event, %{"on" => "node.add", "at" => at}}, st) do
    case FlagHub.Model.add_node(st.model, at) do
      nil ->
        Logger.info("flag-hub: no node added")
        {:noreply, st}

      {model, id} ->
        st = commit(st, model)
        for pane <- ["map", "table"], do: tell(st, %{"pane" => pane, "on" => "select", "id" => id})
        {:noreply, st}
    end
  end

  # a new arrow: the table goes to its row; the map stays with its node
  @impl true
  def handle_cast({:event, %{"on" => "arc.add", "from" => from, "to" => to}}, st) do
    case FlagHub.Model.add_arc(st.model, from, to) do
      nil ->
        Logger.info("flag-hub: no arrow added")
        {:noreply, st}

      {model, id} ->
        st = commit(st, model)
        tell(st, %{"pane" => "table", "on" => "select", "id" => id})
        {:noreply, st}
    end
  end

  # rows deleted, on the map or in the table: arrows, and nodes with their arrows
  @impl true
  def handle_cast({:event, %{"on" => "row.delete", "ids" => ids}}, st) when is_list(ids) do
    case FlagHub.Model.delete(st.model, ids) do
      nil ->
        Logger.info("flag-hub: nothing deleted")
        {:noreply, st}

      {model, gone} ->
        deleted = Enum.take([{st.model, gone} | st.deleted], @keep_deleted)
        st = commit(%{st | deleted: deleted}, model)
        say(st, "deleted: #{few(gone)}   (command `delete: undo` brings it back)", [])
        {:noreply, st}
    end
  end

  # the last deletion taken back, and the one before it the next time
  @impl true
  def handle_cast({:event, %{"on" => "run", "verb" => "undelete"}}, st) do
    case {FlagHub.Model.view(st.model), st.deleted} do
      {"map", [{former, gone} | before]} ->
        st = commit(%{st | deleted: before}, FlagHub.Model.restore(st.model, former, gone))
        say(st, "back: #{few(gone)}", Enum.filter(gone, fn id -> Enum.any?(st.model.nodes, &(&1["id"] == id)) end))
        {:noreply, st}

      {"map", []} ->
        say(st, "nothing deleted to bring back", [])
        {:noreply, st}

      _ ->
        say(st, "rows are brought back in the view `map` only", [])
        {:noreply, st}
    end
  end

  # what the window computed of the map it was sent: it goes to the table's files. One
  # that was saved since, and not yet read, is left: another word follows it.
  @impl true
  def handle_cast({:event, %{"on" => "shown", "view" => view, "rows" => rows}}, st) when is_map(rows) do
    if view == FlagHub.Model.view(st.model) do
      model = FlagHub.Model.draw(st.model, rows)

      keep = fn raw, read, view, write ->
        if read.() != raw or FlagHub.Model.says?(raw, FlagHub.Model.table_rows(model, view)), do: raw, else: write.(model)
      end

      raw = keep.(st.raw, &FlagHub.Model.read_nodes_raw/0, "map", &FlagHub.Model.write_nodes/1)
      direct = keep.(st.direct, &FlagHub.Model.read_direct_raw/0, "direct", &FlagHub.Model.write_direct/1)
      {:noreply, %{st | model: model, raw: raw, direct: direct}}
    else
      {:noreply, st}
    end
  end

  # a node picked on the map: the table puts its cursor on the row
  @impl true
  def handle_cast({:event, %{"pane" => "map", "on" => "select", "id" => id}}, st) do
    tell(st, %{"pane" => "table", "on" => "select", "id" => id})
    {:noreply, st}
  end

  @impl true
  def handle_cast({:event, %{"on" => "cell.open", "id" => id, "column" => column}}, st) do
    case FlagHub.Dictionary.definition(st.model, id, column) do
      nil ->
        {:noreply, st}

      %{"candidates" => []} = def_ ->
        tell_dictionary(st, def_, "table")
        {:noreply, %{st | cell: nil}}

      def_ ->
        tell_dictionary(st, def_, "dictionary")
        {:noreply, %{st | cell: {id, column}}}
    end
  end

  @impl true
  def handle_cast({:event, %{"pane" => "dictionary", "on" => on} = event}, st) do
    tell_dictionary(st, nil, "table")

    case {on, event["value"], st.cell} do
      {"pick", value, {id, column}} when is_binary(value) ->
        model = FlagHub.Model.set_cell(st.model, id, column, value)
        Logger.info("flag-hub: dictionary -> #{id}.#{column}")
        {:noreply, commit(%{st | cell: nil}, model)}

      _ ->
        {:noreply, %{st | cell: nil}}
    end
  end

  @impl true
  def handle_cast({:event, event}, st) do
    case FlagHub.Model.apply(st.model, event) do
      {model, true} ->
        Logger.info("flag-hub: #{event["on"]} #{event["id"]}")
        {:noreply, commit(st, model)}

      {_model, false} ->
        Logger.info("flag-hub: event #{inspect(event)}")
        {:noreply, st}
    end
  end

  # watch the node file: react to outside writes (a VisiData save), not our own
  @impl true
  def handle_info(:poll, st) do
    current = FlagHub.Model.read_nodes_raw()

    with true <- current != "" and current != st.raw,
         {:ok, rows} <- FlagHub.Model.safe_parse(current) do
      model = FlagHub.Model.put_map_rows(st.model, rows)
      save_beside(st.model, model)
      # what the hub completed (a name, an end, a renamed node) goes to the table
      raw = if completed?(rows, model), do: FlagHub.Model.write_nodes(model), else: current
      direct = FlagHub.Model.write_direct(model)
      rev = st.rev + 1
      broadcast(st.panes, model, rev)
      Logger.info("flag-hub: node file changed outside -> broadcast (rev #{rev})")
      {:noreply, %{st | model: model, raw: raw, direct: direct, plain: keep_plain(st, model), rev: rev}}
    else
      _ -> {:noreply, st |> poll_direct() |> poll_plain()}
    end
  end

  # the table saved while it shows `direct`: every column is there, each goes to its own
  defp poll_direct(st) do
    current = FlagHub.Model.read_direct_raw()

    with true <- current != "" and current != st.direct,
         {:ok, rows} <- FlagHub.Model.safe_parse(current) do
      model = FlagHub.Model.put_rows(st.model, rows)
      save_beside(st.model, model)
      raw = FlagHub.Model.write_nodes(model)
      own = fn rows -> Enum.sort(for r <- rows, do: {r["id"], r["node"], r["merge"]}) end
      same = not completed?(rows, model) and own.(rows) == own.(FlagHub.Model.direct_rows(model))
      direct = if same, do: current, else: FlagHub.Model.write_direct(model)
      rev = st.rev + 1
      broadcast(st.panes, model, rev)
      Logger.info("flag-hub: the file of direct changed outside -> broadcast (rev #{rev})")
      %{st | model: model, raw: raw, direct: direct, plain: keep_plain(st, model), rev: rev}
    else
      _ -> st
    end
  end

  # the plain map edited: `map` follows it, row by row
  defp poll_plain(st) do
    current = FlagHub.Model.read_plain_raw()

    with true <- current != "" and current != st.plain,
         {:ok, base} <- FlagHub.Model.safe_parse(current) do
      Logger.info("flag-hub: the plain map changed outside")
      rows = FlagHub.Model.follow(FlagHub.Model.rows(st.model), base)
      commit(st, FlagHub.Model.put_map_rows(st.model, rows))
    else
      _ -> st
    end
  end

  defp completed?(rows, model),
    do: FlagHub.Model.ends(rows) != FlagHub.Model.ends(FlagHub.Model.rows(model))

  # the plain map's file, if its rows changed
  defp keep_plain(old, model) do
    ends = &FlagHub.Model.ends(FlagHub.Model.rows(&1))
    if ends.(old.model) != ends.(model) or FlagHub.Model.read_plain_raw() != old.plain,
      do: FlagHub.Model.write_plain(model),
      else: old.plain
  end

  # change one setting of the map: only the config is written
  defp configure(st, key, value) do
    model = %{st.model | cfg: Map.put(st.model.cfg, key, value)}
    FlagHub.Model.write_map(model)
    rev = st.rev + 1
    broadcast(st.panes, model, rev)
    Logger.info("flag-hub: #{key} -> #{inspect(value)} (rev #{rev})")
    %{st | model: model, rev: rev}
  end

  # take an edited model: write what changed, and show it to every pane
  defp commit(st, model) do
    save_beside(st.model, model)
    raw = FlagHub.Model.write_nodes(model)
    direct = FlagHub.Model.write_direct(model)
    rev = st.rev + 1
    broadcast(st.panes, model, rev)
    Logger.info("flag-hub: wrote rows, broadcast (rev #{rev})")
    %{st | model: model, raw: raw, direct: direct, plain: keep_plain(st, model), rev: rev}
  end

  defp save_beside(old, model) do
    if old.activity != model.activity, do: FlagHub.Model.write_activity(model)
    if old.cfg != model.cfg, do: FlagHub.Model.write_map(model)
  end

  # a word on what was asked, over the map, with the nodes it is about marked
  defp say(st, text, marked), do: tell(st, %{"pane" => "map", "on" => "said", "text" => text, "mark" => marked})

  defp few(ids) do
    {shown, rest} = Enum.split(ids, 6)
    Enum.join(shown, ", ") <> if(rest == [], do: "", else: " and #{length(rest)} more")
  end

  defp tell_dictionary(st, def_, focus) do
    tell(st, %{"pane" => "dictionary", "def" => def_, "can" => ["pick", "leave"], "focus" => focus})
  end

  # every pane hears it, and takes what is addressed to it
  defp tell(st, msg), do: Enum.each(st.panes, &:gen_tcp.send(&1, JSON.encode!(msg) <> "\n"))

  defp broadcast(panes, model, rev) do
    msg = line(model, rev)
    Enum.each(panes, fn sock -> :gen_tcp.send(sock, msg) end)
  end

  defp line(model, rev), do: JSON.encode!(FlagHub.Model.map_message(model, rev)) <> "\n"

  # --- the socket -----------------------------------------------------------

  defp accept_loop(lsock) do
    case :gen_tcp.accept(lsock) do
      {:ok, sock} ->
        Logger.info("flag-hub: a pane connected")
        GenServer.cast(__MODULE__, {:connect, sock})
        spawn(fn -> serve(sock) end)
        accept_loop(lsock)

      {:error, reason} ->
        Logger.warning("flag-hub: accept error #{inspect(reason)}")
    end
  end

  defp serve(sock) do
    case :gen_tcp.recv(sock, 0) do
      {:ok, line} ->
        line |> String.trim() |> handle_line()
        serve(sock)

      {:error, :closed} ->
        Logger.info("flag-hub: a pane disconnected")
        :gen_tcp.close(sock)
        GenServer.cast(__MODULE__, {:disconnect, sock})

      {:error, reason} ->
        Logger.warning("flag-hub: recv error #{inspect(reason)}")
        :gen_tcp.close(sock)
        GenServer.cast(__MODULE__, {:disconnect, sock})
    end
  end

  defp handle_line(""), do: :ok

  defp handle_line(line) do
    case JSON.decode(line) do
      {:ok, event} -> GenServer.cast(__MODULE__, {:event, event})
      _ -> Logger.warning("flag-hub: unreadable event: #{line}")
    end
  end

  defp socket_path,
    do:
      System.get_env("FLAGMAN_HUB") ||
        Path.join(System.get_env("XDG_RUNTIME_DIR") || System.tmp_dir!(), "flagman.sock")
end
