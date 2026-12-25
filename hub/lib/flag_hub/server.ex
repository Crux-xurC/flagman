defmodule FlagHub.Server do
  @moduledoc """
  A Unix-socket server the window's panes connect to (newline-delimited JSON,
  docs/ui.md pane contract). On connect it sends the map pane its `def`; it
  reads events back (`node.move`, `select`, a VisiData cell edit). For now the
  events are logged — the write-back loop (the single writer) is the next slice.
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
        {:ok, %{lsock: lsock, path: path}}

      {:error, reason} ->
        {:stop, {:listen_failed, path, reason}}
    end
  end

  @impl true
  def terminate(_reason, %{path: path}), do: File.rm(path)

  defp accept_loop(lsock) do
    case :gen_tcp.accept(lsock) do
      {:ok, sock} ->
        Logger.info("flag-hub: a pane connected")
        line = JSON.encode!(FlagHub.Model.map_message()) <> "\n"
        :gen_tcp.send(sock, line)
        spawn(fn -> serve(sock) end)
        accept_loop(lsock)

      {:error, reason} ->
        Logger.warning("flag-hub: accept error #{inspect(reason)}")
    end
  end

  defp serve(sock) do
    case :gen_tcp.recv(sock, 0) do
      {:ok, line} ->
        line |> String.trim() |> handle_event()
        serve(sock)

      {:error, :closed} ->
        Logger.info("flag-hub: a pane disconnected")

      {:error, reason} ->
        Logger.warning("flag-hub: recv error #{inspect(reason)}")
    end
  end

  defp handle_event(""), do: :ok

  defp handle_event(line) do
    case JSON.decode(line) do
      {:ok, event} -> Logger.info("flag-hub: event #{inspect(event)}")
      _ -> Logger.warning("flag-hub: unreadable event: #{line}")
    end
  end

  defp socket_path,
    do: System.get_env("FLAGMAN_HUB") || Path.join(System.tmp_dir!(), "flagman.sock")
end
