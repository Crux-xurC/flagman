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
