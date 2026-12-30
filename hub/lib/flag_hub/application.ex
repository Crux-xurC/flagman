defmodule FlagHub.Application do
  @moduledoc """
  The hub's OTP application: start the socket server under a supervisor.
  """
  use Application

  @impl true
  def start(_type, _args) do
    children = [FlagHub.Recipe, FlagHub.Flow, FlagHub.Activity, FlagHub.Server]
    Supervisor.start_link(children, strategy: :one_for_one, name: FlagHub.Supervisor)
  end
end
