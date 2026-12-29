defmodule FlagHub.TreeTest do
  # Needs `steps` (haskell_svgs) on PATH, or in FLAGMAN_STEPS. The hub's own processes, on a
  # store and a socket of the test's.
  use ExUnit.Case
  alias FlagHub.{Model, Tree}

  setup do
    dir = Path.join(System.tmp_dir!(), "flagman-tree-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    keys = ["XDG_DATA_HOME", "FLAGMAN_NODES", "FLAGMAN_MAP", "FLAGMAN_HUB", "FLAGMAN_STEPS"]
    old = Map.new(keys, &{&1, System.get_env(&1)})
    System.put_env(%{"XDG_DATA_HOME" => dir, "FLAGMAN_NODES" => nil, "FLAGMAN_MAP" => nil, "FLAGMAN_HUB" => Path.join(dir, "s")})

    on_exit(fn ->
      System.put_env(old)
      File.rm_rf!(dir)
    end)

    %{dir: dir}
  end

  defp hub(dir) do
    start_supervised!(FlagHub.Tree)
    start_supervised!(FlagHub.Server)
    {:ok, s} = :gen_tcp.connect({:local, Path.join(dir, "s")}, 0, [:binary, packet: :line, active: false, buffer: 1_000_000], 1000)
    s
  end

  defp say(s, event), do: :gen_tcp.send(s, JSON.encode!(event) <> "\n")
  defp run(s, verb, args \\ %{}), do: say(s, %{"pane" => "button", "on" => "run", "verb" => verb, "args" => args})

  # the next message that fits
  defp hear(s, fits) do
    {:ok, line} = :gen_tcp.recv(s, 0, 5000)
    msg = JSON.decode!(line)
    if fits.(msg), do: msg, else: hear(s, fits)
  end

  defp shown(s, view), do: hear(s, &(&1["pane"] == "map" and &1["def"]["view"] == view))["def"]
  defp at(def_, id), do: Enum.find(def_["nodes"], &(&1["id"] == id))["at"]
  defp move(s, id, at), do: say(s, %{"pane" => "map", "on" => "node.move", "id" => id, "at" => at})

  test "what was done is told from the rows before and after" do
    a = %{"id" => "a", "from" => "a", "to" => "a", "at" => [1, 1]}
    b = %{"id" => "b", "from" => "b", "to" => "b", "at" => [2, 1]}
    f = %{"id" => "f1", "from" => "a", "to" => "b"}
    said = fn old, new -> with %{"verb" => v, "ids" => ids} <- Tree.change(%{"rows" => old}, %{"rows" => new}), do: {v, ids} end
    assert said.([a, b], [Map.put(a, "color", nil), b]) == nil
    assert said.([a], [a, b, f]) == {"add", ["b", "f1"]}
    assert said.([a, b, f], [a]) == {"delete", ["b", "f1"]}
    assert said.([a, b], [%{a | "at" => [3, 3]}, b]) == {"move", ["a"]}
    assert said.([a, b], [%{a | "at" => [3, 3]}, %{b | "at" => [4, 4]}]) == {"place", ["a", "b"]}
    assert said.([a, b], [Map.put(a, "color", "blue"), b]) == {"color", ["a"]}
    assert said.([a, b], [Map.merge(a, %{"color" => "blue", "name" => "x"}), b]) == {"edit", ["a"]}
  end

  test "a map goes back to every column it had, and uses no number twice" do
    model = Model.load()
    state = JSON.decode!(JSON.encode!(Model.state(model)))
    id = hd(model.nodes)["id"]
    {later, new} = model |> Model.set_cell(id, "color", "green") |> Model.set_cell(id, "name", "x") |> Model.add_node([9, 9])
    {later, _} = Model.delete(later, [id])
    back = Model.back_to(later, state)
    assert Model.state(back) == state
    assert back.activity == later.activity
    assert {_, next} = Model.add_node(back, [1, 1])
    assert next != new
  end

  test "each change grows the tree; going back and editing makes a branch", %{dir: dir} do
    s = hub(dir)
    first = shown(s, "color")
    [a, b | _] = for n <- first["nodes"], n["at"], do: n["id"]
    was = at(first, a)

    move(s, a, [7, 7])
    move(s, a, [8, 8])
    move(s, b, [9, 1])
    run(s, "tree")
    tree = hear(s, &(&1["def"]["view"] == "tree"))
    assert for(n <- tree["def"]["nodes"], do: n["label"]) == ["start", "move #{a} ×2", "move #{b}"]
    assert tree["def"]["here"] == "j2" and tree["can"] == ["select"]
    assert tree["files"]["tree"] == Model.tree_path()

    # nothing is edited there, whatever is asked
    move(s, a, [1, 1])
    run(s, "place", %{"at" => %{a => [1, 1]}})
    assert hear(s, &(&1["on"] == "said"))["text"] =~ "only looked at"

    # a point selected is on the clip; from the table the command line is gone to, too
    say(s, %{"pane" => "map", "on" => "select", "id" => "j0"})
    assert hear(s, &(&1["pane"] == "palette")) == %{"pane" => "palette", "clip" => "go j0", "focus" => false}
    say(s, %{"pane" => "table", "on" => "cell.open", "id" => "e1", "column" => "id"})
    assert hear(s, &(&1["pane"] == "palette")) == %{"pane" => "palette", "clip" => "go j1", "focus" => true}

    # what is typed there is run: the map as it was, and the node edited selected
    run(s, "go", %{"text" => "j1"})
    back = shown(s, "color")
    assert at(back, a) == [8, 8] and at(back, b) == at(first, b)
    assert %{"mark" => [^a]} = hear(s, &(&1["on"] == "said"))
    assert hear(s, &(&1["on"] == "select"))["id"] == a

    move(s, b, [5, 5])
    run(s, "tree")
    tree = shown(s, "tree")
    assert for(e <- tree["arcs"], do: {e["from"], e["to"]}) == [{"j0", "j1"}, {"j1", "j2"}, {"j1", "j3"}]
    assert at(tree, "j3") == [1, 2]
    run(s, "go", %{"text" => "j0"})
    assert at(shown(s, "color"), a) == was
    run(s, "go", %{"text" => "j9"})
    assert hear(s, &(&1["on"] == "said" and &1["text"] =~ "no point"))["text"] =~ "j9"
  end

  test "of the tree a person writes the name and the command, in the table too", %{dir: dir} do
    s = hub(dir)
    a = hd(for n <- shown(s, "color")["nodes"], n["at"], do: n["id"])
    move(s, a, [7, 7])
    run(s, "point", %{"text" => "good"})
    assert hear(s, &(&1["on"] == "said"))["text"] =~ "j1 is called good"
    run(s, "tree")
    assert "good" in for(n <- shown(s, "tree")["nodes"], do: n["label"])

    rows = for l <- String.split(File.read!(Model.tree_path()), "\n", trim: true), do: JSON.decode!(l)
    typed = for r <- rows, do: if(r["id"] == "j0", do: Map.merge(r, %{"go" => "view: icon", "verb" => "other", "what_" => "?"}), else: Map.put(r, "name", r["name"]))
    File.write!(Model.tree_path(), Enum.map_join(typed, "\n", &JSON.encode!/1))
    hear(s, &(&1["def"]["view"] == "tree"))
    {:ok, rows} = Tree.rows()
    assert %{"go" => "view: icon", "verb" => "start", "what_" => "start"} = Enum.find(rows, &(&1["id"] == "j0"))
    say(s, %{"pane" => "map", "on" => "select", "id" => "j0"})
    assert hear(s, &(&1["pane"] == "palette"))["clip"] == "view: icon"
    # one of the map's commands leaves the tree
    run(s, "view", %{"view" => "icon"})
    shown(s, "icon")
  end

  test "the tree is there when the hub starts again, and has what was edited meanwhile", %{dir: dir} do
    s = hub(dir)
    a = hd(for n <- shown(s, "color")["nodes"], n["at"], do: n["id"])
    move(s, a, [7, 7])
    hear(s, &(&1["def"] && at(&1["def"], a) == [7, 7]))
    {:ok, before} = Tree.rows()
    assert length(before) == 3
    for id <- [FlagHub.Server, FlagHub.Tree], do: stop_supervised!(id)
    hub(dir)
    assert Tree.rows() == {:ok, before}
    for id <- [FlagHub.Server, FlagHub.Tree], do: stop_supervised!(id)

    Model.load() |> Model.set_cell(a, "color", "green") |> then(&for v <- Model.views(&1), do: Model.write_view(&1, v))
    hub(dir)
    {:ok, rows} = Tree.rows()
    assert %{"what_" => what} = Enum.find(rows, &(&1["here"] == true))
    assert what == "color #{a}"
  end

  test "without the program the map is edited as ever, and the tree says why", %{dir: dir} do
    System.put_env("FLAGMAN_STEPS", Path.join(dir, "nothing"))
    s = hub(dir)
    a = hd(for n <- shown(s, "color")["nodes"], n["at"], do: n["id"])
    move(s, a, [7, 7])
    assert at(hear(s, &(&1["def"] && at(&1["def"], a) == [7, 7]))["def"], a) == [7, 7]
    run(s, "tree")
    assert hear(s, &(&1["on"] == "said"))["text"] =~ "steps"

    # one that ends at once, too
    File.write!(Path.join(dir, "dies"), "#!/bin/sh\nexit 1\n")
    File.chmod!(Path.join(dir, "dies"), 0o755)
    System.put_env("FLAGMAN_STEPS", Path.join(dir, "dies"))
    for x <- 1..6, do: move(s, a, [x, 0])
    assert hear(s, &(&1["def"] && at(&1["def"], a) == [6, 0]))
    assert {:error, _} = Tree.rows()
  end
end
