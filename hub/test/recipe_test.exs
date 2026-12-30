defmodule FlagHub.RecipeTest do
  # Needs `recipe` (haskell_svgs) on PATH, or in FLAGMAN_RECIPE. The hub's own processes, on
  # a store and a socket of the test's.
  use ExUnit.Case
  alias FlagHub.{Model, Recipe}

  setup do
    dir = Path.join(System.tmp_dir!(), "flagman-recipe-#{System.pid()}-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    keys = ["XDG_DATA_HOME", "FLAGMAN_NODES", "FLAGMAN_MAP", "FLAGMAN_HUB", "FLAGMAN_RECIPE"]
    old = Map.new(keys, &{&1, System.get_env(&1)})
    System.put_env(%{"XDG_DATA_HOME" => dir, "FLAGMAN_NODES" => nil, "FLAGMAN_MAP" => nil, "FLAGMAN_HUB" => Path.join(dir, "s")})

    on_exit(fn ->
      System.put_env(old)
      File.rm_rf!(dir)
    end)

    %{dir: dir}
  end

  defp hub(dir) do
    start_supervised!(FlagHub.Recipe)
    start_supervised!(FlagHub.Server)
    {:ok, s} = :gen_tcp.connect({:local, Path.join(dir, "s")}, 0, [:binary, packet: :line, active: false, buffer: 1_000_000], 1000)
    s
  end

  defp stop, do: for(id <- [FlagHub.Server, FlagHub.Recipe], do: stop_supervised!(id))

  defp say(s, event), do: :gen_tcp.send(s, JSON.encode!(event) <> "\n")
  defp run(s, verb, args \\ %{}), do: say(s, %{"pane" => "button", "on" => "run", "verb" => verb, "args" => args})
  defp run_text(s, verb, text), do: run(s, verb, %{"text" => text})

  # the next message that fits
  defp hear(s, fits) do
    {:ok, line} = :gen_tcp.recv(s, 0, 5000)
    msg = JSON.decode!(line)
    if fits.(msg), do: msg, else: hear(s, fits)
  end

  defp shown(s, view), do: hear(s, &(&1["pane"] == "map" and &1["def"]["view"] == view))["def"]
  defp told(s), do: hear(s, &(&1["on"] == "said"))["text"]
  defp at(def_, id), do: Enum.find(def_["nodes"], &(&1["id"] == id))["at"]
  defp label(def_, id), do: Enum.find(def_["nodes"], &(&1["id"] == id))["label"]
  defp colour(def_, id), do: Enum.find(def_["nodes"], &(&1["id"] == id))["color"]
  defp move(s, id, at), do: say(s, %{"pane" => "map", "on" => "node.move", "id" => id, "at" => at})
  defp placed(def_), do: for(n <- def_["nodes"], n["at"], do: n["id"])

  # the tree, and the map again
  defp tree(s) do
    run(s, "tree")
    tree = shown(s, "tree")
    run(s, "tree")
    shown(s, "color")
    tree
  end

  test "a map never saved has a tree in which nothing is done, those not made yet too", %{dir: dir} do
    s = hub(dir)
    shown(s, "color")
    run(s, "tree")
    msg = hear(s, &(&1["def"]["view"] == "tree"))
    ids = for n <- msg["def"]["nodes"], do: n["id"]
    assert ids == ["plain" | for(u <- FlagHub.Uses.all(), do: u["name"])]
    assert Enum.uniq(for(n <- msg["def"]["nodes"], do: n["color"])) == ["grey"]
    assert label(msg["def"], "panel") == "panel: not made yet"
    assert msg["def"]["here"] == "color" and msg["can"] == ["select"] and msg["files"]["tree"] == Model.tree_path()
    run_text(s, "go", "panel")
    assert told(s) == "panel: not made yet"
  end

  test "what is decided is seen in the tree; saved, a branch, and each as it was", %{dir: dir} do
    s = hub(dir)
    first = shown(s, "color")
    [a, b | _] = placed(first)
    was = at(first, b)
    move(s, a, [7, 7])
    run(s, "save")
    assert told(s) == "saved: the map"
    move(s, a, [8, 8])
    tree = tree(s)
    assert label(tree, "map") =~ ~r/^map \d+\/\d+ \*$/ and colour(tree, "map") in ["blue", "green"]

    # from one to the other only with nothing unsaved
    run_text(s, "branch", "other")
    assert told(s) == "a branch: other"
    move(s, b, [1, 9])
    run_text(s, "go", "color")
    assert told(s) =~ "not saved yet"
    run(s, "save")
    assert told(s) == "saved: other"
    run_text(s, "go", "color")
    assert told(s) == "at color"
    tree = tree(s)
    assert {"color", "other"} in for(e <- tree["arcs"], do: {e["from"], e["to"]})

    run_text(s, "go", "other")
    back = shown(s, "color")
    assert at(back, a) == [8, 8] and at(back, b) == [1, 9]
    run_text(s, "go", "map")
    back = shown(s, "map")
    assert at(back, a) == [7, 7] and at(back, b) == was
    assert told(s) == "at map"
    move(s, a, [0, 0])
    run(s, "drop")
    assert told(s) == "as it was saved: the map"
    run_text(s, "go", "nowhere")
    assert told(s) == "no nowhere in the tree"
    run_text(s, "branch", "icon")
    assert told(s) =~ "no name for a branch"

    # only what is its own is in the one file, by the map's id
    rows = for l <- File.stream!(Recipe.path()), do: JSON.decode!(l)
    id = Model.load().cfg["map_id"]
    assert Enum.all?(rows, &(&1["map"] == id))
    assert %{"adds" => adds, "gone" => []} = Enum.find(rows, &(&1["id"] == "other"))
    assert adds == %{a => %{"at" => [8, 8]}, b => %{"at" => [1, 9]}}
  end

  # The table saves its file itself, and the hub looks at it every 400 ms: an event that
  # comes sooner must not write over what was saved.
  test "a cell saved in the table is there after whatever comes next from a pane", %{dir: dir} do
    s = hub(dir)
    [a, b, c, d | _] = placed(shown(s, "color"))

    typed = fn id, text ->
      path = Model.view_path("color")
      rows = for r <- Model.read_rows(File.read!(path)), do: if(r["id"] == id, do: Map.put(r, "label", text), else: r)
      File.write!(path, Model.nodes_to_raw(rows))
    end

    kept = fn id, text ->
      assert hear(s, &(&1["def"] && &1["def"]["view"] == "color" && label(&1["def"], id) == text))
      # (the event itself is over, too, when the hub answers the next one)
      say(s, %{"pane" => "map", "on" => "select", "id" => id})
      hear(s, &(&1["on"] == "select" and &1["id"] == id))
      row = Enum.find(Model.read_rows(File.read!(Model.view_path("color"))), &(&1["id"] == id))
      assert row["label"] == text
    end

    pick = fn ->
      say(s, %{"pane" => "table", "on" => "cell.open", "id" => a, "column" => "color"})
      hear(s, &(&1["pane"] == "dictionary" and &1["focus"] == "dictionary"))
      typed.(a, "pick")
      say(s, %{"pane" => "dictionary", "on" => "pick", "value" => "red"})
    end

    for {name, event} <- [
          {"move", fn -> move(s, b, [7, 7]) end},
          {"place", fn -> run(s, "place", %{"at" => %{b => [8, 8]}}) end},
          {"add", fn -> say(s, %{"pane" => "map", "on" => "node.add", "at" => [30, 30]}) end},
          {"arrow", fn -> say(s, %{"pane" => "map", "on" => "arc.add", "from" => a, "to" => c}) end},
          {"delete", fn -> say(s, %{"pane" => "table", "on" => "row.delete", "ids" => [d]}) end},
          {"undelete", fn -> run(s, "undelete") end}
        ] do
      typed.(a, name)
      event.()
      kept.(a, name)
    end

    pick.()
    kept.(a, "pick")
    stop()
    row = Enum.find(Model.rows(Model.load()), &(&1["id"] == a))
    assert row["label"] == "pick"
  end

  test "nothing is edited in the tree; its points and rows are on the clip", %{dir: dir} do
    s = hub(dir)
    a = hd(placed(shown(s, "color")))
    run(s, "tree")
    shown(s, "tree")
    move(s, a, [1, 1])
    assert told(s) =~ "only looked at"
    say(s, %{"pane" => "map", "on" => "select", "id" => "icon"})
    assert hear(s, &(&1["pane"] == "palette" and &1["clip"] != nil)) == %{"pane" => "palette", "clip" => "go icon", "focus" => false}
    say(s, %{"pane" => "table", "on" => "cell.open", "id" => "e1", "column" => "id"})
    assert hear(s, &(&1["pane"] == "palette")) == %{"pane" => "palette", "clip" => "go map", "focus" => true}

    # what is typed in its table is not taken
    text = File.read!(Model.tree_path())
    File.write!(Model.tree_path(), String.replace(text, "go icon", "go away"))
    shown(s, "tree")
    assert File.read!(Model.tree_path()) == text
    run_text(s, "go", "icon")
    assert shown(s, "icon")
  end

  test "left empty on purpose is settled, and `done` settles the rest", %{dir: dir} do
    s = hub(dir)
    a = hd(placed(shown(s, "color")))
    run(s, "view", %{"view" => "icon"})
    shown(s, "icon")
    say(s, %{"pane" => "table", "on" => "cell.open", "id" => a, "column" => "icon"})
    File.mkdir_p!(Path.join([dir, "flagman", "icons"]))
    say(s, %{"pane" => "table", "on" => "cell.open", "id" => a, "column" => "color"})
    hear(s, &(&1["pane"] == "dictionary" and &1["focus"] == "dictionary"))
    say(s, %{"pane" => "dictionary", "on" => "pick", "value" => ""})
    run(s, "tree")
    assert label(shown(s, "tree"), "icon") =~ "icon 0/"
    run_text(s, "go", "icon")
    run(s, "done")
    assert told(s) == "at icon" and told(s) == "done: icon"
    run(s, "tree")
    tree = shown(s, "tree")
    assert colour(tree, "icon") == "green" and colour(tree, "uid") == "grey"
    stop()
    # it is provisional, and there when the hub starts again
    s = hub(dir)
    shown(s, "icon")
    run(s, "tree")
    assert colour(shown(s, "tree"), "icon") == "green"
  end

  test "a reflected file is said in the tree, and gone on from", %{dir: dir} do
    s = hub(dir)
    a = hd(placed(shown(s, "color")))
    move(s, a, [7, 7])
    # (`Model.load` below may write the files: not while the hub does)
    hear(s, &(&1["def"] && at(&1["def"], a) == [7, 7]))
    file = Path.join([dir, "flagman", "versions", "x.1.json"])
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, JSON.encode!(%{"map_id" => Model.load().cfg["map_id"], "nodes" => []}))
    say(s, %{"pane" => "map", "on" => "reflected", "path" => file})
    run_text(s, "take", "color")
    assert told(s) =~ "not saved yet"
    run(s, "save")
    move(s, a, [8, 8])
    run(s, "save")
    run_text(s, "take", "color")
    assert told(s) == "saved: the map" and told(s) == "saved: the map" and told(s) =~ "from the file of color"
    run(s, "tree")
    shown(s, "tree")
    row = Enum.find(Model.read_rows(File.read!(Model.tree_path())), &(&1["id"] == "color"))
    assert row["path"] == "versions/x.1.json" and row["open_"] == "take color" and row["file_"] == nil
    say(s, %{"pane" => "table", "on" => "cell.open", "id" => "color", "column" => "open_"})
    assert hear(s, &(&1["pane"] == "palette" and &1["clip"] != nil))["clip"] == "take color"
    run(s, "tree")
    assert at(shown(s, "color"), a) == [7, 7]
    run(s, "drop")
    assert at(shown(s, "color"), a) == [8, 8]
    File.rm!(file)
    run_text(s, "take", "color")
    assert told(s) =~ "as it was saved" and told(s) =~ "is gone"
  end

  test "rows renamed by a sort are renamed in a branch", %{dir: dir} do
    s = hub(dir)
    shown(s, "color")
    model = Model.load()
    {model, first} = Model.add_node(model, [20, 1])
    {model, id} = Model.add_node(model, [21, 1])
    {model, _} = Model.add_arc(model, id, "acc")
    {model, _} = Model.delete(model, [first])
    assert Recipe.save(model) == :ok
    assert Recipe.branch(Model.place(model, %{id => [40, 40]}, %{}), "far") == :ok
    {:ok, sorted, names} = Model.sort(model)
    assert names[id] not in [nil, id]
    assert Recipe.save(sorted) == :ok
    {:ok, state} = Recipe.over(sorted, "far")
    assert Enum.find(state["rows"], &(&1["id"] == names[id]))["at"] == [40, 40]
    assert length(state["rows"]) == length(Model.rows(model))
  end

  test "another map's recipe is left as it is, and one not understood is not written over", %{dir: dir} do
    File.mkdir_p!(Path.join(dir, "flagman"))
    other = ~s({"id":"plain", "map":"zzzz","rows":[]}\n)
    File.write!(Recipe.path(), other)
    s = hub(dir)
    shown(s, "color")
    run(s, "save")
    assert told(s) == "saved: the map"
    assert String.starts_with?(File.read!(Recipe.path()), other)
    File.write!(Recipe.path(), "half {")
    run(s, "save")
    assert told(s) =~ "not understood"
    assert File.read!(Recipe.path()) == "half {"
  end

  test "a person's look goes before the usual one", %{dir: dir} do
    File.mkdir_p!(Path.join(dir, "flagman"))
    look = Path.join([dir, "flagman", "tree.look.json"])
    File.write!(look, ~s([{"match":{"id":"icon"},"set":{"color":"amber"}}]))
    s = hub(dir)
    shown(s, "color")
    tree = tree(s)
    assert colour(tree, "icon") == "amber" and colour(tree, "text") == "grey"
    File.write!(look, "no")
    assert colour(tree(s), "icon") == "grey"
  end

  test "without the program the map is edited as ever, and the tree says why", %{dir: dir} do
    for {name, text} <- [{"nothing", nil}, {"dies", "#!/bin/sh\nexit 1\n"}] do
      path = Path.join(dir, name)
      if text, do: File.write!(path, text) && File.chmod!(path, 0o755)
      System.put_env("FLAGMAN_RECIPE", path)
      s = hub(dir)
      a = hd(placed(shown(s, "color")))
      for x <- 1..6, do: move(s, a, [x, 3])
      assert hear(s, &(&1["def"] && at(&1["def"], a) == [6, 3]))
      run(s, "tree")
      assert told(s) =~ "`recipe`"
      run(s, "save")
      assert told(s) =~ "`recipe`"
      stop()
      File.rm_rf!(Path.join(dir, "flagman"))
    end
  end
end
