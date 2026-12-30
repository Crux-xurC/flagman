defmodule FlagHub.ModelTest do
  # Needs `undirect` (haskell_svgs) on PATH: nix develop .#hub -c mix test --no-start
  use ExUnit.Case
  alias FlagHub.Model

  setup do
    dir = Path.join(System.tmp_dir!(), "flagman-test-#{System.pid()}-#{System.unique_integer([:positive])}")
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
    for v <- Model.views(model), do: Model.write_view(model, v)
    model
  end

  defp direct(model), do: Model.set_view(model, "direct")

  # what `direct` gave alone, without the example's colours and kinds
  defp shifts(model), do: for({id, own} <- model.given, own = Map.drop(own, ["color", "kind"]), own != %{}, into: %{}, do: {id, own})
  defp colours(model), do: for({id, %{"color" => c}} <- model.given, into: %{}, do: {id, c})

  # the files of the views, and the plain map's, made older
  defp age(but), do: for(p <- [Model.plain_path() | for(v <- FlagHub.Uses.names(), do: Model.view_path(v))] -- [but], do: File.touch!(p, System.os_time(:second) - 10))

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

    rows = Model.view_rows(model, "direct")
    assert Model.ends(rows) == Model.ends(Model.rows(map))
    assert for(r <- rows, do: Map.drop(r, ["kind", "node", "merge"])) == Model.rows(map)
    # an arrow has a node, f4 is containment; two arrive at place alone
    assert for(%{"id" => id, "node" => by} <- rows, do: {id, by}) == [{"f1", [0, 1.5]}, {"f2", nil}, {"f3", nil}]
    assert for(%{"id" => id, "merge" => by} <- rows, do: {id, by}) == [{"place", [1, 0]}]
    assert Model.parse_nodes(Model.read_view("direct")) == rows
    refute Model.read_view("map") =~ ~r/node"|merge/

    # the window is sent those rows
    def_ = Model.map_message(model, 1)["def"]
    assert ids(def_["nodes"]) == ids(map.nodes) and ids(def_["arcs"]) == ["f1", "f2", "f3", "f4"]
    assert Model.shown(Model.set_view(model, "color")) == Model.shown(map)
  end

  test "a place given while direct is shown is the map's" do
    model = Model.place(direct(Model.load()), %{"acc" => [9, 9]}, %{})
    assert at(model.nodes, "acc") == [9, 9]
    assert at(Model.shown(Model.set_view(model, "map")).nodes, "acc") == [9, 9]
  end

  test "the table saved over direct: each column goes to its own" do
    model = direct(Model.load())
    typed = for r <- Model.view_rows(model, "direct") do
      case r["id"] do
        "f1" -> Map.merge(r, %{"node" => [1, 2], "label" => "go"})
        "place" -> Map.merge(r, %{"id" => "buy", "merge" => [0, 3]})
        _ -> Map.put(r, "merge", nil)
      end
    end
    now = Model.put_rows(model, typed, "direct")
    assert colours(now) == Map.new(colours(model), fn {id, c} -> {if(id == "place", do: "buy", else: id), c} end)
    assert shifts(now) == %{"f1" => %{"node" => [1, 2]}, "buy" => %{"merge" => [0, 3]}}
    assert hd(now.cfg["arcs"]) == %{"id" => "f1", "from" => "acc", "to" => "buy", "label" => "go"}

    # and rows of map leave them, whatever else is typed
    again = for r <- Model.rows(now), do: if(r["id"] == "buy", do: %{r | "id" => "shop"}, else: r)
    assert shifts(Model.put_rows(now, again)) == %{"f1" => %{"node" => [1, 2]}, "shop" => %{"merge" => [0, 3]}}

    # with no hub there: the file written last
    save(now)
    File.write!(Model.view_path("direct"), Model.nodes_to_raw(for r <- Model.view_rows(now, "direct"), r["id"] != "f3", do: r))
    age(Model.view_path("direct"))
    later = Model.load()
    assert ids(later.cfg["arcs"]) == ["f1", "f2", "f4"] and later.given == now.given
    refute Model.read_view("map") =~ ~s("f3")
  end

  test "what the window computed is in the table's files, and never read back" do
    model = Model.load()
    drawn = %{"acc" => %{"at_" => [1, 1], "node_at_" => [9, 9], "label" => "no"}, "f1" => %{"node_at_" => [2, 1]}, "place" => %{"at_" => [4, 1], "merge_at_" => [3, 2]}}
    # `map` has `at_` alone; `direct` that and its own
    map = Model.draw(model, drawn)
    Model.write_view(map, "map")
    row = fn raw, id -> raw |> String.split("\n", trim: true) |> Enum.map(&JSON.decode!/1) |> Enum.find(&(&1["id"] == id)) end
    assert %{"at" => [1, 1], "at_" => [1, 1], "label" => "Account"} = acc = row.(Model.read_view("map"), "acc")
    refute Map.has_key?(acc, "node_at_")
    assert %{"at_" => nil} = row.(Model.read_view("map"), "b")
    refute Map.has_key?(row.(Model.read_view("map"), "f1"), "at_")

    direct = Model.draw(direct(model), drawn)
    Model.write_view(direct, "direct")
    assert %{"node" => nil, "node_at_" => [2, 1]} = row.(Model.read_view("direct"), "f1")
    assert %{"merge" => nil, "merge_at_" => [3, 2], "at_" => [4, 1]} = row.(Model.read_view("direct"), "place")
    # f4 is containment, and has none
    refute Map.has_key?(row.(Model.read_view("direct"), "f4"), "node_at_")

    # typed over, it says nothing; a file that has it so is known to be wrong
    typed = String.replace(Model.read_view("map"), ~s("at_":[1,1]), ~s("at_":[7,7]))
    assert Model.parse_nodes(typed) == Model.rows(model)
    assert Model.says?(Model.read_view("map"), Model.table_rows(map, "map"))
    refute Model.says?(typed, Model.table_rows(map, "map"))
    assert Model.load() == model
    assert FlagHub.Dictionary.definition(model, "acc", "at_")["candidates"] == []
    refute JSON.encode!(Model.map_message(direct, 1)) =~ "at_"
  end

  test "a use says what it adds, and stands on what is there" do
    assert for(u <- FlagHub.Uses.chain("direct"), do: u["name"]) == ["map", "kind", "direct"]
    for u <- FlagHub.Uses.chain("direct") do
      assert Enum.all?(Map.keys(u["shown"]), &FlagHub.Uses.computed?/1)
      refute Enum.any?(Map.keys(u["columns"]), &FlagHub.Uses.computed?/1)
      assert Enum.all?(Map.values(u["columns"]) ++ Map.values(u["shown"]), &(&1["for"] in ["node", "arrow", "row", "relation", "merged", "map"]))
    end
  end

  test "colours are a use's, not map's, and come along by id" do
    model = Model.load()
    assert Model.view(model) == "color"
    all = %{"acc" => "blue", "place" => "green", "b" => "grey", "ord" => "blue", "svc" => "grey"}
    assert colours(model) == all
    # `map` has none, in the model, in its file, nor on the screen
    refute Enum.any?(Model.rows(model), &Map.has_key?(&1, "color"))
    refute Model.read_view("map") =~ "color" or Model.read_view("direct") =~ "color"
    refute JSON.encode!(Model.map_message(Model.set_view(model, "map"), 1)["def"]) =~ "blue"
    # its table has the column in every row; cleared, typed, and a node renamed there
    typed = for r <- Model.view_rows(model, "color") do
      assert Map.has_key?(r, "color")
      case r["id"] do
        "acc" -> %{r | "color" => nil}
        "f2" -> %{r | "color" => "amber"}
        "ord" -> %{r | "id" => "order"}
        _ -> r
      end
    end
    now = Model.put_rows(model, typed, "color")
    assert colours(now) == all |> Map.drop(["acc", "ord"]) |> Map.merge(%{"f2" => "amber", "order" => "blue"})
    # the table of `map` does not touch them, but may name one
    rows = for r <- Model.rows(now), r["id"] != "b", do: if(r["id"] == "svc", do: Map.put(r, "color", "green"), else: r)
    later = Model.put_rows(now, rows)
    assert colours(later) == now |> colours() |> Map.delete("b") |> Map.put("svc", "green")
    refute Model.same_columns?(later, rows, "map")
    assert Model.same_columns?(later, Model.view_rows(later, "color"), "color")
    save(later)
    assert Model.load() == %{later | activity: []}
  end

  test "a store that had the colours in map is parted, and looks as it did" do
    old = ~s({"id":"a","from":"a","to":"a","color":"blue","at":[1,1],"A":1}\n{"id":"b","from":"b","to":"b","color":"grey","at":[2,1]}\n) <>
      ~s({"id":"f1","from":"a","to":"b"}\n{"id":"f2","from":"b","to":"b"}\n)
    File.mkdir_p!(Model.data_dir())
    for {view, now} <- [{nil, "color"}, {"map", "color"}, {"direct", "color+direct"}] do
      for f <- File.ls!(Model.data_dir()), do: File.rm!(Path.join(Model.data_dir(), f))
      File.write!(Model.nodes_path(), old)
      File.write!(Model.map_path(), JSON.encode!(Map.reject(%{"name" => "m", "lattice" => "grid", "cell" => [64, 64], "view" => view}, fn {_, v} -> v == nil end)))
      # (its `direct` had them too)
      if view == "direct", do: File.write!(Model.view_path("direct"), String.replace(old, ~s("to":"b"}), ~s("to":"b","node":[0,0]})) |> String.replace(~s("at":[2,1]), ~s("at":[2,1],"merge":[1,0])))
      model = Model.load()
      assert Model.view(model) == now and colours(model) == %{"a" => "blue", "b" => "grey"}
      assert shifts(model) == if(view == "direct", do: %{"b" => %{"merge" => [1, 0]}}, else: %{})
      assert %{"color" => "blue", "A" => 1} = hd(Model.shown(model).nodes)
      refute Model.read_view("map") =~ "color"
      assert Model.read_view("color") =~ ~s("color":"blue") and Model.read_view("map") =~ ~s("A":1)
      assert File.read!(Model.nodes_path() <> ".old") == old
      assert Model.load() == model
      refute File.exists?(Model.nodes_path() <> ".old2")
      # taken once: another view chosen since stays
      save(Model.set_view(model, "map"))
      assert Model.view(Model.load()) == "map"
    end
  end

  test "a column hidden in the table is not emptied" do
    model = Model.put_rows(Model.load(), for(r <- Model.rows(Model.load()), do: Map.put(r, "A", 1)))
    rows = Model.view_rows(model, "color")
    for hidden <- [["color"], ["from"], ["at", "label", "to"], ["A"], ["id"], ["dash", "color"]] do
      saved = for r <- rows, do: Map.drop(r, hidden)
      assert %{Model.put_rows(model, saved, "color") | activity: []} == model
      # and the table gets it back
      refute Model.same_columns?(model, saved, "color")
    end
    assert Model.same_columns?(model, rows, "color")
    # emptied, or renamed by the person, it goes
    assert colours(Model.put_rows(model, for(r <- rows, do: Map.put(r, "color", nil)), "color")) == %{}
    named = Model.put_rows(model, for(r <- rows, do: r |> Map.delete("A") |> Map.put("price", 1)), "color")
    assert %{"price" => 1} = a = hd(named.nodes)
    refute Map.has_key?(a, "A")
    # an edit beside a hidden column, a row deleted and one added
    saved = for r <- tl(rows), do: r |> Map.delete("color") |> Map.put("label", "x")
    now = Model.put_rows(model, saved ++ [%{"id" => "n1", "from" => "n1", "to" => "n1", "label" => nil, "at" => nil, "A" => nil}], "color")
    assert colours(now) == Map.delete(colours(model), "acc") and "n1" in ids(now.nodes) and hd(now.nodes)["label"] == "x"
  end

  test "a name is kept by the row's id and is in no other view" do
    model = save(Model.set_view(Model.load(), "name"))
    assert "row.delete" in Model.map_message(model, 1)["can"]
    rows = Model.view_rows(model, "name")
    assert Enum.all?(rows, &(&1["name"] == nil and is_map_key(&1, "name")))

    # a node's and an arrow's; the same name twice is no matter
    given = %{"acc" => "口座", "f1" => "口座", "place" => 7}
    named = save(Model.put_rows(model, for(r <- rows, do: Map.put(r, "name", given[r["id"]])), "name"))
    assert named.given == Map.merge(model.given, Map.new(given, fn {id, n} -> {id, Map.put(model.given[id] || %{}, "name", n)} end))
    assert Model.load() == named
    for v <- ["map", "color", "direct"], do: assert(Model.view_rows(named, v) == Model.view_rows(model, v))

    # no other use reads it, and an edit in another leaves it
    for v <- ["map", "color", "direct", "color+direct"], do: assert(Model.shown(Model.set_view(named, v)) == Model.shown(Model.set_view(model, v)))
    assert Model.put_rows(named, Model.view_rows(named, "color"), "color").given == named.given
    assert {gone, _} = Model.delete(named, ["acc"])
    refute is_map_key(gone.given, "acc")
    assert %{"candidates" => words} = FlagHub.Dictionary.definition(named, "f1", "name")
    assert "口座" in for(w <- words, do: w["word"])
  end

  test "text has the names, and the sizes that the window says" do
    model = Model.set_view(Model.load(), "text")
    assert FlagHub.Uses.view("name+text") == "text" and FlagHub.Uses.view("color+text") == "text+color"
    assert FlagHub.Uses.shown("text") == %{"at_" => "node", "size_" => "node"}
    model = Model.put_rows(model, for(r <- Model.view_rows(model, "text"), do: if(r["id"] == "acc", do: Map.put(r, "name", "口座"), else: r)), "text")
    assert model.given["acc"]["name"] == "口座"
    model = save(Model.draw(model, %{"acc" => %{"size_" => [47, 22], "other" => 1}}))
    assert Model.read_view("text") =~ ~s("name":"口座") and Model.read_view("text") =~ ~s("size_":[47,22])
    refute Model.read_view("name") =~ "size_"
    # a size is not read back as a value of its own
    assert Model.load() == %{model | drawn: %{}}
    assert "row.delete" in Model.map_message(model, 1)["can"]
  end

  test "uid has the names and is computed, and does not go with text" do
    model = Model.set_view(Model.load(), "uid")
    assert FlagHub.Uses.view("name+uid") == "uid" and FlagHub.Uses.view("text+uid") == nil
    assert FlagHub.Uses.shown("uid") == %{"at_" => "node", "uid_" => "node"}
    model = Model.put_rows(model, for(r <- Model.view_rows(model, "uid"), do: if(r["id"] == "acc", do: Map.put(r, "name", "口座の番号"), else: r)), "uid")
    model = save(Model.draw(model, %{"acc" => %{"uid_" => "acc 口座の"}}))
    assert Model.read_view("uid") =~ ~s("uid_":"acc 口座の") and Model.read_view("text") =~ "口座の番号"
    refute Model.read_view("name") =~ "uid_"
    assert Model.load() == %{model | drawn: %{}}
    assert "row.delete" in Model.map_message(model, 1)["can"]
  end

  test "icon stands on uid and has a picture's name for each node" do
    assert FlagHub.Uses.view("uid+icon") == "icon" and FlagHub.Uses.view("color + icon") == "icon+color"
    assert FlagHub.Uses.view("icon+text") == nil
    model = Model.set_view(Model.load(), "icon")
    save(Model.set_cell(model, "acc", "icon", "user"))
    assert Model.read_view("icon") =~ ~s("icon":"user")
    refute Model.read_view("uid") =~ "user"
    assert Model.load().given["acc"]["icon"] == "user"
  end

  test "a view of two uses is one file with the columns of both, on the same map" do
    assert for(t <- ["direct+color", " color + direct", "map+color+direct"], do: FlagHub.Uses.view(t)) == List.duplicate("color+direct", 3)
    assert for(t <- ["map", "map+color", "gone", "color+gone", "", nil], do: FlagHub.Uses.view(t)) == ["map", "color", nil, nil, nil, nil]
    assert for(u <- FlagHub.Uses.chain("color+direct"), do: u["name"]) == ["map", "color", "kind", "direct"]
    assert Enum.filter(["map", "color", "direct", "color+direct"], &FlagHub.Uses.rows?/1) == ["map", "color"]
    assert for(t <- ["color+name", "map+name"], do: FlagHub.Uses.view(t)) == ["name+color", "name"]

    one = Model.load()
    refute "color+direct" in Model.views(one)
    model = save(shift(Model.set_view(one, "color+direct"), "f1", {"f1", "node"}, [0, 1]))
    assert Model.views(model) == ["map", "kind", "name", "text", "uid", "icon", "color", "contain", "direct", "flow", "color+direct"]
    assert %{"color+direct" => path} = Model.map_message(model, 1)["files"]
    assert String.ends_with?(path, "orders.color+direct.jsonl") and "row.delete" not in Model.map_message(model, 1)["can"]
    # what each has alone, joined by id
    [map, _kind, _name, _text, _uid, _icon, color, _contain, direct, _flow, both] = for v <- Model.views(model), do: Model.view_rows(model, v)
    assert both == for({c, d} <- Enum.zip(color, direct), do: Map.merge(c, d))
    assert map == for(r <- both, do: Map.drop(r, ["color", "kind", "node", "merge"]))
    shown = Model.shown(model)
    assert %{"color" => "green", "merge" => nil} = Enum.find(shown.nodes, &(&1["id"] == "place"))
    assert %{"node" => [0, 1]} = hd(shown.arcs)

    # typed there, each goes to its own use; read again when it is the last one written
    typed = for r <- both, do: if(r["id"] == "place", do: Map.merge(r, %{"color" => "amber", "merge" => [2, 0]}), else: r)
    File.write!(path, Model.nodes_to_raw(typed))
    age(nil)
    now = Model.load()
    assert now.given["place"] == %{"color" => "amber", "merge" => [2, 0]}
    assert now == %{Model.put_rows(model, typed, "color+direct") | activity: []}
    assert Model.read_view("color") =~ "amber" and Model.read_view("direct") =~ ~s("merge":[2,0])
    # left, its file is no more looked at
    save(Model.set_view(now, "map"))
    File.write!(path, Model.nodes_to_raw([]))
    assert colours(Model.load())["place"] == "amber"
  end

  test "deleting a node takes its arrows, an arrow itself alone" do
    model = shift(Model.load(), "f1", {"f1", "node"}, [1, 1])
    {less, gone} = Model.delete(model, ["place"])
    assert gone == ["place", "f1", "f2", "f3"]
    assert ids(less.nodes) == ["acc", "b", "ord", "svc"] and ids(less.cfg["arcs"]) == ["f4"] and shifts(less) == %{}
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
    assert back.given == model.given
    assert Model.delete(direct(model), ["f2"]) == nil
  end

  test "what is added to the map is in direct, the rest as it was" do
    before = Model.load() |> direct() |> shift("f1", {"f1", "node"}, [2, 2])
    rows = Model.rows(before) ++ [%{"id" => "n1"}, %{"id" => "f5", "from" => "ord", "to" => "n1"}]
    later = Model.put_rows(before, rows)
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
    assert sorted.given == %{"f4" => %{"kind" => "contain"}, "f5" => %{"node" => [2, 2]}, "n2" => %{"merge" => [3, 3]}}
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
    assert {:ok, _, %{}} = Model.sort(Model.set_cell(held, id, "kind", "contain"))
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
    age(Model.plain_path())
    later = Model.load()
    assert ids(later.nodes) == ["account", "place", "b", "ord", "svc", "n1"]
    assert hd(later.nodes) == %{hd(model.nodes) | "id" => "account"}
    assert List.last(later.nodes) == %{"id" => "n1"}
    assert ids(later.cfg["arcs"]) == ["f1", "f2", "f4"] and hd(later.cfg["arcs"])["from"] == "account"
    # both files say so now
    assert Model.ends(Model.parse_nodes(Model.read_view("map"))) == Model.ends(Model.parse_nodes(Model.read_plain_raw()))
    assert Model.load() == later

    # the table saved with no hub there: its rows are the person's too
    File.write!(Model.nodes_path(), Model.nodes_to_raw(Enum.reject(Model.rows(later), &(&1["id"] == "n1"))))
    age(Model.nodes_path())
    assert "n1" not in ids(Model.load().nodes)
    refute Model.read_plain_raw() =~ "n1"
  end

  test "containment said in a column becomes an arrow, the former file kept" do
    old = ~s({"id":"a","from":"a","to":"a","label":"A"}\n{"id":"b","from":"b","to":"b","within":"a"}\n{"id":"f2","from":"b","to":"b"}\n)
    File.write!(Model.nodes_path(), old)
    model = Model.load()
    assert model.cfg["arcs"] == [%{"id" => "f2", "from" => "b", "to" => "b"}, %{"id" => "f3", "from" => "a", "to" => "b"}]
    assert model.given == %{"f3" => %{"kind" => "contain"}}
    refute Model.read_view("map") =~ "within"
    assert File.read!(Model.nodes_path() <> ".old") == old
    assert Model.load() == model
    # typed in the table: the one arrow there is changes
    typed = for r <- Model.rows(model), do: if(r["id"] == "b", do: Map.put(r, "within", "c"), else: r)
    now = Model.put_rows(model, typed ++ [%{"id" => "c"}])
    assert %{"id" => "f3", "from" => "c", "to" => "b"} in now.cfg["arcs"] and length(now.cfg["arcs"]) == 2
    assert now.given == model.given
  end

  test "a store that direct was written over is plain again" do
    rows = ~s({"id":"a","from":"a","to":"a","at":[1,1]}\n{"id":"b","from":"b","to":"b","at":[5,1]}\n) <>
      ~s({"id":"f1","from":"f1","to":"f1","label":"go","color":"grey","derived":true,"at":[3,2]}\n) <>
      ~s({"id":"a_f1","from":"a","to":"f1","dash":true}\n{"id":"f1_b","from":"f1","to":"b","dash":true}\n)
    File.write!(Model.nodes_path(), rows)
    model = Model.load()
    assert ids(model.nodes) == ["a", "b"]
    assert model.cfg["arcs"] == [%{"id" => "f1", "from" => "a", "to" => "b", "label" => "go", "dash" => true}]
    assert Model.view(model) == "color+direct"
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
    # a log under its former name is taken over
    former = String.replace_suffix(Model.moves_path(), ".moves.json", ".activity.json")
    File.rename!(Model.moves_path(), former)
    assert Model.load().activity == model.activity
    assert File.exists?(Model.moves_path()) and not File.exists?(former)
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
    assert words.("f1", "from") == ["acc", "place", "b", "ord", "svc"]
    # what an arrow may stand for, and a node
    assert words.("f4", "kind") == ["contain", "iso", ""] and words.("svc", "kind") == ["whole", ""]
    own = Model.set_cell(model, "f1", "kind", "calls")
    assert ["contain", "iso", "", "calls"] == for(c <- FlagHub.Dictionary.definition(own, "f2", "kind")["candidates"], do: c["word"])
    assert words.("acc", "id") == []
    # the pictures that were imported, by name
    assert words.("acc", "icon") == []
    File.mkdir_p!(Path.join(Model.data_dir(), "icons"))
    for f <- ["user.svg", "図.svg", ".new-1", "a.txt"], do: File.write!(Path.join([Model.data_dir(), "icons", f]), "")
    assert words.("acc", "icon") == ["", "user", "図"] and words.("f1", "icon") == []
    assert FlagHub.Dictionary.definition(model, "nobody", "color") == nil
  end

  test "a few icons are at hand, and one that is picked pushes the last of them out" do
    model = Model.load()
    dir = Path.join(Model.data_dir(), "icons")
    File.mkdir_p!(dir)
    first = ~w(file folder database terminal user box shield network code braces git-branch search settings globe lock play)
    for n <- first ++ ["zebra", "ant"], do: File.write!(Path.join(dir, n <> ".svg"), "")
    at_hand = fn ->
      d = FlagHub.Dictionary.definition(model, "acc", "icon")
      {["" | few], rest} = d["candidates"] |> Enum.map(& &1["word"]) |> Enum.split(d["few"])
      assert length(few ++ rest) == 18 and FlagHub.Dictionary.definition(model, "acc", "color")["few"] == nil
      few
    end

    assert at_hand.() == first
    FlagHub.Dictionary.picked("icon", "zebra")
    assert at_hand.() == ["zebra" | Enum.drop(first, -1)]
    FlagHub.Dictionary.picked("icon", "user")
    assert Enum.take(at_hand.(), 3) == ["user", "zebra", "file"] and length(at_hand.()) == 16
    FlagHub.Dictionary.picked("icon", "")
    FlagHub.Dictionary.picked("color", "blue")
    assert hd(at_hand.()) == "user"
    # what is no longer there is not offered, and a broken list is as none
    File.rm!(Path.join(dir, "zebra.svg"))
    refute "zebra" in for(c <- FlagHub.Dictionary.definition(model, "acc", "icon")["candidates"], do: c["word"])
    File.write!(Path.join(dir, "zebra.svg"), "")
    File.write!(Path.join(Model.data_dir(), "icons.few.json"), "{")
    assert at_hand.() == first
  end

  test "a node put in another container is there in the view" do
    model = Model.load() |> Model.set_view("contain+direct") |> Model.set_cell("f4", "from", "b")
    assert Enum.find(Model.shown(model).nodes, &(&1["id"] == "ord"))["within"] == "b"
    # a container that is not there is no error, and a second, or a ring, an arrow
    assert Model.shown(Model.set_cell(model, "f4", "from", "gone")).view == "contain+direct"
    say = &Model.set_cell(elem(Model.add_arc(&1, &2, &3), 0), "f5", "kind", "contain")
    plain = Model.set_view(model, "map")
    for {p, c} <- [{"svc", "ord"}, {"ord", "b"}] do
      {nodes, arcs} = Model.held(say.(plain, p, c))
      assert for(n <- nodes, n["within"], do: {n["id"], n["within"]}) == [{"ord", "b"}]
      assert {"f5", p, c} in for(a <- arcs, do: {a["id"], a["from"], a["to"]})
    end
  end

  test "what holds others is a node with arrows, and a region where `contain` is shown" do
    model = Model.load()
    of = fn view -> Model.shown(Model.set_view(model, view)) end
    assert Enum.all?(of.("map").nodes, &(&1["within"] == nil)) and ids(of.("map").arcs) == ["f1", "f2", "f3", "f4"]
    for v <- ["contain", "color+contain", "contain+flow"] do
      assert for(n <- of.(v).nodes, n["within"], do: {n["id"], n["within"]}) == [{"ord", "svc"}], v
      assert ids(of.(v).arcs) == ["f1", "f2", "f3"], v
    end
    # it is said in no file of `map` or the plain one, and stays by the id
    save(model)
    refute Model.read_view("map") =~ "contain" or Model.read_plain_raw() =~ "contain"
    assert Model.load().given["f4"] == %{"kind" => "contain"}
    # typed on an arrow that has no id yet, it is kept
    typed = Model.put_rows(model, Model.view_rows(model, "kind") ++ [%{"id" => nil, "from" => "svc", "to" => "b", "kind" => "contain"}], "kind")
    assert typed.given["f5"] == %{"kind" => "contain"}
  end

  test "a second container is told of: it follows from the first, or the node is to be two" do
    model = Model.load()
    put = fn m, from, to -> with {m, id} <- Model.add_arc(m, from, to), do: Model.set_cell(m, id, "kind", "contain") end
    assert Model.doubled(model) == []
    assert [{"f5", two}] = Model.doubled(put.(model, "b", "ord"))
    assert two =~ "ord is in svc; if in b too, let it be two nodes"
    assert [{"f6", one}] = model |> put.("b", "svc") |> put.("b", "ord") |> Model.doubled()
    assert one == "ord is in b already, by svc"
    assert [{"f5", ring}] = Model.doubled(put.(model, "ord", "svc"))
    assert ring == "svc would be in itself"
  end

  test "a kind that is hidden is not drawn, and changes nothing else" do
    model = Model.load()
    hide = fn m, kinds -> put_in(m.cfg["hidden"], kinds) end
    hidden = fn m -> for(r <- Model.shown(m).nodes ++ Model.shown(m).arcs, r["hidden"], do: r["id"]) end
    dark = hide.(model, ["contain"])
    # the container has no other arrow
    assert hidden.(dark) == ["svc", "f4"] and Model.map_message(dark, 1)["def"]["hidden"] == %{"contain" => 1}
    assert Model.map_message(model, 1)["def"]["hidden"] == %{}
    assert Model.view_rows(dark, "map") == Model.view_rows(model, "map")
    # marked, it stays in sight; so it does with an arrow of its own
    assert hidden.(Model.set_cell(dark, "svc", "kind", "whole")) == ["f4"]
    assert hidden.(elem(Model.add_arc(dark, "svc", "b"), 0)) == ["f4"]
    # what it holds stays, with an arrow or without
    assert hidden.(elem(Model.delete(dark, ["f2"]), 0)) == ["svc", "f4"]
    # a region is no arrow
    assert hidden.(Model.set_view(dark, "contain")) == []
    # kept with the map, and not with what is saved of it
    save(dark)
    assert Model.load().cfg["hidden"] == ["contain"] and Model.state(dark) == Model.state(model)
  end

  test "an iso is one arrow with two heads, and in direct no node" do
    model = Model.load() |> Model.set_cell("f3", "kind", "iso") |> direct()
    assert %{"both" => true, "kind" => "iso"} = Enum.find(Model.shown(model).arcs, &(&1["id"] == "f3"))
    rows = Model.view_rows(model, "direct")
    assert for(%{"id" => id, "node" => nil} <- rows, do: id) == ["f1", "f2"]
    # of two that arrived at place one is left
    refute Enum.any?(rows, &is_map_key(&1, "merge"))
  end

  test "what holds several and has no kind is to be marked" do
    model = Model.load()
    assert Model.unmarked(model) == []
    {two, id} = Model.add_arc(model, "svc", "b")
    two = Model.set_cell(two, id, "kind", "contain")
    assert Model.unmarked(two) == ["svc"] and Model.unmarked(Model.set_cell(two, "svc", "kind", "whole")) == []
  end

  test "rows are written with their columns in one order" do
    row = %{"zeta" => 1, "kind" => "whole", "at" => [1, 2], "id" => "a", "color" => "blue"}
    raw = Model.nodes_to_raw([row])
    assert raw == ~s({"id":"a","kind":"whole","color":"blue","at":[1,2],"zeta":1}\n)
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
    assert for(a <- shown, do: a["id"]) == ["f1", "f2", "f3", "f4", "f8"]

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

    shown = Model.shown(Model.set_view(Model.set_cell(model, "f2", "color", "amber"), "direct+color"))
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
    for p <- [Model.plain_path(), Model.view_path("direct")], do: File.rm(p)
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
    # and it is another map, with no recipe
    again = Model.load()
    assert again.cfg["map_id"] =~ ~r/^[a-z2-9]{4}$/ and again.cfg["map_id"] != fresh.cfg["map_id"]
    assert put_in(again.cfg["map_id"], fresh.cfg["map_id"]) == fresh
  end
end
