defmodule FlagHub.ActivityTest do
  # Needs `activity` (haskell_svgs) on PATH. The example: acc -> place -> ord, b -> place; svc holds ord.
  use ExUnit.Case
  alias FlagHub.{Activity, Model}

  @keys ["XDG_DATA_HOME", "FLAGMAN_NODES", "FLAGMAN_MAP", "FLAGMAN_ACTIVITY", "FLAGMAN_HUB"]

  setup do
    dir = Path.join(System.tmp_dir!(), "flagman-activity-#{System.pid()}-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    old = Map.new(@keys, &{&1, System.get_env(&1)})
    System.put_env(%{"XDG_DATA_HOME" => dir, "FLAGMAN_NODES" => nil, "FLAGMAN_MAP" => nil, "FLAGMAN_ACTIVITY" => nil})

    on_exit(fn ->
      System.put_env(old)
      File.rm_rf!(dir)
    end)

    start_supervised!(Activity)
    %{model: Model.load()}
  end

  defp lines, do: for(l <- String.split(File.read!(Model.effects_path()), "\n", trim: true), do: JSON.decode!(l))

  test "a line for each node and arrow that is drawn; made again, what was written stays", %{model: model} do
    # as `map` draws it, what contains is an arrow; in a region it is none, nor when hidden
    assert {:ok, said} = Activity.draft(model)
    assert said =~ "9 lines, 9 new"
    File.rm!(Model.effects_path())
    assert {:ok, said} = Activity.draft(put_in(model.cfg["hidden"], ["contain"]))
    assert said =~ "7 lines, 7 new"
    File.rm!(Model.effects_path())
    model = Model.set_view(model, "contain")
    assert {:ok, said} = Activity.draft(model)
    assert said =~ "8 lines, 8 new, 0 written in: " and said =~ "orders.effects.jsonl"
    assert Enum.sort(for l <- lines(), do: l["id"]) == ~w(acc b f1 f2 f3 ord place svc)
    assert %{"name" => "Account", "when" => "", "effects" => []} = Enum.find(lines(), &(&1["id"] == "acc"))
    assert %{"from" => "acc", "to" => "place"} = Enum.find(lines(), &(&1["id"] == "f1"))

    mine = ~s({"id":"f1",  "from":"acc","to":"place","when":"running:shop/send","effects":[{"type":"stroke","value":"#0cf"}]}\n)
    File.write!(Model.effects_path(), mine)
    assert {:ok, said} = Activity.draft(model)
    assert said =~ "8 lines, 7 new, 1 written in"
    assert String.starts_with?(File.read!(Model.effects_path()), mine)

    # a line half written: said, and the file is as it was
    File.write!(Model.effects_path(), mine <> ~s({"id":"b",))
    assert {:error, why} = Activity.draft(model)
    assert why =~ "the draft, line 2" and File.read!(Model.effects_path()) == mine <> ~s({"id":"b",)
  end

  test "it goes along with other ids, if there is one", %{model: model} do
    assert Activity.renamed(model, %{"x1" => "f1"}) == :ok
    refute File.exists?(Model.effects_path())
    File.write!(Model.effects_path(), ~s({"id":"x1","when":"running:a","effects":[{"type":"travel","path":"x1.line"}]}\n))
    assert {:ok, _} = Activity.renamed(model, %{"x1" => "f1"})
    assert %{"id" => "f1", "from" => "acc", "effects" => [%{"path" => "f1.line"}]} = hd(lines())
  end

  test "`sort` in the window takes the draft along; `activity` says what it did" do
    sock = Path.join(System.get_env("XDG_DATA_HOME"), "s")
    System.put_env("FLAGMAN_HUB", sock)
    for m <- [FlagHub.Recipe, FlagHub.Flow, FlagHub.Server], do: start_supervised!(m)
    {:ok, s} = :gen_tcp.connect({:local, sock}, 0, [:binary, packet: :line, active: false, buffer: 1_000_000], 1000)
    say = &:gen_tcp.send(s, JSON.encode!(&1) <> "\n")
    for x <- 1..3, do: say.(%{"pane" => "map", "on" => "node.add", "at" => [x, 9]})
    say.(%{"pane" => "map", "on" => "arc.add", "from" => "n3", "to" => "n2"})
    say.(%{"pane" => "map", "on" => "row.delete", "ids" => ["n1"]})
    say.(%{"pane" => "button", "on" => "run", "verb" => "activity", "args" => %{}})
    assert told(s, "activity: ") =~ "12 lines, 12 new"
    before = Enum.find(lines(), &(&1["from"] == "n3"))
    write = fn l -> if l["id"] == "n3", do: Map.merge(l, %{"when" => "running:a", "effects" => [%{"type" => "travel", "path" => before["id"] <> ".line"}]}), else: l end
    File.write!(Model.effects_path(), Enum.map_join(lines(), &(JSON.encode!(write.(&1)) <> "\n")))

    say.(%{"pane" => "button", "on" => "run", "verb" => "sort", "args" => %{}})
    assert told(s, "sorted") =~ ~r/sorted, \d+ renamed/
    # (when it answers this, the file is written)
    say.(%{"pane" => "button", "on" => "run", "verb" => "activity", "args" => %{}})
    assert told(s, "activity: ") =~ "12 lines, 0 new, 1 written in"
    # the arrow between the two nodes, by its new id, and the node it comes from
    [arrow] = for l <- lines(), String.starts_with?(l["from"] || "", "n"), do: l
    [mine] = for l <- lines(), l["when"] == "running:a", do: l
    assert mine["id"] == arrow["from"] and mine["id"] != "n3"
    assert [%{"path" => path}] = mine["effects"]
    assert path == arrow["id"] <> ".line"
  end

  defp told(s, starts) do
    {:ok, line} = :gen_tcp.recv(s, 0, 5000)
    msg = JSON.decode!(line)
    if msg["on"] == "said" and String.starts_with?(msg["text"], starts), do: msg["text"], else: told(s, starts)
  end

  test "without the program it is said, and nothing is written", %{model: model} do
    System.put_env("FLAGMAN_ACTIVITY", "/nowhere/activity")
    assert {:error, why} = Activity.draft(model)
    assert why =~ "no program `activity`" and not File.exists?(Model.effects_path())
  end
end
