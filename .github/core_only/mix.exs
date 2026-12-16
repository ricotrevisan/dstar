defmodule CoreOnly.MixProject do
  use Mix.Project

  # Not part of the Hex package. CI's `core-only` job runs `mix test` here to
  # prove the functional core works in a plain Plug app: Dstar plus Plug and
  # Jason, with no Phoenix or LiveView to fall back on. CI sets PLUG_VERSION
  # and JASON_VERSION to test the oldest versions Dstar's mix.exs allows.
  def project do
    [
      app: :core_only,
      version: "0.0.0",
      elixir: "~> 1.16",
      deps: [
        {:dstar, path: "../.."},
        {:plug, System.get_env("PLUG_VERSION", "~> 1.14")},
        {:jason, System.get_env("JASON_VERSION", "~> 1.4")}
      ]
    ]
  end
end
