defmodule FlagHub.Server do
  @moduledoc """
  The hub: a Unix-socket server (newline-delimited JSON, docs/ui.md pane
  contract) that owns the one map model and keeps the connected panes in step.

  - on a pane's connect it sends the current map `def`;
  - on a `node.move` it updates the model, writes the rows, and broadcasts a
    fresh `def` to every pane (the map's own echo is harmless);
  - it watches the node file; an external change (a VisiData save) is reloaded
    and broadcast too. The hub tells its own writes from outside ones by the raw
    text it last knows, so there is no loop.
  """
  use GenServer
  require Logger

  @poll_ms 400

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(_) do
    path = socket_path()
    File.rm(path)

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
        model = FlagHub.Model.load()
        raw = FlagHub.Model.read_nodes_raw()
        :timer.send_interval(@poll_ms, :poll)
        {:ok, %{lsock: lsock, path: path, model: model, raw: raw, panes: [], rev: 1}}

      {:error, reason} ->
        {:stop, {:listen_failed, path, reason}}
    end
  end

  @impl true
  def terminate(_reason, %{path: path}), do: File.rm(path)

  # --- panes & the model ----------------------------------------------------

  @impl true
  def handle_cast({:connect, sock}, st) do
    :gen_tcp.send(sock, line(st.model, st.rev))
    {:noreply, %{st | panes: [sock | st.panes]}}
  end

  @impl true
  def handle_cast({:disconnect, sock}, st) do
    {:noreply, %{st | panes: List.delete(st.panes, sock)}}
  end

  @impl true
  def handle_cast({:event, %{"on" => "run", "verb" => "direct"}}, st) do
    case FlagHub.Model.run_direct(st.model) do
      {:ok, model} ->
        FlagHub.Model.write_map(model)
        raw = FlagHub.Model.write_nodes(model)
        rev = st.rev + 1
        broadcast(st.panes, model, rev)
        Logger.info("flag-hub: run direct -> #{length(model.nodes)} nodes, broadcast (rev #{rev})")
        {:noreply, %{st | model: model, raw: raw, rev: rev}}

      {:error, out} ->
        Logger.warning("flag-hub: direct failed: #{out}")
        {:noreply, st}
    end
  end

  @impl true
  def handle_cast({:event, %{"on" => "run", "verb" => "guide", "args" => %{"lattice" => l}}}, st)
      when is_binary(l) do
    model = %{st.model | cfg: Map.put(st.model.cfg, "lattice", l)}
    FlagHub.Model.write_map(model)
    rev = st.rev + 1
    broadcast(st.panes, model, rev)
    Logger.info("flag-hub: guide -> #{l} (rev #{rev})")
    {:noreply, %{st | model: model, rev: rev}}
  end

  @impl true
  def handle_cast({:event, event}, st) do
    case FlagHub.Model.apply(st.model, event) do
      {model, true} ->
        save_activity(st.model, model)
        raw = FlagHub.Model.write_nodes(model)
        rev = st.rev + 1
        broadcast(st.panes, model, rev)
        Logger.info("flag-hub: #{event["on"]} #{event["id"]} -> wrote rows, broadcast (rev #{rev})")
        {:noreply, %{st | model: model, raw: raw, rev: rev}}

      {_model, false} ->
        Logger.info("flag-hub: event #{inspect(event)}")
        {:noreply, st}
    end
  end

  # watch the node file: react to outside writes (a VisiData save), not our own
  @impl true
  def handle_info(:poll, st) do
    current = FlagHub.Model.read_nodes_raw()

    with true <- current != "" and current != st.raw,
         {:ok, nodes} <- FlagHub.Model.safe_parse(current) do
      model = FlagHub.Model.put_nodes(st.model, nodes)
      save_activity(st.model, model)
      rev = st.rev + 1
      broadcast(st.panes, model, rev)
      Logger.info("flag-hub: node file changed outside -> broadcast (rev #{rev})")
      {:noreply, %{st | model: model, raw: current, rev: rev}}
    else
      _ -> {:noreply, st}
    end
  end

  defp save_activity(%{activity: same}, %{activity: same}), do: :ok
  defp save_activity(_old, model), do: FlagHub.Model.write_activity(model)

  defp broadcast(panes, model, rev) do
    msg = line(model, rev)
    Enum.each(panes, fn sock -> :gen_tcp.send(sock, msg) end)
  end

  defp line(model, rev), do: JSON.encode!(FlagHub.Model.map_message(model, rev)) <> "\n"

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
        GenServer.cast(__MODULE__, {:disconnect, sock})

      {:error, reason} ->
        Logger.warning("flag-hub: recv error #{inspect(reason)}")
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
    do: System.get_env("FLAGMAN_HUB") || Path.join(System.tmp_dir!(), "flagman.sock")
end
