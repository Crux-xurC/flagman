defmodule FlagHub.Program do
  @moduledoc """
  A program of haskell_svgs kept running beside the hub (its `Tzp.Tool`): a request a
  line, an answer a line. It belongs to the process that runs it, and is started when it
  is first asked, and again if it ended.
  """
  @wait_ms 5000

  @doc "The program of this name, not started; `FLAGMAN_<NAME>` may say another path."
  def new(name), do: %{name: name, port: nil}

  @doc "Where it is, if it is there."
  def find(name), do: System.find_executable(System.get_env("FLAGMAN_#{String.upcase(name)}") || name)

  @doc "One request: `{:ok, value, program}`, or `{:error, why, program}`."
  def run(%{port: nil} = p, verb, params) do
    case find(p.name) do
      nil -> {:error, "no program `#{p.name}` (haskell_svgs)", p}
      path -> run(%{p | port: Port.open({:spawn_executable, path}, [:binary, :exit_status, line: 65536])}, verb, params)
    end
  end

  def run(%{port: port} = p, verb, params) do
    Port.command(port, JSON.encode!(%{"id" => 1, "verb" => verb, "params" => params}) <> "\n")

    case heard(port, []) do
      {:ok, line} ->
        case JSON.decode(line) do
          {:ok, %{"ok" => true, "value" => value}} -> {:ok, value, p}
          {:ok, %{"error" => why}} -> {:error, why, p}
          _ -> {:error, "`#{p.name}` said something else", closed(p)}
        end

      :error ->
        {:error, "`#{p.name}` did not answer", closed(p)}
    end
  rescue
    _ in ArgumentError -> {:error, "`#{p.name}` ended", %{p | port: nil}}
  end

  defp heard(port, parts) do
    receive do
      {^port, {:data, {:noeol, part}}} -> heard(port, [parts, part])
      {^port, {:data, {:eol, part}}} -> {:ok, IO.iodata_to_binary([parts, part])}
      {^port, {:exit_status, _}} -> :error
    after
      @wait_ms -> :error
    end
  end

  # (a late answer would be taken for the next one's)
  defp closed(p) do
    if Port.info(p.port), do: Port.close(p.port)
    %{p | port: nil}
  end
end
