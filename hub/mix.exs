defmodule FlagHub.MixProject do
  use Mix.Project

  # The flagman hub: the single writer of the map model, and the seam between
  # the window's panes (docs/bus.md, docs/structure.md D-pane-view). No deps —
  # Elixir 1.18's built-in JSON and :gen_tcp over a Unix socket are enough.
  def project do
    [
      app: :flag_hub,
      version: "0.1.0",
      elixir: "~> 1.18",
      deps: [],
      # the packaged hub: one file, run by Erlang
      escript: [main_module: FlagHub.CLI, name: "flagman-hub", emu_args: "+fnu -noinput"]
    ]
  end

  def application do
    [
      mod: {FlagHub.Application, []},
      extra_applications: [:logger]
    ]
  end
end
