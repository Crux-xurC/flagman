defmodule FlagHub.Server do
  @moduledoc """
  The hub: a Unix-socket server (newline-delimited JSON, docs/ui.md pane
  contract) that owns the one map model and keeps the connected panes in step.

  - on a pane's connect it sends the current map `def`;
  - on a `node.move` it updates the model, writes the rows, and broadcasts a
    fresh `def` to every pane (the map's own echo is harmless);
  - it watches the plain map's file too: rows edited there are edited in `map`;
  - it watches the file of each view, of which the table has the one shown; an external
    change (a VisiData save) is reloaded and broadcast too. The hub tells its own writes from outside ones by the raw
    text it last knows, so there is no loop;
  - it runs the dictionary's round: the table opens a cell (`cell.open`), the
    dictionary pane gets its candidates, and a `pick` is written to that cell.
    The hub says which pane has the focus, as it knows the layout;
  - a node selected on the map is passed on to the table (`select`), and one made
    there (`node.add`) is selected in both;
  - each change is said to `FlagHub.Tree`, and its tree is shown in the map's place when
    it is asked for (`tree`). A point selected there is on the **clip**: the text that Tab
    types in the command line, the hub's own and not the desktop's clipboard.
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
        raws = Map.new(FlagHub.Model.views(model), &{&1, FlagHub.Model.read_view(&1)})
        :timer.send_interval(@poll_ms, :poll)
        FlagHub.Tree.found(FlagHub.Model.state(model), FlagHub.Model.view(model))
        {:ok, %{lsock: lsock, path: path, model: model, raws: raws, plain: FlagHub.Model.read_plain_raw(), panes: [], rev: 1, cell: nil, deleted: [], tree: false, clip: nil}}

      {:error, reason} ->
        {:stop, {:listen_failed, path, reason}}
    end
  end

  @impl true
  def terminate(_reason, %{path: path}), do: File.rm(path)

  # --- panes & the model ----------------------------------------------------

  @impl true
  def handle_cast({:connect, sock}, st) do
    :gen_tcp.send(sock, line(st))
    :gen_tcp.send(sock, JSON.encode!(clip_message(st.clip, false)) <> "\n")
    {:noreply, %{st | panes: [sock | st.panes]}}
  end

  @impl true
  def handle_cast({:disconnect, sock}, st) do
    {:noreply, %{st | panes: List.delete(st.panes, sock)}}
  end

  # the tree has another point, or another name for one
  @impl true
  def handle_cast(:tree, st) do
    if st.tree, do: broadcast(st)
    {:noreply, st}
  end

  # the tree shown in the map's place, or the map again
  @impl true
  def handle_cast({:event, %{"on" => "run", "verb" => "tree"}}, st) do
    st = poll(st)

    case {st.tree, FlagHub.Tree.rows()} do
      {false, {:error, why}} -> say(st, why, [])
      _ -> :ok
    end

    {:noreply, show_tree(st, not st.tree and match?({:ok, _}, FlagHub.Tree.rows()))}
  end

  # to a point of the tree: the map as it was there, in the view it was in, at what was
  # edited. What the map is now has a point of its own, so nothing is lost by going.
  @impl true
  def handle_cast({:event, %{"on" => "run", "verb" => "go", "args" => %{"text" => id}}}, st) do
    # (what the table saved a moment ago is a step too)
    st = poll(st)

    case FlagHub.Tree.go(String.trim(id)) do
      {:ok, point, state} ->
        model = st.model |> FlagHub.Model.back_to(state) |> FlagHub.Model.set_view(point["view"])
        st = commit(%{st | deleted: [], tree: false, cell: nil}, model, :known)
        there = for r <- FlagHub.Model.rows(model), do: r["id"]
        ids = Enum.filter(point["ids"] || [], &(&1 in there))
        say(st, "at #{point["id"]}: #{point["what_"]}", ids)
        for id <- Enum.take(ids, 1), pane <- ["map", "table"], do: tell(st, %{"pane" => pane, "on" => "select", "id" => id})
        {:noreply, st}

      {:error, why} ->
        say(st, why, [])
        {:noreply, st}
    end
  end

  @impl true
  def handle_cast({:event, %{"on" => "run", "verb" => "point", "args" => %{"text" => name}}}, st) do
    st = poll(st)

    case FlagHub.Tree.name(name) do
      {:ok, id} ->
        say(st, "#{id} is called #{String.trim(name)}", [])
        if st.tree, do: broadcast(st)

      {:error, why} ->
        say(st, why, [])
    end

    {:noreply, st}
  end

  # The tree is only looked at: a point selected, or its row in the table (Shift+Right),
  # is put on the clip; the second goes to the command line, too.
  @impl true
  def handle_cast({:event, %{"pane" => "map", "on" => "select", "id" => id}}, %{tree: true} = st) do
    tell(st, %{"pane" => "table", "on" => "select", "id" => id})
    {:noreply, clip(st, id, false)}
  end

  @impl true
  def handle_cast({:event, %{"on" => "cell.open", "id" => id}}, %{tree: true} = st), do: {:noreply, clip(st, id, true)}

  @impl true
  def handle_cast({:event, %{"on" => "shown"}}, %{tree: true} = st), do: {:noreply, st}

  @impl true
  def handle_cast({:event, %{"on" => on} = event}, %{tree: true} = st) when on != "run" or :erlang.map_get("verb", event) != "view" do
    say(st, "this is the tree, only looked at: `tree` shows the map again", [])
    {:noreply, st}
  end

  @impl true
  def handle_cast({:event, %{"on" => "run", "verb" => "view", "args" => %{"view" => asked}}}, st) do
    case FlagHub.Uses.view(asked) do
      nil ->
        Logger.info("flag-hub: no view #{inspect(asked)}")
        {:noreply, st}

      view ->
        # what the table saved a moment ago is read first; then its next file is made
        st = %{poll(st) | tree: false}
        {:noreply, configure(write_views(st, FlagHub.Model.set_view(st.model, view)), "view", view)}
    end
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
        st = if same, do: st, else: commit(%{st | deleted: []}, model, "sort")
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
    case {FlagHub.Uses.rows?(FlagHub.Model.view(st.model)), st.deleted} do
      {true, [{former, gone} | before]} ->
        st = commit(%{st | deleted: before}, FlagHub.Model.restore(st.model, former, gone))
        say(st, "back: #{few(gone)}", Enum.filter(gone, fn id -> Enum.any?(st.model.nodes, &(&1["id"] == id)) end))
        {:noreply, st}

      {true, []} ->
        say(st, "nothing deleted to bring back", [])
        {:noreply, st}

      _ ->
        say(st, "rows are not brought back in `direct`: view `map` or `color` first", [])
        {:noreply, st}
    end
  end

  # what the window computed of the map it was sent: it goes to the table's files. One
  # that was saved since, and not yet read, is left: another word follows it.
  @impl true
  def handle_cast({:event, %{"on" => "shown", "view" => view, "rows" => rows}}, st) when is_map(rows) do
    if view == FlagHub.Model.view(st.model) do
      model = FlagHub.Model.draw(st.model, rows)

      raws =
        Map.new(st.raws, fn {v, raw} ->
          if FlagHub.Model.read_view(v) != raw or FlagHub.Model.says?(raw, FlagHub.Model.table_rows(model, v)),
            do: {v, raw},
            else: {v, FlagHub.Model.write_view(model, v)}
        end)

      {:noreply, %{st | model: model, raws: raws}}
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
        FlagHub.Dictionary.picked(column, value)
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

  # watch the files: react to outside writes (a VisiData save), not our own
  @impl true
  def handle_info(:poll, st), do: {:noreply, poll(st)}

  defp poll(st) do
    saved =
      Enum.find_value(st.raws, fn {view, raw} ->
        with current when current not in ["", raw] <- FlagHub.Model.read_view(view),
             {:ok, rows} <- FlagHub.Model.safe_parse(current),
             do: {view, current, rows},
             else: (_ -> nil)
      end)

    case saved do
      nil -> poll_plain(st)
      {view, current, rows} -> take(st, view, current, rows)
    end
  end

  # the table saved: every column of the view is there, each goes to its own
  defp take(st, view, current, rows) do
    model = FlagHub.Model.put_rows(st.model, rows, view)
    save_beside(st.model, model)
    record(st, model, nil)
    # what the hub completed (a name, an end, a renamed node) goes to the table
    same = not completed?(rows, model) and FlagHub.Model.same_columns?(model, rows, view)
    st = %{st | plain: keep_plain(st, model), rev: st.rev + 1} |> write_views(model, if(same, do: %{view => current}, else: %{}))
    broadcast(st)
    Logger.info("flag-hub: the file of #{view} changed outside -> broadcast (rev #{st.rev})")
    st
  end

  # the model taken, and the file of each view written, but for those that say it already
  defp write_views(st, model, said \\ %{}) do
    raws = Map.new(FlagHub.Model.views(model), &{&1, said[&1] || FlagHub.Model.write_view(model, &1)})
    %{st | model: model, raws: raws}
  end

  # the plain map edited: `map` follows it, row by row
  defp poll_plain(st) do
    current = FlagHub.Model.read_plain_raw()

    with true <- current != "" and current != st.plain,
         {:ok, base} <- FlagHub.Model.safe_parse(current) do
      Logger.info("flag-hub: the plain map changed outside")
      rows = FlagHub.Model.follow(FlagHub.Model.rows(st.model), base)
      commit(st, FlagHub.Model.put_rows(st.model, rows))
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
    st = %{st | model: model, rev: rev}
    broadcast(st)
    Logger.info("flag-hub: #{key} -> #{inspect(value)} (rev #{rev})")
    st
  end

  # take an edited model: write what changed, and show it to every pane
  # and tell the tree what was done (`verb`: its name, if the rows do not say it; `:known`:
  # the tree has it)
  defp commit(st, model, verb \\ nil) do
    save_beside(st.model, model)
    record(st, model, verb)
    st = %{st | plain: keep_plain(st, model), rev: st.rev + 1} |> write_views(model)
    broadcast(st)
    Logger.info("flag-hub: wrote rows, broadcast (rev #{st.rev})")
    st
  end

  defp record(_st, _model, :known), do: :ok

  defp record(st, model, verb) do
    state = FlagHub.Model.state(model)

    if change = FlagHub.Tree.change(FlagHub.Model.state(st.model), state) do
      change = if verb, do: %{"verb" => verb, "ids" => []}, else: change
      FlagHub.Tree.record(Map.put(change, "view", FlagHub.Model.view(st.model)), state)
    end
  end

  defp show_tree(st, shown) do
    st = %{st | tree: shown, cell: nil, rev: st.rev + 1}
    broadcast(st)
    st
  end

  # what a row of the tree says to do: a person's `go`, else `go_`. An arrow's is that of
  # the point it leads to.
  defp clip(st, id, focus) do
    with {:ok, rows} <- FlagHub.Tree.rows(), %{"to" => to} <- Enum.find(rows, &(&1["id"] == id)), %{} = point <- Enum.find(rows, &(&1["id"] == to)) do
      text = point["go"] || point["go_"]
      tell(st, clip_message(text, focus))
      %{st | clip: text}
    else
      _ -> st
    end
  end

  defp clip_message(text, focus), do: %{"pane" => "palette", "clip" => text, "focus" => focus}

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

  defp broadcast(st) do
    msg = line(st)
    Enum.each(st.panes, fn sock -> :gen_tcp.send(sock, msg) end)
  end

  # what is shown: the map, or the tree
  defp line(st) do
    msg =
      with true <- st.tree, {:ok, rows} <- FlagHub.Tree.rows() do
        FlagHub.Model.tree_message(st.model, rows, st.rev)
      else
        _ -> FlagHub.Model.map_message(st.model, st.rev)
      end

    JSON.encode!(msg) <> "\n"
  end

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
