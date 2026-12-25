defmodule FlagHub.Server do
  @moduledoc """
  The hub: a Unix-socket server (newline-delimited JSON, docs/ui.md pane
  contract) that owns the one map model. On a pane's connect it sends the map
  `def`; on a `node.move` event it updates the model and writes the node rows
  back (the single writer), so VisiData, reading the same file, can follow.
  `select` and other events are logged. The window taking live `def` updates —
  the other direction — is the next slice.
  """
  use GenServer
  require Logger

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
        {:ok, %{lsock: lsock, path: path, model: FlagHub.Model.load(), rev: 1}}

      {:error, reason} ->
        {:stop, {:listen_failed, path, reason}}
    end
  end

  @impl true
  def terminate(_reason, %{path: path}), do: File.rm(path)

  # --- the model, owned here (single writer) --------------------------------

  @impl true
  def handle_call(:map_message, _from, st) do
    {:reply, FlagHub.Model.map_message(st.model, st.rev), st}
  end

  @impl true
  def handle_cast({:event, event}, st) do
    case FlagHub.Model.apply(st.model, event) do
      {model, true} ->
        FlagHub.Model.write_nodes(model)
        rev = st.rev + 1
        Logger.info("flag-hub: #{event["on"]} #{event["id"]} -> wrote rows (rev #{rev})")
        {:noreply, %{st | model: model, rev: rev}}

      {_model, false} ->
        Logger.info("flag-hub: event #{inspect(event)}")
        {:noreply, st}
    end
  end

  # --- the socket -----------------------------------------------------------

  defp accept_loop(lsock) do
    case :gen_tcp.accept(lsock) do
      {:ok, sock} ->
        Logger.info("flag-hub: a pane connected")
        msg = GenServer.call(__MODULE__, :map_message)
        :gen_tcp.send(sock, JSON.encode!(msg) <> "\n")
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

      {:error, reason} ->
        Logger.warning("flag-hub: recv error #{inspect(reason)}")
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
