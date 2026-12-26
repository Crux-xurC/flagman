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
    model
  end

  defp direct(model) do
    {:ok, model} = Model.set_view(model, "direct")
    model
  end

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

  test "a view and its places survive a reload, and the plain map is as it was" do
    plain = Model.load()
    model = save(put_in(direct(plain).cfg["lattice"], "concentric"))
    model = save(Model.place(model, %{"f1" => [2, 2], "acc" => [9, 9]}, %{}))
    assert model.nodes == plain.nodes and model.cfg["arcs"] == plain.cfg["arcs"]
    assert Model.load() == %{model | activity: []}

    shown = Model.shown(model)
    assert ids(shown.nodes) == ["acc", "place", "b", "ord", "svc", "f1", "f2", "f3", "place_merge"]
    assert at(shown.nodes, "f1") == [2, 2] and at(shown.nodes, "acc") == [9, 9]
    # taken back, a node is where the plain map has it
    assert at(Model.shown(Model.place(model, %{"acc" => nil}, %{})).nodes, "acc") == [1, 1]
    {:ok, back} = Model.set_view(model, "map")
    assert Model.shown(back) == Model.shown(plain)
  end

  test "what is added to the plain map is in the view, the rest as it was" do
    before = Model.load() |> direct() |> Model.place(%{"f1" => [2, 2]}, %{})
    rows = Model.rows(before) ++ [%{"id" => "n1"}, %{"id" => "f5", "from" => "ord", "to" => "n1"}]
    later = Model.put_rows(before, rows)
    {was, now} = {Model.shown(before), Model.shown(later)}
    assert was.nodes -- now.nodes == [] and ids(now.nodes -- was.nodes) == ["n1", "f5"]
    assert was.arcs -- now.arcs == [] and ids(now.arcs -- was.arcs) == ["ord_f5", "f5_n1"]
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
    assert Enum.all?(["f1", "f5", "f6"], &(&1 in ids(Model.shown(direct(model)).nodes)))
    assert Model.add_arc(model, "acc", "nobody") == nil
    assert Model.add_arc(direct(model), "acc", "b") == nil
  end

  test "sort closes up the numbers, and what goes by them follows" do
    rows = [
      %{"id" => "n3", "at" => [1, 1]}, %{"id" => "shop"}, %{"id" => "n7", "within" => "shop"}, %{"id" => "f2"},
      %{"id" => "f9", "from" => "f2", "to" => "n7", "label" => "last"}, %{"id" => "go", "from" => "n7", "to" => "n3"},
      %{"id" => "f5", "from" => "n3", "to" => "n7"}, %{"id" => "f4", "from" => "n3", "to" => "f2"}
    ]

    model = Model.load() |> Model.take_rows(rows) |> direct() |> Model.place(%{"f9" => [2, 2], "n7_merge" => [3, 3]}, %{"f9" => [1, 2]})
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
    assert hd(sorted.activity)["id"] == "f5"

    # the view is the same one, renamed, its places with it
    after_ = Model.shown(sorted)
    assert at(after_.nodes, "f5") == [2, 2] and at(after_.nodes, "n2_merge") == [3, 3]
    assert length(after_.nodes) == length(before.nodes) and length(after_.arcs) == length(before.arcs)

    # again, nothing
    assert Model.sort(sorted) == {:ok, sorted, %{}}
    save(sorted)
    assert Model.load() == %{sorted | activity: []}
    assert {_, "n3"} = Model.add_node(elem(Model.set_view(sorted, "map"), 1), [0, 0])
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
    # (made later than map's file: edited with no hub there)
    File.touch!(Model.nodes_path(), System.os_time(:second) - 10)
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
    File.touch!(Model.plain_path(), System.os_time(:second) - 10)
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
    assert Model.view(model) == "direct" and at(Model.shown(model).nodes, "f1") == [3, 2]
    assert File.read!(Model.nodes_path() <> ".old") == rows
    assert Model.load() == model
  end

  test "an arrow's look goes to both arcs by its node, and not past a merge" do
    more = &(&1 ++ [%{"id" => "f9", "from" => "acc", "to" => "ord", "head" => false}])
    arcs = Model.shown(direct(update_in(Model.load().cfg["arcs"], more))).arcs
    look = Map.new(arcs, &{{&1["from"], &1["to"]}, {&1["dash"], &1["head"]}})
    assert look[{"place", "f2"}] == {true, nil} and look[{"f2", "ord_merge"}] == {true, nil}
    assert look[{"f9", "ord_merge"}] == {nil, false}
    assert look[{"ord_merge", "ord"}] == {nil, nil}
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
    {model, true} = Model.apply(direct(model), Map.put(move.("f1", [3, 3]), "from", [2.5, 1]))
    {model, true} = Model.apply(model, move.("acc", [4, 4]))

    moves = fn model ->
      for m <- Model.map_message(model, 1)["def"]["activity"], do: {m["id"], m["from"], m["to"]}
    end

    assert moves.(model) == [{"f1", [2.5, 1], [3, 3]}, {"acc", [2, 2], [4, 4]}]
    {:ok, plain} = Model.set_view(model, "map")
    assert moves.(plain) == [{"acc", [1, 1], [2.0, 2.0]}, {"b", [1, 5], [0, 5]}]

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
    pairs = Enum.map(Model.shown(model).arcs, &{&1["from"], &1["to"]})
    assert {"b", "ord"} in pairs and {"svc", "ord"} not in pairs
    # a container that is not there is no error, and a second, or a ring, an arrow
    assert Model.shown(Model.set_cell(model, "f4", "from", "gone")).view == "direct"
    say = &Model.set_cell(elem(Model.add_arc(&1, &2, &3), 0), "f5", "in", "true")
    {:ok, plain} = Model.set_view(model, "map")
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
    assert {:ok, _} = Model.set_view(model, "direct")

    # another end typed over a node's own: it stays a node
    odd = Enum.map(rows, &if(&1["id"] == "acc", do: %{&1 | "from" => "b"}, else: &1))
    assert Model.put_rows(Model.load(), odd) == Model.load()

    # a renamed node takes its arrows along
    renamed = Enum.map(rows, &if(&1["id"] == "place", do: %{&1 | "id" => "buy"}, else: &1))
    arcs = Model.put_rows(Model.load(), renamed).cfg["arcs"]
    assert for(a <- arcs, do: {a["from"], a["to"]}) == [{"acc", "buy"}, {"buy", "ord"}, {"b", "buy"}, {"svc", "ord"}]
  end

  test "an arrow's cells are edited like a node's, and its text goes to its node" do
    model = Model.load() |> Model.set_cell("f2", "label", "makes") |> Model.set_cell("f1", "dash", "true")
    assert Enum.find(Model.map_message(model, 1)["def"]["arcs"], &(&1["id"] == "f1"))["dash"] == true
    ends = FlagHub.Dictionary.definition(model, "f2", "to")
    assert ends["value"] == "ord" and length(ends["candidates"]) == 5
    assert FlagHub.Dictionary.definition(model, "acc", "to")["candidates"] == []

    shown = Model.shown(direct(Model.set_cell(model, "f2", "color", "amber")))
    assert %{"label" => "makes", "color" => "amber"} = Enum.find(shown.nodes, &(&1["id"] == "f2"))
    refute Enum.any?(shown.arcs, & &1["label"])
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
