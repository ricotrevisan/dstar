defmodule Dstar.Page.Imports do
  @moduledoc false

  # Explicit list: Dstar's URL builders collide with page and component helpers.
  @shared [
    start: 1,
    read_signals: 1,
    patch_signals: 2,
    patch_signals: 3,
    remove_signals: 2,
    remove_signals: 3,
    patch_elements: 3,
    remove_elements: 2,
    remove_elements: 3,
    execute_script: 2,
    execute_script: 3,
    redirect: 2,
    redirect: 3,
    console_log: 2,
    console_log: 3
  ]

  def quoted(caller, extra \\ []) do
    unless Code.ensure_loaded?(Phoenix.Component) do
      raise ArgumentError, """
      `use #{inspect(caller)}` requires the optional dependencies. Add to your deps:

          {:phoenix, "~> 1.7"},
          {:phoenix_live_view, "~> 1.0"}
      """
    end

    quote do
      use Phoenix.Component

      # Override Phoenix's imports so the assign helpers accept conns as well.
      import Phoenix.Component, except: [assign: 2, assign: 3, assign_new: 3, update: 3]
      import Dstar.Page.Assigns
      import Dstar, only: unquote(@shared ++ extra)
    end
  end
end
