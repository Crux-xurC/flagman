defmodule FlagHub.ModelTest do
  # Needs `flag-direct` on PATH: nix develop .#hub -c mix test --no-start
  use ExUnit.Case
  alias FlagHub.Model

  setup do
    dir = Path.join(System.tmp_dir!(), "flagman-test-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    old = Map.new(["XDG_DATA_HOME", "FLAGMAN_NODES", "FLAGMAN_MAP"], &{&1, System.get_env(&1)})
    System.put_env(%{"XDG_DATA_HOME" => dir, "FLAGMAN_NODES" => nil, "FLAGMAN_MAP" => nil})

    on_exit(fn ->
      System.put_env(old)
      File.rm_rf!(dir)
    end)
  end

  defp save(model) do
    Model.write_map(model)
    Model.write_nodes(model)
    Model.write_direct(model)
    model
  end

  defp direct(model), do: Model.set_view(model, "direct")

  # a part of `direct` moved, as the window says it
  defp shift(model, id, {row, column}, by, at \\ [2, 2], from \\ nil),
    do: Model.shift(model, %{id => %{"row" => row, "column" => column, "by" => by, "at" => at}}, %{id => from})

  defp ids(rows), do: for(r <- rows, do: r["id"])
  defp at(rows, id), do: Enum.find(rows, &(&1["id"] == id))["at"]

  test "place gives many nodes a place at once, and nil takes one back" do
    model = Model.load()
    [a, b | _] = for n <- model.nodes, do: n["id"]
    was = Map.new(model.nodes, &{&1["id"], &1["at"]})
    placed = Model.place(model, %{a => [6.5, 2.25], b => [3, 3]}, %{})
    now = Map.new(placed.nodes, &{&1["id"], &1["at"]})
    assert now == Map.merge(was, %{a => [6.5, 2.25], b => [3, 3]})
    assert Enum.sort(for m <- placed.activity, do: m["id"]) == Enum.sort([a, b])
    save(placed)
    assert Map.new(Model.load().nodes, &{&1["id"], &1["at"]}) == now
    assert %{"at" => nil} = hd(Model.place(placed, %{a => nil}, %{}).nodes)
  end

  test "direct has the rows of map, and two columns more" do
    map = Model.load()
    model = save(put_in(direct(map).cfg["lattice"], "concentric"))
    model = save(model |> shift("f1", {"f1", "node"}, [0, 1.5]) |> shift("place_merge", {"place", "merge"}, [1, 0]))
    assert Model.load() == %{model | activity: []}
    assert model.nodes == map.nodes and model.cfg["arcs"] == map.cfg["arcs"]

    rows = Model.direct_rows(model)
    assert Model.ends(rows) == Model.ends(Model.rows(map))
    assert for(r <- rows, do: Map.drop(r, ["node", "merge"])) == Model.rows(map)
    # an arrow has a node, f4 is containment; two arrive at place alone
    assert for(%{"id" => id, "node" => by} <- rows, do: {id, by}) == [{"f1", [0, 1.5]}, {"f2", nil}, {"f3", nil}]
    assert for(%{"id" => id, "merge" => by} <- rows, do: {id, by}) == [{"place", [1, 0]}]
    assert Model.parse_nodes(Model.read_direct_raw()) == rows
    refute Model.read_nodes_raw() =~ ~r/node"|merge/

    # the window is sent those rows
    def_ = Model.map_message(model, 1)["def"]
    assert ids(def_["nodes"]) == ids(map.nodes) and ids(def_["arcs"]) == ["f1", "f2", "f3"]
    assert Model.shown(Model.set_view(model, "map")) == Model.shown(map)
  end

  test "a place given while direct is shown is the map's" do
    model = Model.place(direct(Model.load()), %{"acc" => [9, 9]}, %{})
    assert at(model.nodes, "acc") == [9, 9]
    assert at(Model.shown(Model.set_view(model, "map")).nodes, "acc") == [9, 9]
  end

  test "the table saved over direct: each column goes to its own" do
    model = direct(Model.load())
    typed = for r <- Model.direct_rows(model) do
      case r["id"] do
        "f1" -> Map.merge(r, %{"node" => [1, 2], "label" => "go"})
        "place" -> Map.merge(r, %{"id" => "buy", "merge" => [0, 3]})
        _ -> Map.put(r, "merge", nil)
      end
    end
    now = Model.put_rows(model, typed)
    assert now.shifts == %{"f1" => %{"node" => [1, 2]}, "buy" => %{"merge" => [0, 3]}}
    assert hd(now.cfg["arcs"]) == %{"id" => "f1", "from" => "acc", "to" => "buy", "label" => "go"}

    # and rows of map leave them, whatever else is typed
    again = for r <- Model.rows(now), do: if(r["id"] == "buy", do: %{r | "id" => "shop"}, else: r)
    assert Model.put_map_rows(now, again).shifts == %{"f1" => %{"node" => [1, 2]}, "shop" => %{"merge" => [0, 3]}}

    # with no hub there: the file written last
    save(now)
    File.write!(Model.direct_path(), Model.nodes_to_raw(for r <- Model.direct_rows(now), r["id"] != "f3", do: r))
    for p <- [Model.nodes_path(), Model.plain_path()], do: File.touch(p, System.os_time(:second) - 10)
    later = Model.load()
    assert ids(later.cfg["arcs"]) == ["f1", "f2", "f4"] and later.shifts == now.shifts
    refute Model.read_nodes_raw() =~ ~s("f3")
  end

  test "what the window computed is in the table's files, and never read back" do
    model = Model.load()
    drawn = %{"acc" => %{"at_" => [1, 1], "node_at_" => [9, 9], "label" => "no"}, "f1" => %{"node_at_" => [2, 1]}, "place" => %{"at_" => [4, 1], "merge_at_" => [3, 2]}}
    # `map` has `at_` alone; `direct` that and its own
    map = Model.draw(model, drawn)
    Model.write_nodes(map)
    row = fn raw, id -> raw |> String.split("\n", trim: true) |> Enum.map(&JSON.decode!/1) |> Enum.find(&(&1["id"] == id)) end
    assert %{"at" => [1, 1], "at_" => [1, 1], "label" => "Account"} = acc = row.(Model.read_nodes_raw(), "acc")
    refute Map.has_key?(acc, "node_at_")
    assert %{"at_" => nil} = row.(Model.read_nodes_raw(), "b")
    refute Map.has_key?(row.(Model.read_nodes_raw(), "f1"), "at_")

    direct = Model.draw(direct(model), drawn)
    Model.write_direct(direct)
    assert %{"node" => nil, "node_at_" => [2, 1]} = row.(Model.read_direct_raw(), "f1")
    assert %{"merge" => nil, "merge_at_" => [3, 2], "at_" => [4, 1]} = row.(Model.read_direct_raw(), "place")
    # f4 is containment, and has none
    refute Map.has_key?(row.(Model.read_direct_raw(), "f4"), "node_at_")

    # typed over, it says nothing; a file that has it so is known to be wrong
    typed = String.replace(Model.read_nodes_raw(), ~s("at_":[1,1]), ~s("at_":[7,7]))
    assert Model.parse_nodes(typed) == Model.rows(model)
    assert Model.says?(Model.read_nodes_raw(), Model.table_rows(map, "map"))
    refute Model.says?(typed, Model.table_rows(map, "map"))
    assert Model.load() == model
    assert FlagHub.Dictionary.definition(model, "acc", "at_")["candidates"] == []
    refute JSON.encode!(Model.map_message(direct, 1)) =~ "at_"
  end

  test "a use says what it adds, and stands on what is there" do
    assert for(u <- FlagHub.Uses.chain("direct"), do: u["name"]) == ["map", "direct"]
    for u <- FlagHub.Uses.chain("direct") do
      assert Enum.all?(Map.keys(u["shown"]), &FlagHub.Uses.computed?/1)
      refute Enum.any?(Map.keys(u["columns"]), &FlagHub.Uses.computed?/1)
      assert Enum.all?(Map.values(u["columns"]) ++ Map.values(u["shown"]), &(&1["for"] in ["node", "arrow", "row", "relation", "merged", "map"]))
    end
  end

  test "deleting a node takes its arrows, an arrow itself alone" do
    model = shift(Model.load(), "f1", {"f1", "node"}, [1, 1])
    {less, gone} = Model.delete(model, ["place"])
    assert gone == ["place", "f1", "f2", "f3"]
    assert ids(less.nodes) == ["acc", "b", "ord", "svc"] and ids(less.cfg["arcs"]) == ["f4"] and less.shifts == %{}
    # what it held stays, in nothing
    {less, ["svc", "f4"]} = Model.delete(less, ["svc"])
    assert {[_, _, %{"id" => "ord"} = ord], []} = Model.held(less)
    refute ord["within"]
    # the numbers are not used again
    assert {_, "f5"} = Model.add_arc(less, "acc", "b")

    assert {one, ["f2"]} = Model.delete(model, ["f2"])
    assert length(one.nodes) == 5 and ids(one.cfg["arcs"]) == ["f1", "f3", "f4"]
    assert Model.delete(model, ["nobody", nil]) == nil
    assert {_, ["b", "f2", "f3"]} = Model.delete(model, ["f2", "b"])

    # brought back, each to its place, with what was moved in direct; what was made since stays
    {less, gone} = Model.delete(model, ["place"])
    assert %{Model.restore(less, model, gone) | activity: []} == model
    {more, "n1"} = Model.add_node(less, [0, 0])
    back = Model.restore(more, model, gone)
    assert ids(back.nodes) == ids(model.nodes) ++ ["n1"] and back.cfg["arcs"] == model.cfg["arcs"]
    assert back.shifts == model.shifts
    assert Model.delete(direct(model), ["f2"]) == nil
  end

  test "what is added to the map is in direct, the rest as it was" do
    before = Model.load() |> direct() |> shift("f1", {"f1", "node"}, [2, 2])
    rows = Model.rows(before) ++ [%{"id" => "n1"}, %{"id" => "f5", "from" => "ord", "to" => "n1"}]
    later = Model.put_map_rows(before, rows)
    {was, now} = {Model.shown(before), Model.shown(later)}
    assert was.nodes -- now.nodes == [] and ids(now.nodes -- was.nodes) == ["n1"]
    assert was.arcs -- now.arcs == [] and now.arcs -- was.arcs == [%{"id" => "f5", "from" => "ord", "to" => "n1", "node" => nil}]
  end

  test "a node is added with an id only, and no number is used twice" do
    {model, "n1"} = Model.add_node(Model.load(), [2.5, 3])
    assert List.last(model.nodes) == %{"id" => "n1", "at" => [2.5, 3]}
    {model, "n2"} = Model.add_node(model, [3, 3])
    save(model)
    # the last one deleted in the table, and the hub started again
    gone = &Enum.reject(Model.rows(&1), fn r -> r["id"] in ["n2", "f4"] end)
    save(Model.put_rows(Model.load(), gone.(model)))
    model = Model.put_rows(Model.load(), gone.(Model.load()) ++ [%{"from" => "b", "to" => "n1"}])
    assert List.last(model.cfg["arcs"])["id"] == "f5"
    assert {_, "n3"} = Model.add_node(model, [1, 1])

    # numbers typed by hand count too, from the start on
    File.rm!(Model.map_path())
    File.write!(Model.nodes_path(), ~s({"id":"n7"}\n))
    Model.load()
    File.write!(Model.nodes_path(), ~s({"id":"a"}\n))
    assert {_, "n8"} = Model.add_node(Model.load(), [1, 1])

    # not on a view, nor nowhere
    assert Model.add_node(direct(model), [1, 1]) == nil
    assert Model.add_node(model, "x") == nil
    refute Map.has_key?(Model.map_message(model, 1)["def"], "last")
  end

  test "an arrow is added between nodes that are there, each its own" do
    {model, "f5"} = Model.add_arc(Model.load(), "acc", "place")
    {model, "f6"} = Model.add_arc(model, "b", "b")
    assert Enum.take(model.cfg["arcs"], -2) == [%{"id" => "f5", "from" => "acc", "to" => "place"}, %{"id" => "f6", "from" => "b", "to" => "b"}]
    assert length(model.nodes) == 5
    save(model)
    assert Model.load() == model
    assert Enum.all?(["f1", "f5", "f6"], &(&1 in ids(Model.shown(direct(model)).arcs)))
    assert Model.add_arc(model, "acc", "nobody") == nil
    assert Model.add_arc(direct(model), "acc", "b") == nil
  end

  test "sort closes up the numbers, and what goes by them follows" do
    rows = [
      %{"id" => "n3", "at" => [1, 1]}, %{"id" => "shop"}, %{"id" => "n7", "within" => "shop"}, %{"id" => "f2"},
      %{"id" => "f9", "from" => "f2", "to" => "n7", "label" => "last"}, %{"id" => "go", "from" => "n7", "to" => "n3"},
      %{"id" => "f5", "from" => "n3", "to" => "n7"}, %{"id" => "f4", "from" => "n3", "to" => "f2"}
    ]

    model = Model.load() |> Model.take_rows(rows) |> direct()
    model = model |> shift("f9", {"f9", "node"}, [2, 2], [2, 2], [1, 2]) |> shift("n7_merge", {"n7", "merge"}, [3, 3])
    # the move of one deleted since, whose number another gets
    model = %{model | activity: model.activity ++ [%{"id" => "n1", "from" => [0, 0], "to" => [1, 1], "time" => 1}]}
    before = Model.shown(model)
    {:ok, sorted, names} = Model.sort(model)
    assert names == %{"n3" => "n1", "n7" => "n2", "f5" => "f1", "f9" => "f5", "f4" => "f3", "f10" => "f4"}
    assert ids(sorted.nodes) == ["n1", "shop", "n2", "f2"]
    assert Enum.find(elem(Model.held(sorted), 0), &(&1["id"] == "n2"))["within"] == "shop"
    ends = for a <- sorted.cfg["arcs"], do: {a["id"], a["from"], a["to"]}
    assert ends == [{"f1", "n1", "n2"}, {"f3", "n1", "f2"}, {"f4", "shop", "n2"}, {"go", "n2", "n1"}, {"f5", "f2", "n2"}]
    assert List.last(sorted.cfg["arcs"])["label"] == "last"
    assert sorted.cfg["last"] == %{"n" => 2, "f" => 5}
    assert [%{"names" => ^names}] = sorted.cfg["sorted"]
    assert ids(sorted.activity) == ["f5"]

    # the view is the same one, renamed, its places with it
    after_ = Model.shown(sorted)
    assert sorted.shifts == %{"f5" => %{"node" => [2, 2]}, "n2" => %{"merge" => [3, 3]}}
    assert length(after_.nodes) == length(before.nodes) and length(after_.arcs) == length(before.arcs)

    # again, nothing
    assert Model.sort(sorted) == {:ok, sorted, %{}}
    save(sorted)
    assert Model.load() == %{sorted | activity: []}
    assert {_, "n3"} = Model.add_node(Model.set_view(sorted, "map"), [0, 0])
  end

  test "sort is refused while a node is joined to nothing or an arrow lacks an end" do
    fine = Model.load()
    assert {:ok, ^fine, %{}} = Model.sort(fine)
    {model, "n1"} = Model.add_node(fine, [1, 1])
    assert Model.sort(model) == {:error, ["n1"], []}
    # its own arrow is one; a container's part is joined to it
    {own, "f5"} = Model.add_arc(model, "n1", "n1")
    assert {:ok, _, %{}} = Model.sort(own)
    {held, id} = Model.add_arc(model, "b", "n1")
    assert {:ok, _, %{}} = Model.sort(Model.set_cell(held, id, "in", "true"))
    gone = Enum.reject(Model.rows(fine), &(&1["id"] == "acc"))
    assert Model.sort(Model.put_rows(fine, gone)) == {:error, [], ["f1"]}
  end

  test "the plain map is a file of three columns, and map stands on it" do
    model = Model.load()
    plain = Model.parse_nodes(Model.read_plain_raw())
    assert Enum.all?(plain, &(Enum.sort(Map.keys(&1)) == ["from", "id", "to"]))
    assert Model.ends(plain) == Model.ends(Model.rows(model)) and length(plain) == 9

    # a row added, one gone, one renamed there: the others keep what map has
    edited = for(r <- plain, r["id"] != "f3", do: if(r["id"] == "acc", do: %{r | "id" => "account"}, else: r)) ++ [%{"id" => "n1", "from" => "n1", "to" => "n1"}]
    write = fn -> File.write!(Model.plain_path(), Model.nodes_to_raw(edited)) end
    write.()
    # (made later than the other files: edited with no hub there)
    for p <- [Model.nodes_path(), Model.direct_path()], do: File.touch!(p, System.os_time(:second) - 10)
    later = Model.load()
    assert ids(later.nodes) == ["account", "place", "b", "ord", "svc", "n1"]
    assert hd(later.nodes) == %{hd(model.nodes) | "id" => "account"}
    assert List.last(later.nodes) == %{"id" => "n1"}
    assert ids(later.cfg["arcs"]) == ["f1", "f2", "f4"] and hd(later.cfg["arcs"])["from"] == "account"
    # both files say so now
    assert Model.ends(Model.parse_nodes(Model.read_nodes_raw())) == Model.ends(Model.parse_nodes(Model.read_plain_raw()))
    assert Model.load() == later

    # the table saved with no hub there: its rows are the person's too
    File.write!(Model.nodes_path(), Model.nodes_to_raw(Enum.reject(Model.rows(later), &(&1["id"] == "n1"))))
    for p <- [Model.plain_path(), Model.direct_path()], do: File.touch!(p, System.os_time(:second) - 10)
    assert "n1" not in ids(Model.load().nodes)
    refute Model.read_plain_raw() =~ "n1"
  end

  test "containment said in a column becomes an arrow, the former file kept" do
    old = ~s({"id":"a","from":"a","to":"a","label":"A"}\n{"id":"b","from":"b","to":"b","within":"a"}\n{"id":"f2","from":"b","to":"b"}\n)
    File.write!(Model.nodes_path(), old)
    model = Model.load()
    assert model.cfg["arcs"] == [%{"id" => "f2", "from" => "b", "to" => "b"}, %{"id" => "f3", "from" => "a", "to" => "b", "in" => true}]
    refute Model.read_nodes_raw() =~ "within"
    assert File.read!(Model.nodes_path() <> ".old") == old
    assert Model.load() == model
    # typed in the table: the one arrow there is changes
    typed = for r <- Model.rows(model), do: if(r["id"] == "b", do: Map.put(r, "within", "c"), else: r)
    arcs = Model.put_rows(model, typed ++ [%{"id" => "c"}]).cfg["arcs"]
    assert %{"id" => "f3", "from" => "c", "to" => "b", "in" => true} in arcs and length(arcs) == 2
  end

  test "a store that direct was written over is plain again" do
    rows = ~s({"id":"a","from":"a","to":"a","at":[1,1]}\n{"id":"b","from":"b","to":"b","at":[5,1]}\n) <>
      ~s({"id":"f1","from":"f1","to":"f1","label":"go","color":"grey","derived":true,"at":[3,2]}\n) <>
      ~s({"id":"a_f1","from":"a","to":"f1","dash":true}\n{"id":"f1_b","from":"f1","to":"b","dash":true}\n)
    File.write!(Model.nodes_path(), rows)
    model = Model.load()
    assert ids(model.nodes) == ["a", "b"]
    assert model.cfg["arcs"] == [%{"id" => "f1", "from" => "a", "to" => "b", "label" => "go", "dash" => true}]
    assert Model.view(model) == "direct"
    assert File.read!(Model.nodes_path() <> ".old") == rows
    assert Model.load() == model
  end

  test "moves are logged, from the map and from the table, each with its view" do
    move = &%{"on" => "node.move", "id" => &1, "at" => &2}
    {model, true} = Model.apply(Model.load(), move.("acc", [2.0, 2.0]))
    {model, true} = Model.apply(model, move.("acc", [2, 2]))
    # a table edit; a place typed badly is no move
    edit = fn n ->
      case n["id"] do
        "b" -> %{n | "at" => [0, 5]}
        "place" -> %{n | "at" => "oops"}
        _ -> n
      end
    end

    model = Model.put_rows(model, Enum.map(Model.rows(model), edit))
    # a node the window had placed: its origin comes with the event
    {model, true} = Model.apply(direct(model), Map.merge(move.("f1", [3, 3]), %{"from" => [2.5, 1], "by" => %{"row" => "f1", "column" => "node", "by" => [0.5, 2], "at" => [3, 3]}}))
    {model, true} = Model.apply(model, move.("acc", [4, 4]))

    moves = fn model ->
      for m <- Model.map_message(model, 1)["def"]["activity"], do: {m["id"], m["from"], m["to"]}
    end

    own = [{"acc", [1, 1], [2.0, 2.0]}, {"b", [1, 5], [0, 5]}, {"acc", [2, 2], [4, 4]}]
    assert moves.(model) == List.insert_at(own, 2, {"f1", [2.5, 1], [3, 3]})
    assert moves.(Model.set_view(model, "map")) == own

    save(model)
    Model.write_activity(model)
    assert Model.load().activity == model.activity
  end

  test "a place retyped in the table is read as a place" do
    rows = ~s({"id":"a","at":"[2, 3]"}\n{"id":"b","at":"oops"}\n{"id":"c","at":[1,1]}\n)
    assert Enum.map(Model.parse_nodes(rows), & &1["at"]) == [[2, 3], "oops", [1, 1]]
  end

  test "the dictionary offers what fits the cell's column" do
    model = Model.load()
    File.write!(Path.join(Model.data_dir(), "dict.json"), ~s({"lists":{"x":[{"word":"Invoice","note":"a bill"}]}}))
    words = fn id, column ->
      def_ = FlagHub.Dictionary.definition(model, id, column)
      Enum.map(def_["candidates"], & &1["word"])
    end

    assert words.("acc", "color") == ["blue", "green", "amber", "grey"]
    assert words.("acc", "label") == ["Invoice", "Account", "Order"]
    # f4 is svc holding ord; svc holds all but itself
    assert words.("f4", "from") == ["acc", "place", "b", "svc"]
    assert words.("f4", "in") == ["true", ""]
    assert words.("acc", "id") == []
    assert FlagHub.Dictionary.definition(model, "nobody", "color") == nil
  end

  test "a node put in another container is there in the view" do
    model = Model.load() |> direct() |> Model.set_cell("f4", "from", "b")
    assert Enum.find(Model.shown(model).nodes, &(&1["id"] == "ord"))["within"] == "b"
    # a container that is not there is no error, and a second, or a ring, an arrow
    assert Model.shown(Model.set_cell(model, "f4", "from", "gone")).view == "direct"
    say = &Model.set_cell(elem(Model.add_arc(&1, &2, &3), 0), "f5", "in", "true")
    plain = Model.set_view(model, "map")
    for {p, c} <- [{"svc", "ord"}, {"ord", "b"}] do
      {nodes, arcs} = Model.held(say.(plain, p, c))
      assert for(n <- nodes, n["within"], do: {n["id"], n["within"]}) == [{"ord", "b"}]
      assert {"f5", p, c} in for(a <- arcs, do: {a["id"], a["from"], a["to"]})
    end
  end

  test "rows are written with their columns in one order" do
    row = %{"zeta" => 1, "in" => true, "at" => [1, 2], "id" => "a", "color" => "blue"}
    raw = Model.nodes_to_raw([row])
    assert raw == ~s({"id":"a","color":"blue","at":[1,2],"in":true,"zeta":1}\n)
    assert Model.parse_nodes(raw) == [row]
  end

  test "every row is an arrow, and a node the one from itself to itself" do
    raw = Model.load() |> save() |> Model.rows() |> Model.nodes_to_raw()
    rows = Model.parse_nodes(raw)
    assert Enum.all?(rows, &(is_binary(&1["from"]) and is_binary(&1["to"])))
    assert for(%{"id" => i, "from" => i, "to" => i} <- rows, do: i) == ["acc", "place", "b", "ord", "svc"]
    assert for(r <- rows, r["from"] != r["to"], do: {r["id"], r["from"], r["to"]}) == [{"f1", "acc", "place"}, {"f2", "place", "ord"}, {"f3", "b", "place"}, {"f4", "svc", "ord"}]
    # an arrow to its own node is no node
    back = Model.take_rows(Model.load(), rows ++ [%{"id" => "f5", "from" => "b", "to" => "b"}])
    assert length(back.nodes) == 5 and length(back.cfg["arcs"]) == 5
  end

  test "a store with its arcs in the config is taken over once, the former files kept" do
    old = ~s({"id":"a","at":[1,1]}\n{"id":"f1","color":"blue"}\n)
    File.write!(Model.nodes_path(), old)
    cfg = ~s({"name":"m","lattice":"grid","cell":[64,64],"arcs":[{"from":"a","to":"f1","dash":true},{"from":"a","to":"gone"}]})
    File.write!(Model.map_path(), cfg)

    model = Model.load()
    assert model.cfg["arcs"] == [%{"id" => "f2", "from" => "a", "to" => "f1", "dash" => true}]
    assert File.read!(Model.nodes_path() <> ".old") == old and File.read!(Model.map_path() <> ".old") == cfg
    refute File.read!(Model.map_path()) =~ "arcs"
    assert Model.load() == model
    # no arrow left is not an old store
    save(put_in(model.cfg["arcs"], []))
    assert Model.load().cfg["arcs"] == []
  end

  test "what the table leaves out is completed" do
    rows = Model.rows(Model.load())
    blank = %{"label" => nil, "color" => nil, "at" => nil, "dash" => nil}
    # a new node, a new arrow, an arrow with one end so far, a renamed node
    renamed = Enum.map(rows, &if(&1["id"] == "svc", do: %{&1 | "id" => "shop"}, else: &1))
    typed = [%{"id" => "n1", "from" => nil, "to" => nil}, Map.merge(blank, %{"id" => nil, "from" => "b", "to" => "n1"}), %{"id" => "f7", "from" => "b", "to" => nil}]
    model = Model.put_rows(Model.load(), renamed ++ typed)

    assert for(n <- model.nodes, do: n["id"]) == ["acc", "place", "b", "ord", "shop", "n1"]
    assert Enum.find(elem(Model.held(model), 0), &(&1["id"] == "ord"))["within"] == "shop"
    assert %{"id" => "f8", "from" => "b", "to" => "n1"} in model.cfg["arcs"]
    shown = Model.map_message(model, 1)["def"]["arcs"]
    assert for(a <- shown, do: a["id"]) == ["f1", "f2", "f3", "f8"]

    # another end typed over a node's own: it stays a node
    odd = Enum.map(rows, &if(&1["id"] == "acc", do: %{&1 | "from" => "b"}, else: &1))
    assert Model.put_rows(Model.load(), odd) == Model.load()

    # a renamed node takes its arrows along
    renamed = Enum.map(rows, &if(&1["id"] == "place", do: %{&1 | "id" => "buy"}, else: &1))
    arcs = Model.put_rows(Model.load(), renamed).cfg["arcs"]
    assert for(a <- arcs, do: {a["from"], a["to"]}) == [{"acc", "buy"}, {"buy", "ord"}, {"b", "buy"}, {"svc", "ord"}]
  end

  test "an arrow's cells are edited like a node's" do
    model = Model.load() |> Model.set_cell("f2", "label", "makes") |> Model.set_cell("f1", "dash", "true")
    assert Enum.find(Model.map_message(model, 1)["def"]["arcs"], &(&1["id"] == "f1"))["dash"] == true
    ends = FlagHub.Dictionary.definition(model, "f2", "to")
    assert ends["value"] == "ord" and length(ends["candidates"]) == 5
    assert FlagHub.Dictionary.definition(model, "acc", "to")["candidates"] == []

    shown = Model.shown(direct(Model.set_cell(model, "f2", "color", "amber")))
    assert %{"label" => "makes", "color" => "amber"} = Enum.find(shown.arcs, &(&1["id"] == "f2"))
  end

  test "each row has a name of its own, whatever the table holds" do
    model = Model.load()
    rows = Model.rows(model)
    put = fn id, more -> for r <- rows, do: if(r["id"] == id, do: Map.merge(r, more), else: r) end

    # an id emptied: a node keeps its name, an arrow gets the next number, once
    assert %{Model.put_rows(model, put.("ord", %{"id" => nil})) | activity: []} == model
    now = Model.put_rows(model, put.("f1", %{"id" => ""}))
    assert ids(now.cfg["arcs"]) == ["f5", "f2", "f3", "f4"] and now.cfg["last"]["f"] == 5
    assert {_, "f6"} = Model.add_arc(now, "acc", "b")

    # one name for two rows: the node keeps it, then the first
    two = rows ++ [%{"id" => "f1"}, %{"id" => "f2", "from" => "b", "to" => "acc"}, %{"id" => "acc", "from" => "acc", "to" => "acc"}, %{"id" => nil}, %{"id" => 7}]
    now = Model.put_rows(model, two)
    assert ids(now.nodes) == ["acc", "place", "b", "ord", "svc", "f1", "n1", "n2", "7"]
    assert ids(now.cfg["arcs"]) == ["f5", "f2", "f3", "f4", "f6"]
    assert now.cfg["last"] == %{"n" => 2, "f" => 6}
    assert {:error, ["f1", "n1", "n2", "7"], []} = Model.sort(now)

    # a store that has two is mended when read, the file as it was kept
    raw = Model.nodes_to_raw(rows ++ [%{"id" => "f1", "from" => "f1", "to" => "f1"}])
    File.write!(Model.nodes_path(), raw)
    for p <- [Model.plain_path(), Model.direct_path()], do: File.rm(p)
    assert ids(Model.load().cfg["arcs"]) == ["f5", "f2", "f3", "f4"]
    assert File.read!(Model.nodes_path() <> ".old") == raw
    assert Model.load() == Model.load()
  end

  test "deleting the rows resets the arcs too" do
    fresh = Model.load()
    model = direct(fresh)
    {model, true} = Model.apply(model, %{"on" => "node.move", "id" => "acc", "at" => [9, 9]})
    save(model)
    Model.write_activity(model)
    File.rm!(Model.nodes_path())
    assert Model.load() == fresh
  end
end
