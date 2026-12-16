defmodule Dstar.Router do
  @moduledoc """
  Router macros for Dstar pages and components.

      # In your Phoenix router:
      import Dstar.Router

      scope "/", MyAppWeb do
        pipe_through :browser

        dstar "/counter", CounterPage
        dstar_components "/ds", [DetailDrawer, DatePicker]
      end

  `dstar/2` expands to plain Phoenix routes — the route is the *code*
  allowlist, not an authorization check:

      GET   /counter                 -> Dstar.Page.Plug page    (mount + render)
      POST  /counter                 -> Dstar.Page.Plug stream  (authorize + handle_connect + loop)
      POST  /counter/_event/:event   -> Dstar.Page.Plug event   (authorize + handle_event)

  All three go through the surrounding `pipe_through`. Use the pipeline
  for session-wide authentication. `mount/2` authorizes only the GET;
  page-local `authorize/2` is the pre-SSE seam for event and stream
  POSTs. See `Dstar.Page`.

  `_event` is a reserved path segment under page paths.

  Page and component events are POST-only: these macros register no other
  method for them, and `event/2` in `Dstar.Page.Helpers` and
  `Dstar.Component` always emits `@post`. For GET, PUT, PATCH or DELETE,
  define the route yourself and build the expression with `Dstar.Actions`.

  `dstar_components/2` expands to one POST route on `Dstar.Plugs.Dispatch`
  with the given module allowlist. That allowlist selects handler
  modules; the handler must still authorize the current user before
  the first patch or explicit `Dstar.start/1` to return a normal 401/403.

  An event that no `handle_event/3` clause matches is not a crash on either
  kind of route: one warning is logged and nothing is re-raised. A page has
  already answered 200, so its response ends empty; a component has sent
  nothing, so it answers a plain-text 404. A module without `handle_event/3`
  answers its event route with that 404. See `Dstar.Page` and
  `Dstar.Plugs.Dispatch`.
  """

  @doc """
  Wires a `Dstar.Page` module: GET render, POST stream, POST events.

  Inside an aliased `scope`, the page module is scope-expanded like a
  controller or live view — `dstar "/counter", CounterPage` inside
  `scope "/", MyAppWeb` resolves to `MyAppWeb.CounterPage`.
  """
  defmacro dstar(path, page) do
    quote bind_quoted: [path: path, page: page] do
      # Scope-expand the page (like `live/4` does for live views), and
      # exempt the dispatcher plug from scope aliasing (alias: false) so
      # routes inside `scope "/", MyAppWeb` don't target MyAppWeb.Dstar.Page.Plug.
      page = Phoenix.Router.scoped_alias(__MODULE__, page)
      get(path, Dstar.Page.Plug, {:page, page}, alias: false)
      post(path, Dstar.Page.Plug, {:stream, page}, alias: false)
      post(Dstar.Router.__event_path__(path), Dstar.Page.Plug, {:event, page}, alias: false)
    end
  end

  @doc """
  Wires `Dstar.Component` modules (or any `handle_event/3` handler
  modules) onto a single dispatch route under `base`.

  Component modules are scope-expanded like controllers.
  """
  defmacro dstar_components(base, modules) do
    quote bind_quoted: [base: base, modules: modules] do
      modules = Enum.map(modules, &Phoenix.Router.scoped_alias(__MODULE__, &1))

      post(Dstar.Router.__dispatch_path__(base), Dstar.Plugs.Dispatch, [modules: modules],
        alias: false
      )
    end
  end

  @doc false
  def __event_path__(path), do: String.trim_trailing(path, "/") <> "/_event/:event"

  @doc false
  def __dispatch_path__(base), do: String.trim_trailing(base, "/") <> "/:module/:event"
end
