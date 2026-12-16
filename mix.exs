defmodule Dstar.MixProject do
  use Mix.Project

  @version "0.4.1"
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
      docs: docs()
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
      {:ex_doc, "~> 0.29", only: :dev, runtime: false}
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
        ~w(lib docs/migrating-from-phoenix-datastar.md docs/stability.md usage-rules.md usage-rules .formatter.exs mix.exs README.md CHANGELOG.md LICENSE)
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
        "docs/stability.md"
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
