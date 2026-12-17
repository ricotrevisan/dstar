defmodule Dstar.Component do
  @moduledoc """
  Shared UI + its event handlers in one module — for drawers, pickers,
  and other components used across many pages.

      defmodule MyAppWeb.DetailDrawer do
        use Dstar.Component

        def drawer(assigns) do
          ~H\"\"\"
          <div id="detail-drawer">
            <input data-on:change={event("change_title:\#{@item.id}")} />
          </div>
          \"\"\"
        end

        def handle_event(conn, "change_title:" <> id, signals) do
          # The module allowlist only selects this handler. Authorize
          # the record before the first patch commits a 200 SSE response.
          case Items.fetch_for_user(conn.assigns.current_user, id) do
            {:ok, item} ->
              {:ok, _} = Items.update_title(item, signals["title"])
              patch_signals(conn, %{saved: true})

            :error ->
              conn
              |> Plug.Conn.send_resp(403, "Forbidden")
              |> Plug.Conn.halt()
          end
        end
      end

  Pages embed the UI as plain function components and need no
  `handle_event` clauses for it — events route to this module via
  `Dstar.Plugs.Dispatch` (wire it with `Dstar.Router.dstar_components/2`).

  Unlike `Dstar.Page`, `event/2` here targets the component's dispatch
  URL: `<base>/<encoded-module>/<event>`. The base defaults to `/ds` and
  is read client-side from `<body data-ds-base="...">`, so it must match
  the base you give `dstar_components/2`. The value must be a trusted local
  absolute application path beginning with one `/`; protocol-relative values,
  dot segments, backslashes, queries, fragments, and controls are rejected in
  the browser; percent escapes must decode successfully.
  Two common setups:

      # Router: dstar_components "/ds", [...]   (the default — no layout
      # attribute needed)

      # Custom base and/or app path prefix — declare it once in the root
      # layout, including the dispatch segment:
      #   Router: scope "/:workspace_slug" do dstar_components "/ds", [...] end
      <body data-ds-base={workspace_path(@current_scope.workspace.slug) <> "/ds"}>

  An event that no `handle_event/3` clause matches does not raise. It answers
  a plain-text 404 and logs one warning with the component and the event
  name, as a component without `handle_event/3` answers every event with that
  404. See `Dstar.Plugs.Dispatch`.

  Colocation only: no server-side component state, no lifecycle. State
  lives in signals, the DOM, and the database.

  `use Dstar.Component` takes no options. Passing one raises `ArgumentError`
  when the component compiles.
  """

  defmacro __using__(opts) do
    Dstar.Options.reject_unknown!(opts, "use Dstar.Component", [])

    quote do
      unquote(Dstar.Page.Imports.quoted(__MODULE__))
      import Dstar.Page.Helpers, only: [patch: 3, patch: 4]

      @doc """
      Builds a Datastar action expression targeting this component's dispatch URL.

      Event and module values are percent-encoded as one route segment.

      Component events are POST-only. `Dstar.Router.dstar_components/2`
      registers one POST route, so this always emits `@post` and raises
      `ArgumentError` when given a `:verb` other than `:post`. For another
      HTTP method, define the route in your router and build the expression
      with `Dstar.Actions` (`Dstar.get/2`, `Dstar.delete/2` and so on).

      ## Options

      - `:opts` — raw, trusted JavaScript for developer-authored action
        options; never interpolate request or stored data into it.
      - `:verb` — only `:post`, which is also the default. Any other value
        raises, as described above.

      Any other option raises `ArgumentError`.
      """
      @spec event(String.t(), [{:opts, String.t()} | {:verb, :post}]) :: String.t()
      def event(name, opts \\ []) when is_binary(name) and is_list(opts) do
        Dstar.Component.build_event(__MODULE__, name, opts)
      end
    end
  end

  @doc false
  def build_event(module, name, opts)
      when is_atom(module) and is_binary(name) and is_list(opts) do
    encoded = Dstar.Actions.encode_module(module)

    # The dispatch base comes from <body data-ds-base="...">, defaulting to
    # "/ds". It must match the base given to `dstar_components/2` — keeping
    # it client-side means one layout attribute covers app path prefixes too.
    Dstar.Actions.build_event_action(
      :component_base,
      [encoded, name],
      opts,
      "#{inspect(module)}.event/2"
    )
  end
end
