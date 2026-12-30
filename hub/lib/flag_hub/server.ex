defmodule FlagHub.Server do
  @moduledoc """
  The hub: a Unix-socket server (newline-delimited JSON, docs/ui.md pane
  contract) that owns the one map model and keeps the connected panes in step.

  - on a pane's connect it sends the current map `def`;
  - on a `node.move` it updates the model, writes the rows, and broadcasts a
    fresh `def` to every pane (the map's own echo is harmless);
  - the table saves its file itself (VisiData), so there are two writers, and the hub settles
    between them: each event is done to the map with what the table saved just before it;
  - it watches the plain map's file too: rows edited there are edited in `map`;
  - it watches the file of each view, of which the table has the one shown; an external
    change (a VisiData save) is reloaded and broadcast too. The hub tells its own writes from outside ones by the raw
    text it last knows, so there is no loop;
  - it runs the dictionary's round: the table opens a cell (`cell.open`), the
    dictionary pane gets its candidates, and a `pick` is written to that cell.
    The hub says which pane has the focus, as it knows the layout;
  - a node selected on the map is passed on to the table (`select`), and one made
    there (`node.add`) is selected in both;
  - what the map has is provisional until it is saved (`save`, `branch NAME`; `drop` takes
    back what was saved): `FlagHub.Recipe`. The tree of what was made of the map is shown in
    its place when it is asked for (`tree`). A point selected there is on the **clip**: the
    text that Tab types in the command line, the hub's own and not the desktop's clipboard.
  """
  use GenServer
  require Logger

  @poll_ms 400
  # how many deletions can be taken back, while the hub runs
  @keep_deleted 50
  @by_arrows "in `flow` the arrows give the places: move a point across them, or go `back`"
  # what may be done while a question of `back` is open
  @beside_question ["answer", "cell.open", "reflected"]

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
        model = FlagHub.Model.flowed(in_recipe(FlagHub.Model.load()))
        raws = Map.new(FlagHub.Model.views(model), &{&1, FlagHub.Model.read_view(&1)})
        :timer.send_interval(@poll_ms, :poll)
        {:ok, %{lsock: lsock, path: path, model: model, raws: raws, plain: FlagHub.Model.read_plain_raw(), panes: [], rev: 1, cell: nil, deleted: [], tree: nil, clip: nil, back: nil}}

      {:error, reason} ->
        {:stop, {:listen_failed, path, reason}}
    end
  end

  # (a branch whose recipe is not there is none)
  defp in_recipe(%{cfg: %{"branch" => ""}} = model), do: model

  defp in_recipe(model) do
    case FlagHub.Recipe.row(model, model.cfg["branch"]) do
      {:ok, nil} -> put_in(model.cfg["branch"], "")
      _ -> model
    end
  end

  @impl true
  def terminate(_reason, %{path: path}), do: File.rm(path)

  # --- panes & the model ----------------------------------------------------

  @impl true
  def handle_cast({:connect, sock}, st) do
    :gen_tcp.send(sock, line(st))
    :gen_tcp.send(sock, JSON.encode!(clip_message(st.clip, false)) <> "\n")
    not_placed(%{st | panes: [sock]})
    {:noreply, %{st | panes: [sock | st.panes]}}
  end

  @impl true
  def handle_cast({:disconnect, sock}, st) do
    {:noreply, %{st | panes: List.delete(st.panes, sock)}}
  end

  # What the table saved a moment ago is read before anything is done to the map: an event
  # writes every file anew, and would write over it. `shown` alone looks for that itself,
  # and a selection changes nothing.
  @impl true
  def handle_cast({:event, %{"on" => on} = event}, st) when on in ["shown", "select"], do: event(event, st)

  @impl true
  def handle_cast({:event, event}, st), do: event(event, asked_no_more(poll(st), event))

  # the tree shown in the map's place, or the map again
  defp event(%{"on" => "run", "verb" => "tree"}, st) do
    {:noreply, show(%{st | tree: if(st.tree, do: nil, else: []), cell: nil})}
  end

  # What the map has goes over what was saved, or is a branch from now on.
  defp event(%{"on" => "run", "verb" => "save"}, st) do
    {:noreply, told(st, FlagHub.Recipe.save(st.model), "saved: #{place(st.model)}")}
  end

  defp event(%{"on" => "run", "verb" => "branch", "args" => %{"text" => name}}, st) do
    name = String.trim(name)

    case FlagHub.Recipe.branch(st.model, name) do
      :ok -> {:noreply, st |> configure("branch", name) |> told(:ok, "a branch: #{name}")}
      no -> {:noreply, told(st, no, "")}
    end
  end

  # what is not saved is given up
  defp event(%{"on" => "run", "verb" => "drop"}, st) do
    {:noreply, taken(st, FlagHub.Recipe.over(st.model, st.model.cfg["branch"]), st.model.cfg["branch"], nil, "as it was saved: #{place(st.model)}")}
  end

  # every point is settled in what is shown: what is empty may stay so
  defp event(%{"on" => "run", "verb" => "done"}, st) do
    uses = String.split(FlagHub.Model.view(st.model), "+")
    model = Enum.reduce(uses, st.model, &FlagHub.Model.look_at(&2, &1, :all))
    {:noreply, st |> configure("seen", model.cfg["seen"]) |> told(:ok, "done: #{Enum.join(uses, ", ")}")}
  end

  # To a point of the tree: a branch, or a view of the trunk. From one to the other only
  # with nothing unsaved, for that would be gone.
  defp event(%{"on" => "run", "verb" => "go", "args" => %{"text" => asked}}, st) do
    asked = String.trim(asked)
    # (`plain` has no picture of its own: `map` draws it)
    view = FlagHub.Uses.view(if(asked == "plain", do: "map", else: asked))
    lack = FlagHub.Uses.lack_of(asked)

    case {lack || view, FlagHub.Recipe.row(st.model, asked)} do
      {nil, {:ok, %{"branch" => _, "use" => use}}} -> {:noreply, to(st, asked, use)}
      {nil, {:error, why}} -> {:noreply, told(st, {:error, why}, "")}
      {nil, _} -> {:noreply, told(st, {:error, "no #{asked} in the tree"}, "")}
      {^lack, _} when lack != nil -> {:noreply, told(st, {:error, "#{asked}: #{lack}"}, "")}
      {view, _} -> {:noreply, to(st, "", view)}
    end
  end

  # what a reflected file has, to go on from; it is over nothing until it is saved
  defp event(%{"on" => "run", "verb" => "take", "args" => %{"text" => id}}, st) do
    id = String.trim(id)

    with :ok <- all_saved(st), {:ok, state} <- FlagHub.Recipe.file(st.model, id) do
      {:noreply, taken(st, {:ok, state}, st.model.cfg["branch"], nil, "from the file of #{id}, not saved: `save`, `branch NAME` or `drop`")}
    else
      no -> {:noreply, told(st, no, "")}
    end
  end

  defp event(%{"on" => "reflected", "path" => path}, st) do
    with {:error, why} <- FlagHub.Recipe.reflected(st.model, path), do: Logger.warning("flag-hub: #{why}")
    {:noreply, st}
  end

  # The tree is only looked at: a point selected, or its row in the table (Shift+Right),
  # is put on the clip; the second goes to the command line, too.
  defp event(%{"pane" => "map", "on" => "select", "id" => id}, %{tree: [_ | _]} = st) do
    tell(st, %{"pane" => "table", "on" => "select", "id" => id})
    {:noreply, clip(st, id, false)}
  end

  defp event(%{"on" => "cell.open", "id" => id} = event, %{tree: [_ | _]} = st), do: {:noreply, clip(st, id, true, event["column"])}

  defp event(%{"on" => "shown"}, %{tree: [_ | _]} = st), do: {:noreply, st}

  defp event(%{"on" => on} = event, %{tree: [_ | _]} = st) when on != "run" or :erlang.map_get("verb", event) != "view" do
    say(st, "this is the tree, only looked at: `tree` shows the map again", [])
    {:noreply, st}
  end

  defp event(%{"on" => "run", "verb" => "view", "args" => %{"view" => asked}}, st) do
    case FlagHub.Uses.view(asked) do
      nil ->
        Logger.info("flag-hub: no view #{inspect(asked)}")
        {:noreply, st}

      view ->
        if lack = FlagHub.Uses.lack_of(view),
          do: {:noreply, told(st, {:error, "#{view}: #{lack}"}, "")},
          else: {:noreply, open(%{st | tree: nil}, view)}
    end
  end

  defp event(%{"on" => "run", "verb" => "guide", "args" => %{"lattice" => l}}, st)
      when is_binary(l) do
    {:noreply, configure(st, "lattice", l)}
  end

  # the cell size `fit` found, in the window where the labels are measured
  defp event(%{"on" => "run", "verb" => "cell", "args" => %{"cell" => [w, h]}}, st)
      when is_number(w) and is_number(h) and w >= 8 and h >= 8 do
    {:noreply, configure(st, "cell", [w, h])}
  end

  # The way back from `flow` (docs/ptopmap.md#d-back): the map's places are left, or those
  # of `flow` taken, by one number for all (`back 1`), or asked piece by piece.
  defp event(%{"on" => "run", "verb" => "back"} = event, st) do
    number = String.trim(get_in(event, ["args", "text"]) || "")

    cond do
      not flow?(st) -> {:noreply, told(st, {:error, "back: this is the map; it goes back from `flow`"}, "")}
      number == "" -> {:noreply, ask(%{st | back: %{}})}
      number =~ ~r/^[0-9]$/ -> {:noreply, settle(st, %{}, number)}
      true -> {:noreply, told(st, {:error, "back: a number from 0 to 9, or nothing, to be asked"}, "")}
    end
  end

  # a number for the piece asked about; none: no more questions, and nothing is changed
  defp event(%{"on" => "answer"}, %{back: nil} = st), do: {:noreply, st}

  defp event(%{"on" => "answer", "id" => id, "number" => number}, st) when is_binary(number) do
    case FlagHub.Flow.answer(st.model, st.back, id, number) do
      {:ok, %{"ok" => true, "value" => %{"back" => answer}}} -> {:noreply, ask(put_in(st.back[id], answer))}
      # (the map was changed meanwhile, or there is no such number)
      {:ok, %{"say" => why}} -> {:noreply, ask(st, why)}
      {:error, why} -> {:noreply, told(st, {:error, why}, "")}
    end
  end

  defp event(%{"on" => "answer"}, st) do
    {:noreply, st |> no_question() |> told(:ok, "back: left; nothing was changed")}
  end

  # new places for many nodes at once, computed in the window
  defp event(%{"on" => "run", "verb" => "place", "args" => %{"at" => at} = args}, st)
      when is_map(at) do
    if flow?(st), do: {:noreply, st |> show() |> told({:error, @by_arrows}, "")}, else: {:noreply, put(st, at, args)}
  end

  # done, or refused with the rows to look at: either way the map says so
  defp event(%{"on" => "run", "verb" => "sort"}, st) do
    case FlagHub.Model.sort(st.model) do
      {:ok, model, names} ->
        same = model == st.model
        # (what was deleted before has the former names)
        st = if same, do: st, else: commit(%{st | deleted: []}, model)
        say(st, if(same, do: "sorted already", else: "sorted, #{map_size(names)} renamed"), [])

        with false <- same, {:error, why} <- FlagHub.Activity.renamed(st.model, names),
          do: say(st, "sorted, but #{FlagHub.Model.effects_path()} has the former ids: #{why}", [])

        {:noreply, st}

      {:error, alone, open} ->
        why = for {text, [_ | _] = ids} <- [{"joined to nothing", alone}, {"arrows that lack an end", open}], do: "#{text}: #{few(ids)}"
        say(st, "not sorted, #{Enum.join(why, "; ")}", alone)
        tell(st, %{"pane" => "table", "on" => "select", "id" => hd(alone ++ open)})
        {:noreply, st}
    end
  end

  # The arrows of a kind are not drawn, or are again (docs/ptopmap.md#d-kind). It is only
  # looked at so: no row and no place is another.
  defp event(%{"on" => "run", "verb" => verb} = event, st) when verb in ["hide", "show"] do
    kind = String.trim(get_in(event, ["args", "text"]) || "")
    hidden = st.model.cfg["hidden"] || []
    there = for a <- st.model.cfg["arcs"], k = FlagHub.Model.kind(st.model, a["id"]), uniq: true, do: k

    case {verb, if(verb == "hide" and kind not in there, do: nil, else: kind)} do
      {"hide", nil} ->
        {:noreply, told(st, {:error, "hide: " <> if(there == [], do: "no arrow here has a kind", else: "say which kind of arrow: #{Enum.join(there, ", ")}")}, "")}

      {"hide", _} ->
        {:noreply, st |> configure("hidden", Enum.uniq(hidden ++ [kind])) |> told(:ok, "`show #{kind}` draws them again")}

      {"show", ""} ->
        {:noreply, st |> configure("hidden", []) |> told(:ok, "every kind of arrow is shown")}

      {"show", _} ->
        if kind in hidden,
          do: {:noreply, st |> configure("hidden", List.delete(hidden, kind)) |> told(:ok, "shown: #{kind}")},
          else: {:noreply, told(st, {:error, "show: #{kind} is not hidden"}, "")}
    end
  end

  # what holds several others is one whole, says a person, for all that have no kind yet
  defp event(%{"on" => "run", "verb" => "whole"}, st) do
    case FlagHub.Model.unmarked(st.model) do
      [] ->
        {:noreply, told(st, {:error, "whole: nothing holds several others and has no kind"}, "")}

      ids ->
        model = Enum.reduce(ids, st.model, &FlagHub.Model.set_cell(&2, &1, "kind", "whole"))
        {:noreply, st |> commit(model) |> told(:ok, "whole: #{few(ids)}")}
    end
  end

  # a draft for tezcatl's activity.json: a file to write in, nothing that is drawn
  defp event(%{"on" => "run", "verb" => "activity"}, st) do
    case FlagHub.Activity.draft(st.model) do
      {:ok, text} -> {:noreply, told(st, :ok, text)}
      no -> {:noreply, told(st, no, "")}
    end
  end

  # a new node: the hub names it, and tells both panes which it is
  defp event(%{"on" => "node.add", "at" => at}, st) do
    case FlagHub.Model.add_node(st.model, at) do
      nil ->
        Logger.info("flag-hub: no node added")
        {:noreply, st}

      {model, id} ->
        # (a place in `flow` is none in the map)
        model = if flow?(st), do: across(FlagHub.Model.place(model, %{id => nil}, %{}), id, at), else: model
        st = commit(st, model)
        for pane <- ["map", "table"], do: tell(st, %{"pane" => pane, "on" => "select", "id" => id})
        {:noreply, st}
    end
  end

  # a new arrow: the table goes to its row; the map stays with its node
  defp event(%{"on" => "arc.add", "from" => from, "to" => to}, st) do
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
  defp event(%{"on" => "row.delete", "ids" => ids}, st) when is_list(ids) do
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
  defp event(%{"on" => "run", "verb" => "undelete"}, st) do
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
  defp event(%{"on" => "shown", "view" => view, "rows" => rows}, st) when is_map(rows) do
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
  defp event(%{"pane" => "map", "on" => "select", "id" => id}, st) do
    tell(st, %{"pane" => "table", "on" => "select", "id" => id})
    {:noreply, st}
  end

  defp event(%{"on" => "cell.open", "id" => id, "column" => column}, st) do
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

  defp event(%{"pane" => "dictionary", "on" => on} = event, st) do
    tell_dictionary(st, nil, "table")

    case {on, event["value"], st.cell} do
      {"pick", value, {id, column}} when is_binary(value) ->
        model = FlagHub.Model.set_cell(st.model, id, column, value)
        # (left empty on purpose is settled, too)
        model = if value == "", do: FlagHub.Model.look_at(model, FlagHub.Uses.owner(column), [id]), else: model
        FlagHub.Dictionary.picked(column, value)
        Logger.info("flag-hub: dictionary -> #{id}.#{column}")
        {:noreply, commit(%{st | cell: nil}, model)}

      _ ->
        {:noreply, %{st | cell: nil}}
    end
  end

  # let go of in `flow`: only how far across is a person's to say
  defp event(%{"on" => "node.move", "id" => id, "at" => at} = event, st) when is_binary(id) do
    # (`by`: a part of `direct`, which has its own way)
    if flow?(st) and event["by"] == nil, do: {:noreply, commit(st, across(st.model, id, at))}, else: apply_event(event, st)
  end

  defp event(event, st), do: apply_event(event, st)

  defp apply_event(event, st) do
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
    # (what was typed in the tree's table is not taken: it is as it was)
    st = if st.tree not in [nil, []] and File.read(FlagHub.Model.tree_path()) != {:ok, FlagHub.Model.nodes_to_raw(st.tree)}, do: show(st), else: st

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
    model = begun(st.model, FlagHub.Model.put_rows(st.model, rows, view))
    was = st.model
    save_beside(st.model, model)
    # what the hub completed (a name, an end, a renamed node) goes to the table
    same = not completed?(rows, model) and FlagHub.Model.same_columns?(model, rows, view)
    st = %{st | plain: keep_plain(st, model), rev: st.rev + 1} |> write_views(model, if(same, do: %{view => current}, else: %{}))
    st = broadcast(st)
    Logger.info("flag-hub: the file of #{view} changed outside -> broadcast (rev #{st.rev})")
    twice(st, was)
  end

  # the model taken, and the file of each view written, but for those that say it already
  defp write_views(st, model, said \\ %{}) do
    model = FlagHub.Model.flowed(model)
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
    st = broadcast(st)
    Logger.info("flag-hub: #{key} -> #{inspect(value)} (rev #{rev})")
    st
  end

  defp put(st, at, args) do
    Logger.info("flag-hub: place #{map_size(at)} nodes")
    from = args["from"] || %{}
    commit(st, st.model |> FlagHub.Model.place(at, from) |> FlagHub.Model.shift(args["by"] || %{}, from))
  end

  # take an edited model: write what changed, and show it to every pane
  defp commit(st, model) do
    model = begun(st.model, model)
    was = st.model
    save_beside(st.model, model)
    st = %{st | plain: keep_plain(st, model), rev: st.rev + 1} |> write_views(model)
    st = broadcast(st)
    Logger.info("flag-hub: wrote rows, broadcast (rev #{st.rev})")
    twice(st, was)
  end

  # a node said to be in a second container, just now: the row stays, and the map says why
  # it holds nothing
  defp twice(st, was) do
    case FlagHub.Model.doubled(st.model) -- FlagHub.Model.doubled(was) do
      [] -> :ok
      [{id, why} | rest] -> say(st, "#{id}: #{short(why)}" <> if(rest == [], do: "", else: " (and #{length(rest)} more)"), [])
    end

    st
  end

  # a use in which something was decided is begun
  defp begun(old, model), do: FlagHub.Model.begin(model, FlagHub.Model.decided(old, model))

  # another view of the same map
  defp open(st, view) do
    model = st.model |> FlagHub.Model.set_view(view) |> FlagHub.Model.begin(String.split(view, "+"))
    configure(write_views(st, model), "view", view)
  end

  # --- what is saved (docs/bus.md#d-recipe) ----------------------------------

  defp to(%{model: %{cfg: %{"branch" => line}}} = st, line, view), do: told(open(%{st | tree: nil}, view), :ok, "at #{if line == "", do: view, else: line}")

  defp to(st, line, view) do
    case all_saved(st) do
      :ok -> taken(st, FlagHub.Recipe.over(st.model, line), line, view, "at #{if line == "", do: view, else: line}")
      no -> told(st, no, "")
    end
  end

  # the map as it is in that state, in the map's place
  defp taken(st, {:ok, state}, line, view, text) do
    model = FlagHub.Model.back_to(st.model, state)
    model = put_in(model.cfg["branch"], line)
    model = if view, do: model |> FlagHub.Model.set_view(view) |> FlagHub.Model.begin(String.split(view, "+")), else: model
    %{st | deleted: [], tree: nil, cell: nil} |> commit(model) |> told(:ok, text)
  end

  defp taken(st, no, _, _, _), do: told(st, no, "")

  defp all_saved(st) do
    case FlagHub.Recipe.tree(st.model) do
      {:ok, _, false} -> :ok
      {:ok, _, true} -> {:error, "not saved yet: `save`, `branch NAME` or `drop` first"}
      no -> no
    end
  end

  # what came of it, over the map; the tree, if that is shown, has it too
  defp told(st, {:error, why}, _) do
    say(st, why, [])
    st
  end

  defp told(st, :ok, text) do
    st = if st.tree, do: show(st), else: st
    say(st, text, [])
    st
  end

  defp place(%{cfg: %{"branch" => ""}}), do: "the map"
  defp place(%{cfg: %{"branch" => name}}), do: name

  defp show(st), do: broadcast(%{st | rev: st.rev + 1})

  # what a row of the tree says to do: `go_`, or the cell under the cursor if that says
  # something to do. An arrow's is that of the point it leads to.
  defp clip(st, id, focus, column \\ nil) do
    with %{"to" => to} <- Enum.find(st.tree, &(&1["id"] == id)), %{} = point <- Enum.find(st.tree, &(&1["id"] == to)) do
      text = if column in ["open_", "path"], do: point["open_"] || point["go_"], else: point["go_"]
      tell(st, clip_message(text, focus))
      %{st | clip: text}
    else
      _ -> st
    end
  end

  defp clip_message(text, focus), do: %{"pane" => "palette", "clip" => text, "focus" => focus}

  # --- `flow`, and the way back from it (docs/ptopmap.md#d-back) -------------------

  defp flow?(st), do: FlagHub.Uses.flow?(FlagHub.Model.view(st.model))

  defp across(model, id, at) do
    case FlagHub.Flow.moved(model, id, at) do
      {:ok, columns} -> Enum.reduce(columns, model, fn {c, v}, model -> FlagHub.Model.set_cell(model, id, c, v) end)
      {:error, why} -> Logger.info("flag-hub: #{why}") && model
    end
  end

  # the next question, its points marked; with none left, what was answered is done
  defp ask(st, why \\ nil) do
    case FlagHub.Flow.questions(st.model, st.back) do
      {:ok, []} ->
        settle(st, st.back, "answers")

      {:ok, [%{"id" => id, "say" => text, "choices" => choices, "with" => with} | rest]} ->
        text = "#{text} (#{length(rest) + 1} left)"
        say(st, "back: " <> if(why, do: "#{why}: ", else: "") <> short(text), with)
        tell(st, %{"pane" => "palette", "ask" => %{"id" => id, "text" => text, "choices" => choices}, "focus" => true})
        st

      {:error, why} ->
        st |> no_question() |> told({:error, why}, "")
    end
  end

  defp settle(st, answers, take) do
    case FlagHub.Flow.back(st.model, answers, take) do
      {:ok, places} ->
        view = FlagHub.Uses.below_flow(FlagHub.Model.view(st.model))
        st = no_question(st)
        # (what its places mean is decided now, for every point)
        st = put_in(st.model, FlagHub.Model.look_at(st.model, "flow", :all))
        st = if places == %{}, do: st, else: put(st, places, %{})
        text = if places == %{}, do: "the map's places are as they were", else: "places taken from `flow`: #{map_size(places)}"
        told(open(%{st | tree: nil}, view), :ok, "back at #{view}: #{text}")

      {:error, why} ->
        st |> no_question() |> told({:error, why}, "")
    end
  end

  defp no_question(%{back: nil} = st), do: st

  defp no_question(st) do
    tell(st, %{"pane" => "palette", "ask" => nil, "focus" => false})
    %{st | back: nil}
  end

  # another thing is done: the question is not open any more
  defp asked_no_more(st, %{"on" => on}) when on in @beside_question, do: st
  defp asked_no_more(st, %{"on" => "run", "verb" => verb}) when verb in ["cell", "guide"], do: st
  defp asked_no_more(st, _), do: no_question(st)

  # a long piece does not go on the map in one line
  defp short(text), do: if(String.length(text) > 90, do: String.slice(text, 0, 60) <> " … " <> String.slice(text, -28, 28), else: text)

  # `flow` cannot say the places: the map's are shown, and why
  defp not_placed(%{tree: nil, model: %{placed: {:error, why}}} = st), do: say(st, "flow: #{why}; these are the map's places", [])
  defp not_placed(_), do: :ok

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
    st = tree(st)
    msg = line(st)
    Enum.each(st.panes, fn sock -> :gen_tcp.send(sock, msg) end)
    not_placed(st)
    st
  end

  # the tree made anew, if it is shown; if it cannot be, the map says why
  defp tree(%{tree: nil} = st), do: st

  defp tree(st) do
    case FlagHub.Recipe.tree(st.model) do
      {:ok, rows, _} ->
        FlagHub.Model.replace(FlagHub.Model.tree_path(), FlagHub.Model.nodes_to_raw(rows))
        %{st | tree: rows}

      {:error, why} ->
        say(st, why, [])
        %{st | tree: nil}
    end
  end

  # what is shown: the map, or the tree
  defp line(st) do
    msg = if st.tree, do: FlagHub.Model.tree_message(st.model, st.tree, st.rev), else: FlagHub.Model.map_message(st.model, st.rev)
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
