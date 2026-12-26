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

  test "a directed map and its lattice survive a reload" do
    {:ok, model} = Model.run_direct(Model.load())
    model = save(put_in(model.cfg["lattice"], "concentric"))
    assert Enum.any?(model.nodes, & &1["derived"])
    assert Model.load() == model
  end

  test "direct is idempotent and keeps edited rows" do
    {:ok, once} = Model.run_direct(Model.load())
    edit = &if(&1["id"] == "acc_place", do: Map.merge(&1, %{"color" => "red", "at" => [2, 2]}), else: &1)
    edited = %{once | nodes: Enum.map(once.nodes, edit)}
    assert Model.run_direct(edited) == {:ok, edited}
  end

  test "a dashed arc stays dashed through direct" do
    {:ok, once} = Model.run_direct(Model.load())
    dashed = for %{"dash" => true} = a <- once.cfg["arcs"], do: {a["from"], a["to"]}
    assert Enum.sort(dashed) == [{"place", "place_ord"}, {"place_ord", "ord"}]

    # a second relation into `ord` puts a merge behind place_ord: still dashed
    more = update_in(once.cfg["arcs"], &(&1 ++ [%{"from" => "acc", "to" => "ord", "head" => false}]))
    {:ok, again} = Model.run_direct(more)
    look = Map.new(again.cfg["arcs"], &{{&1["from"], &1["to"]}, {&1["dash"], &1["head"]}})
    assert look[{"place_ord", "ord_merge"}] == {true, true}
    assert look[{"acc_ord", "ord_merge"}] == {nil, false}
    assert look[{"ord_merge", "ord"}] == {nil, nil}
  end

  test "moves are logged, from the map and from the table, and survive a reload" do
    {:ok, model} = Model.run_direct(Model.load())
    move = &%{"on" => "node.move", "id" => &1, "at" => &2}
    {model, true} = Model.apply(model, move.("acc", [2.0, 2.0]))
    {model, true} = Model.apply(model, move.("acc", [2, 2]))
    # a node the window had placed: its origin comes with the event
    {model, true} = Model.apply(model, Map.put(move.("acc_place", [3, 3]), "from", [2.5, 1]))
    # a table edit; a place typed badly is no move
    edit = fn n ->
      case n["id"] do
        "b" -> %{n | "at" => [0, 5]}
        "place" -> %{n | "at" => "oops"}
        _ -> n
      end
    end

    model = Model.put_nodes(model, Enum.map(model.nodes, edit))

    assert Enum.map(model.activity, &{&1["id"], &1["from"], &1["to"]}) == [
             {"acc", [1, 1], [2.0, 2.0]},
             {"acc_place", [2.5, 1], [3, 3]},
             {"b", [1, 5], [0, 5]}
           ]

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
    assert words.("acc", "within") == ["", "place", "b", "ord", "svc"]
    # not itself, nor what it holds
    assert words.("svc", "within") == ["", "acc", "place", "b"]
    assert words.("acc", "id") == []
    assert FlagHub.Dictionary.definition(model, "nobody", "color") == nil
  end

  test "a new container takes the containment arc along, so direct stays the same" do
    {:ok, model} = Model.run_direct(Model.load())
    model = Model.set_cell(model, "ord", "within", "b")
    pairs = Enum.map(model.cfg["arcs"], &{&1["from"], &1["to"]})
    assert {"b", "ord"} in pairs and {"svc", "ord"} not in pairs

    {:ok, again} = Model.run_direct(model)
    assert Enum.sort(Enum.map(again.nodes, & &1["id"])) == Enum.sort(Enum.map(model.nodes, & &1["id"]))

    out = Model.set_cell(model, "ord", "within", "")
    refute Enum.any?(out.cfg["arcs"], &(&1["from"] == "b" and &1["to"] == "ord"))
  end

  test "rows are written with their columns in one order" do
    row = %{"zeta" => 1, "within" => "b", "at" => [1, 2], "id" => "a", "color" => "blue"}
    raw = Model.nodes_to_raw([row])
    assert raw == ~s({"id":"a","color":"blue","at":[1,2],"within":"b","zeta":1}\n)
    assert Model.parse_nodes(raw) == [row]
  end

  test "deleting the rows resets the arcs too" do
    fresh = Model.load()
    {:ok, model} = Model.run_direct(fresh)
    {model, true} = Model.apply(model, %{"on" => "node.move", "id" => "acc", "at" => [9, 9]})
    save(model)
    Model.write_activity(model)
    File.rm!(Model.nodes_path())
    assert Model.load() == fresh
  end
end
