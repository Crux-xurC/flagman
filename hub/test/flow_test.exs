defmodule FlagHub.FlowTest do
  # Needs `flow` (haskell_svgs) on PATH, or in FLAGMAN_FLOW. The hub's own processes, on a
  # store and a socket of the test's. The example: acc -> place -> ord, b -> place; svc holds ord.
  use ExUnit.Case
  alias FlagHub.{Model, Uses}

  @keys ["XDG_DATA_HOME", "FLAGMAN_NODES", "FLAGMAN_MAP", "FLAGMAN_HUB", "FLAGMAN_FLOW"]
  @map %{"acc" => [1, 1], "place" => [4, 1], "b" => [1, 5], "ord" => [7, 5]}
  @flow %{"acc" => [0, 0], "b" => [1, 0], "place" => [0, 1], "ord" => [0, 2]}

  setup do
    dir = Path.join(System.tmp_dir!(), "flagman-flow-#{System.pid()}-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    old = Map.new(@keys, &{&1, System.get_env(&1)})
    System.put_env(%{"XDG_DATA_HOME" => dir, "FLAGMAN_NODES" => nil, "FLAGMAN_MAP" => nil, "FLAGMAN_HUB" => Path.join(dir, "s")})

    on_exit(fn ->
      System.put_env(old)
      File.rm_rf!(dir)
    end)

    %{dir: dir}
  end

  defp hub(dir) do
    for m <- [FlagHub.Recipe, FlagHub.Flow, FlagHub.Activity, FlagHub.Server], do: start_supervised!(m)
    {:ok, s} = :gen_tcp.connect({:local, Path.join(dir, "s")}, 0, [:binary, packet: :line, active: false, buffer: 1_000_000], 1000)
    s
  end

  defp say(s, event), do: :gen_tcp.send(s, JSON.encode!(event) <> "\n")
  defp run(s, verb, args \\ %{}), do: say(s, %{"pane" => "button", "on" => "run", "verb" => verb, "args" => args})
  defp view(s, v), do: run(s, "view", %{"view" => v})
  defp answer(s, id, n), do: say(s, %{"pane" => "palette", "on" => "answer", "id" => id, "number" => n})

  defp hear(s, fits) do
    {:ok, line} = :gen_tcp.recv(s, 0, 5000)
    msg = JSON.decode!(line)
    if fits.(msg), do: msg, else: hear(s, fits)
  end

  defp shown(s, view), do: hear(s, &(&1["pane"] == "map" and &1["def"]["view"] == view))["def"]
  defp told(s), do: hear(s, &(&1["on"] == "said"))["text"]
  defp asked(s), do: hear(s, &(&1["pane"] == "palette" and is_map(&1["ask"])))["ask"]
  defp places(def_), do: for(n <- def_["nodes"], n["at"], into: %{}, do: {n["id"], Enum.map(n["at"], fn v -> if v == trunc(v), do: trunc(v), else: v end)})
  defp of_map(places), do: Map.take(places, Map.keys(@map))
  # (when the hub answers this, what was asked before is done)
  defp done(s) do
    say(s, %{"pane" => "map", "on" => "select", "id" => "acc"})
    hear(s, &(&1["pane"] == "table" and &1["on"] == "select" and &1["id"] == "acc"))
  end

  defp file(view), do: Map.new(Model.read_rows(File.read!(Model.view_path(view))), &{&1["id"], &1})

  test "a use says anew what it stands on says; two beside each other do not" do
    assert Uses.view("flow") == "flow" and Uses.view("flow+color") == "color+flow" and Uses.view("flow+text") == "text+flow"
    assert Uses.view("text+uid") == nil and Uses.view("map+flow") == "flow"
    assert Uses.below_flow("flow") == "map" and Uses.below_flow("color+flow") == "color" and Uses.below_flow("color+direct+flow") == "color+direct"
    assert Uses.rows?("flow") and Uses.shown("flow") == %{"at_" => "node", "rank_" => "node", "lane_" => "node"}
  end

  test "the arrows give the places, and the map's stay", %{dir: dir} do
    s = hub(dir)
    assert of_map(places(shown(s, "color"))) == @map
    view(s, "color+flow")
    def_ = shown(s, "color+flow")
    # (a container has none: it is drawn round what it holds)
    assert places(def_) == @flow and def_["activity"] == []
    assert Enum.find(def_["nodes"], &(&1["id"] == "acc"))["color"] == "blue"
    done(s)
    assert %{"rank_" => 2, "lane_" => lane, "at_" => [_, _], "at" => [7, 5], "lane" => nil} = file("color+flow")["ord"]
    assert lane == 0 and file("color+flow")["svc"]["at_"] == nil

    # let go of elsewhere: only how far across it is, is kept
    say(s, %{"pane" => "map", "on" => "node.move", "id" => "place", "at" => [3.5, 9], "from" => [0, 1], "by" => nil})
    assert places(shown(s, "color+flow")) == Map.put(@flow, "place", [3.5, 1])
    done(s)
    assert %{"lane" => 3.5, "at" => [4, 1]} = file("flow")["place"]
    # what is drawn in `flow` is not said of the others
    assert file("map")["place"]["at_"] == nil

    # all nodes placed at once: not here
    run(s, "place", %{"at" => %{"acc" => [30, 30]}})
    assert told(s) =~ "the arrows give the places"
    view(s, "color")
    assert of_map(places(shown(s, "color"))) == @map
    view(s, "flow")
    assert places(shown(s, "flow"))["place"] == [3.5, 1]
  end

  test "a kind hidden and shown, wholes marked, a second container told of", %{dir: dir} do
    s = hub(dir)
    assert shown(s, "color")["hidden"] == %{}
    run(s, "hide", %{"text" => "iso"})
    assert told(s) =~ "say which kind of arrow: contain"
    run(s, "hide", %{"text" => " contain "})
    assert shown(s, "color")["hidden"] == %{"contain" => 1}
    # `flow` counts as before
    view(s, "flow")
    assert places(shown(s, "flow")) == @flow
    run(s, "show", %{"text" => "iso"})
    assert told(s) =~ "iso is not hidden"
    run(s, "show")
    assert shown(s, "flow")["hidden"] == %{} and told(s) =~ "every kind"
    view(s, "kind")
    run(s, "whole")
    assert told(s) =~ "nothing holds several"

    # typed in the table: b is in svc too
    done(s)
    path = Model.view_path("kind")
    rows = Model.read_rows(File.read!(path))
    File.write!(path, Model.nodes_to_raw(rows ++ [%{"id" => "f9", "from" => "svc", "to" => "b", "kind" => "contain"}]))
    shown(s, "kind")
    run(s, "whole")
    assert told(s) =~ "whole: svc"
    done(s)
    assert file("kind")["svc"]["kind"] == "whole"
    File.write!(path, Model.nodes_to_raw(Model.read_rows(File.read!(path)) ++ [%{"id" => "f10", "from" => "acc", "to" => "ord", "kind" => "contain"}]))
    assert told(s) =~ "f10: ord is in svc; if in acc too, let it be two nodes"

    # one thing written twice has one rank, and what comes after is after both
    done(s)
    File.write!(path, Model.nodes_to_raw(for r <- Model.read_rows(File.read!(path)), r["id"] != "f10", do: if(r["id"] == "f1", do: Map.put(r, "kind", "iso"), else: r)))
    shown(s, "kind")
    view(s, "flow")
    assert %{"b" => [_, 0], "acc" => [_, 1], "place" => [_, 1], "ord" => [_, 2]} = places(def_ = shown(s, "flow"))
    assert Enum.find(def_["arcs"], &(&1["id"] == "f1"))["both"]
  end

  test "a lane typed in the table, a row added, a loop", %{dir: dir} do
    s = hub(dir)
    view(s, "flow")
    shown(s, "flow")
    done(s)
    path = Model.view_path("flow")
    type = fn id, v -> File.write!(path, Model.nodes_to_raw(for r <- Model.read_rows(File.read!(path)), do: if(r["id"] == id, do: Map.put(r, "lane", v), else: r))) end
    type.("ord", "4")
    assert places(shown(s, "flow"))["ord"] == [4, 2]
    done(s)
    # not understood: said, and the map's places are shown until it is
    type.("ord", "far")
    assert of_map(places(shown(s, "flow"))) == @map
    assert told(s) =~ "lane is not understood"
    type.("ord", nil)
    assert places(shown(s, "flow")) == @flow

    say(s, %{"pane" => "map", "on" => "node.add", "at" => [6, 3]})
    assert places(shown(s, "flow"))["n1"] == [6, 0]
    say(s, %{"pane" => "map", "on" => "arc.add", "from" => "ord", "to" => "n1"})
    assert places(shown(s, "flow"))["n1"] == [6, 3]
    say(s, %{"pane" => "map", "on" => "arc.add", "from" => "n1", "to" => "place"})
    loop = places(shown(s, "flow"))
    assert Enum.uniq(for id <- ["place", "ord", "n1"], do: List.last(loop[id])) == [1]
    done(s)
    assert file("map")["n1"]["at"] == nil
  end

  test "back by one number for all: 0 leaves the map, 1 takes the flow's", %{dir: dir} do
    s = hub(dir)
    run(s, "back")
    assert told(s) =~ "this is the map"
    view(s, "color+flow")
    run(s, "back", %{"text" => "0"})
    assert of_map(places(shown(s, "color"))) == @map
    assert told(s) =~ "back at color: the map's places are as they were"
    view(s, "color+flow")
    run(s, "back", %{"text" => "x"})
    assert told(s) =~ "a number from 0 to 9"
    run(s, "back", %{"text" => "7"})
    assert told(s) =~ "one of 0 1"
    run(s, "back", %{"text" => "1"})
    assert of_map(places(shown(s, "color"))) == @flow
    assert told(s) =~ "places taken from `flow`: 4"
    # twice is once, and then there is nothing to ask
    view(s, "flow")
    assert places(shown(s, "flow")) == @flow
    run(s, "back")
    assert told(s) =~ "back at map: the map's places are as they were"
    run(s, "tree")
    assert Enum.find(shown(s, "tree")["nodes"], &(&1["id"] == "flow"))["color"] == "green"
  end

  test "back, asked piece by piece; left, nothing is changed", %{dir: dir} do
    File.mkdir_p!(Path.join(dir, "flagman"))
    File.write!(FlagHub.Flow.choices_path(), ~s({"2": {"say": "to the right", "towards": "right"}}))
    s = hub(dir)
    view(s, "color+flow")
    run(s, "back")
    ask = asked(s)
    assert ask["id"] == "acc" and ask["text"] =~ "acc: off by" and ask["text"] =~ "4 left"
    assert ask["choices"]["2"] == "to the right" and map_size(ask["choices"]) == 3
    answer(s, "acc", "1")
    assert %{"id" => "place"} = asked(s)
    answer(s, "place", nil)
    assert hear(s, &(&1["pane"] == "palette" and is_map_key(&1, "ask")))["ask"] == nil
    assert told(s) =~ "nothing was changed"

    # from the beginning again: what was answered then is gone
    run(s, "back")
    assert %{"id" => "acc"} = asked(s)
    answer(s, "acc", "8")
    assert %{"id" => "acc"} = asked(s)
    answer(s, "acc", "1")
    answer(s, "place", "")
    answer(s, "b", "0")
    answer(s, "ord", "2")
    back = places(shown(s, "color"))
    assert of_map(back) == Map.merge(@map, %{"acc" => [0, 0], "ord" => [2, 0]})
    assert told(s) =~ "places taken from `flow`: 2"
  end

  test "a question is closed by another thing done; an answer after it does nothing", %{dir: dir} do
    s = hub(dir)
    view(s, "flow")
    run(s, "back")
    asked(s)
    view(s, "color")
    assert hear(s, &(&1["pane"] == "palette" and is_map_key(&1, "ask")))["ask"] == nil
    answer(s, "acc", "1")
    done(s)
    assert Model.load().cfg["view"] == "color"
    assert file("map")["acc"]["at"] == [1, 1]
  end

  test "without the program it is not opened, and a map left in it is shown by its own places", %{dir: dir} do
    s = hub(dir)
    view(s, "color+flow")
    shown(s, "color+flow")
    done(s)
    for id <- [FlagHub.Server, FlagHub.Activity, FlagHub.Flow, FlagHub.Recipe], do: stop_supervised!(id)
    System.put_env("FLAGMAN_FLOW", Path.join(dir, "nothing"))
    s = hub(dir)
    assert of_map(places(shown(s, "color+flow"))) == @map
    assert told(s) =~ "no program `flow`"
    view(s, "color")
    shown(s, "color")
    view(s, "flow")
    assert told(s) =~ "flow: no program `flow`"
  end
end
