defmodule Dstar.MixProject do
  use Mix.Project

  @version "1.0.0-rc.1"
  @source_url "https://github.com/ricotrevisan/dstar"

  def project do
    [
      app: :dstar,
      version: @version,
      elixir: "~> 1.16",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      description:
        "Batteries-included Datastar toolkit for Elixir: SSE primitives, event dispatch, CSRF, and more. For any Plug or Phoenix app.",
      package: package(),
      docs: docs(),
      dialyzer: dialyzer()
    ]
  end

  def application do
    [
      extra_applications: [:logger]
    ]
  end

  defp deps do
    [
      {:plug, "~> 1.14"},
      {:jason, "~> 1.4"},
      {:phoenix, "~> 1.7", optional: true},
      {:phoenix_live_view, "~> 1.0", optional: true},
      {:ex_doc, "~> 0.29", only: :dev, runtime: false},
      {:dialyxir, "~> 1.4", only: :dev, runtime: false}
    ]
  end

  defp dialyzer do
    [
      # Dstar.Test calls ExUnit; the page plug and `mix dstar.https` call Mix.
      # Neither is a runtime dependency, so Dialyzer knows them only when they
      # are named here.
      plt_add_apps: [:ex_unit, :mix],
      # Both PLTs live in the project, so CI caches one directory and nothing
      # is written to MIX_HOME.
      plt_local_path: "_build/plts",
      plt_core_path: "_build/plts"
    ]
  end

  defp package do
    [
      licenses: ["MIT"],
      links: %{
        "GitHub" => @source_url,
        "Demo" => "https://dstar.nocode-to-knowcode.com/",
        "One Billion Beats" => "https://beats.nocode-to-knowcode.com/rooms/42"
      },
      maintainers: ["Rico Trevisan"],
      files:
        ~w(lib docs/migrating-from-phoenix-datastar.md docs/stability.md docs/upgrading-to-1.0.md usage-rules.md usage-rules .formatter.exs mix.exs README.md CHANGELOG.md LICENSE)
    ]
  end

  defp docs do
    [
      main: "readme",
      source_url: @source_url,
      source_ref: "v#{@version}",
      extras: [
        "README.md",
        "CHANGELOG.md",
        "usage-rules/live-collections.md",
        "docs/migrating-from-phoenix-datastar.md",
        "docs/stability.md",
        "docs/upgrading-to-1.0.md"
      ],
      # Removed in 1.0. The changelog entry for 0.0.5 still names them.
      skip_code_autolink_to: [
        "Dstar.remove_signals/3",
        "Dstar.Signals.remove_signals/3",
        "Dstar.Signals.format_remove/2"
      ],
      groups_for_modules: [
        Pages: [
          Dstar.Page,
          Dstar.Component,
          Dstar.Router,
          Dstar.Page.Plug,
          Dstar.Page.Helpers,
          Dstar.Page.Assigns
        ],
        "Functional core": [
          Dstar,
          Dstar.SSE,
          Dstar.Stream,
          Dstar.Signals,
          Dstar.Elements,
          Dstar.Actions,
          Dstar.Scripts
        ],
        Plugs: [Dstar.Plugs.Dispatch, Dstar.Plugs.RenameCsrfParam],
        Testing: [Dstar.Test],
        Utilities: [Dstar.Utility.StreamRegistry]
      ]
    ]
  end
end
