defmodule Dstar.Page do
  @moduledoc """
  One module per page: render, event handlers, stream callbacks, and
  colocated function components.

      defmodule MyAppWeb.CounterPage do
        use Dstar.Page

        def mount(conn, _params), do: assign(conn, count: 0)

        def render(assigns) do
          ~H\"\"\"
          <div data-signals:count={@count}>
            <button data-on:click={event("increment")}>+1</button>
          </div>
          \"\"\"
        end

        def handle_event(conn, "increment", signals) do
          patch_signals(conn, %{count: (signals["count"] || 0) + 1})
        end
      end

  Route it with `Dstar.Router.dstar/2`:

      import Dstar.Router
      dstar "/counter", MyAppWeb.CounterPage

  All requests are driven by `Dstar.Page.Plug` — pages contain no
  control flow, only callbacks. Conn in, conn out.

  ## Authorization

  `dstar/2` registers three independent routes. Session-wide
  authentication belongs in the surrounding router pipeline — it already
  covers GET, event POST, stream POST, and `dstar_components/2`.

  `mount/2` runs only on the GET. Putting a tenant or ownership check
  there does not protect a direct `POST /path/_event/:event` or
  `POST /path`. Those skip `mount/2` and would otherwise start SSE
  (status 200, `text/event-stream`) before `handle_event/3` or
  `handle_connect/2` can return a normal 401/403.

  Use the optional `authorize/2` callback for page-local checks. It runs
  after signals are read and **before** `Dstar.SSE.start/1` /
  `start_stream/2`. Halt or send a response to reject; return the conn
  to continue. Assigns and private data you set are visible to later
  callbacks.

  Route and component-module allowlists select *code*. They do not
  authorize the current user to touch a particular record. Interpolating
  an id into the event name (`"change_title:" <> id`) is fine; the
  handler or `authorize/2` must still prove the user may touch `id`.

  ## Stream deduplication

  Define `stream_key/1` to opt a Page stream into
  `Dstar.Utility.StreamRegistry`. The coordinator atomically claims
  `{stream_key, tabId}` before SSE and `handle_connect/2`. A valid keyed claim
  failure returns a normal halted 503 and neither callback nor loop runs;
  missing/invalid `tabId` intentionally starts unkeyed.

  Takeovers carry an ownership generation. The loop ignores stale generations
  left in a reused keep-alive process and synchronously releases the exact
  current generation before `handle_disconnect/1`, closing the stale
  release-versus-kill race.

  ## Callbacks a page does not define

  `dstar/2` registers the event and stream routes for every page, whether or
  not the page defines their callbacks.

  - A page without `handle_event/3` answers `POST /path/_event/:event` with a
    plain-text 404, and a page without `handle_connect/2` answers
    `POST /path` the same way. Neither reads signals, runs `authorize/2` or
    starts SSE.
  - An event that no `handle_event/3` clause matches gets an empty SSE
    response, because the 200 is already sent when the clause is looked up.
    One warning is logged with the page and the event name. A clause that
    also pattern-matches the conn or the signals in its head misses the same
    way when they do not match. To answer unknown events yourself, add a
    catch-all clause.

  `Dstar.Component` and `Dstar.Plugs.Dispatch` handlers follow the same rule.
  They have sent nothing when the clause is looked up, so their unmatched
  event answers a plain-text 404 instead of an empty 200.

  ## Crashes

  A raise in `handle_event/3`, `handle_connect/2` or `handle_info/2` is
  logged and re-raised, including a `FunctionClauseError` raised inside a
  clause that matched. On a stream, the library first releases the
  `stream_key/1` claim and calls `handle_disconnect/1`. For development only,
  `config :dstar, debug_errors: true` also sends the exception message and
  stack trace to the browser console. It relays only while the app runs under
  Mix with `Mix.env()` equal to `:dev`; `debug_errors: :force` relays
  everywhere. See `Dstar.Page.Plug` for what is sent and when.

  ## When the client goes away

  A write that fails because the client has gone, for example after
  Datastar cancelled the request, is not a crash. The callback stops at that
  write, so the code after it does not run, and nothing is logged above
  debug level. On a stream, the claim is released and `handle_disconnect/1`
  runs once. See `Dstar.Page.Plug` for the details.

  ## Options

  - `:idle_check` — ms between connection liveness checks in the stream
    loop (default `30_000`).
  - `:max_signal_bytes` — maximum raw signal JSON size for event and stream
    requests (default `1_000_000`). Configure `Plug.Parsers` to the same or
    a smaller limit when it reads bodies before the page plug.

  Any other option to `use Dstar.Page` raises `ArgumentError` when the page
  compiles.
  """

  @doc "GET: load data and assign what `render/1` needs. Optional."
  @callback mount(Plug.Conn.t(), params :: map()) :: Plug.Conn.t()

  @doc """
  The full-page HEEx template. Required.

  As in any function component, it may call `assign/3`, `assign_new/3` and
  `update/3` on its assigns.
  """
  @callback render(assigns :: map()) :: Phoenix.LiveView.Rendered.t()

  @doc """
  Pre-SSE gate for event and stream POSTs. Optional.

  Invoked after query params and signals are safely read, and before
  `Dstar.SSE.start/1` or `Dstar.start_stream/2`. The second
  argument is `{:event, event}` or `{:stream, params}`.

  Same skip rule as `mount/2`: if the returned conn is halted or has
  already staged/sent a response (`state != :unset`), the plug returns
  it as a normal HTTP response and does not start SSE, call
  `handle_event/3` / `handle_connect/2`, or register a `stream_key/1`.

      def authorize(conn, {:event, "export"}) do
        if admin?(conn) do
          conn
        else
          conn
          |> Plug.Conn.send_resp(403, "Forbidden")
          |> Plug.Conn.halt()
        end
      end

      def authorize(conn, {:event, _event}), do: conn

      def authorize(conn, {:stream, _params}) do
        if conn.assigns[:current_user] do
          conn
        else
          conn
          |> Plug.Conn.send_resp(401, "Unauthorized")
          |> Plug.Conn.halt()
        end
      end

  Session-wide authentication still belongs in the router pipeline.
  This callback is for page/resource checks and preconditions. Signals
  are already parsed and cached in `body_params`; read them with
  `Dstar.Signals.read/1` if a check needs the payload. Invalid input was
  already returned as a normal 400/413 response.

  Does not run on GET — that is `mount/2`.
  """
  @callback authorize(
              Plug.Conn.t(),
              {:event, event :: String.t()} | {:stream, params :: map()}
            ) :: Plug.Conn.t()

  @doc """
  Handles a Datastar event POST. SSE is already started. Optional.

  Without it, the page's event route answers 404. An event that matches no
  clause ends the response empty and logs a warning (see "Callbacks a page
  does not define" above).
  """
  @callback handle_event(Plug.Conn.t(), event :: String.t(), signals :: map()) :: Plug.Conn.t()

  @doc """
  Stream open: subscribe to topics, assign loop state. Optional —
  defining it enables `POST /path` streaming.
  """
  @callback handle_connect(Plug.Conn.t(), params :: map()) :: Plug.Conn.t()

  @doc "Handles one message from the library-owned receive loop. Optional."
  @callback handle_info(msg :: term(), Plug.Conn.t()) :: Plug.Conn.t() | {:halt, Plug.Conn.t()}

  @doc """
  If defined, the stream atomically claims `{result, tabId}` through
  `Dstar.start_stream/2` before `handle_connect/2`. Optional.

  Scope the key to the authenticated user or session (for example,
  `conn.assigns.current_user.id` or `{user.id, workspace.id}`) so one user
  cannot collide with or replace another user's stream.

  A valid keyed claim failure returns a halted non-SSE 503 and skips the
  connect callback/loop. Missing or invalid `tabId` is the intentional unkeyed
  fallback.
  """
  @callback stream_key(Plug.Conn.t()) :: term()

  @doc """
  Stream close: release what `handle_connect/2` acquired — unsubscribe,
  untrack presence, drop caches. Optional.

  Runs once on every way out of the stream that the process survives: a
  `{:halt, conn}` from `handle_info/2`, a dead client (found by the idle
  probe or by a write that fails), a takeover by a newer stream for the same
  `stream_key/1`, a server shutdown (see `Dstar.Stream`), or a raise in
  `handle_connect/2` or `handle_info/2`. After
  a failed write it gets the conn that write was given. The library
  synchronously releases the exact claim generation before invoking this
  callback; this callback is for app-owned state.

  After a raise it gets the conn the failing callback was given, and the
  exception is re-raised once it returns. So when `handle_connect/2` raised,
  nothing it assigned is there: read with `conn.assigns[:key]` and clean up
  only what was acquired.

  The client is usually gone by this point, so treat the conn as
  write-only-on-a-best-effort basis. A crash here is logged and swallowed —
  teardown continues either way. A write here that fails because the client
  has gone is logged at debug level only. The return value is ignored.

  > #### Best-effort, not guaranteed {: .warning}
  >
  > This runs when the *loop* ends, which requires the process to survive
  > long enough to notice. A takeover or a server shutdown that kills the
  > process outright skips it: only Thousand Island (so Bandit HTTP/1.1) connection processes trap
  > exits, whereas Bandit's HTTP/2 stream processes and Cowboy request
  > processes do not, and the registry's escalation kill is untrappable by
  > design.
  >
  > Anything cleaned up by process monitors — `Phoenix.PubSub`
  > subscriptions, `Phoenix.Presence`, the registry entry itself — is
  > released regardless. Reserve this callback for state that is *not*
  > monitor-backed (external caches, rows in another system), and make it
  > idempotent: on a takeover it can interleave with, or run after, the
  > replacing stream's `handle_connect/2`, so cleanup keyed on the tab
  > rather than on this stream can otherwise clobber what the new stream
  > just wrote.
  """
  @callback handle_disconnect(Plug.Conn.t()) :: any()

  @optional_callbacks mount: 2,
                      authorize: 2,
                      handle_event: 3,
                      handle_connect: 2,
                      handle_info: 2,
                      stream_key: 1,
                      handle_disconnect: 1

  @default_idle_check 30_000

  @doc false
  # The assigns Dstar hands a function component it calls by hand: render/1
  # on the GET (Dstar.Page.Plug) and the component in patch/4. HEEx adds
  # :__changed__ when it calls a component; without it, Phoenix.Component's
  # assign/3, assign_new/3 and update/3 raise on the assigns. HEEx renders a
  # nil :__changed__ exactly as a missing one, so the output does not change.
  @spec component_assigns(keyword() | map()) :: map()
  def component_assigns(assigns) do
    assigns |> Map.new() |> Map.put_new(:__changed__, nil)
  end

  defmacro __using__(opts) do
    Dstar.Options.reject_unknown!(opts, "use Dstar.Page", [:idle_check, :max_signal_bytes])

    imports =
      Dstar.Page.Imports.quoted(__MODULE__,
        start_stream: 2,
        check_connection: 1,
        append_elements: 3,
        append_elements: 4,
        upsert_elements: 2,
        upsert_elements: 3,
        nudge: 2,
        nudge: 3
      )

    idle_check = Keyword.get(opts, :idle_check, @default_idle_check)
    max_signal_bytes = Keyword.get(opts, :max_signal_bytes, Dstar.Signals.default_max_bytes())

    quote do
      @behaviour Dstar.Page

      unquote(imports)
      import Dstar.Page.Helpers

      @dstar_idle_check Dstar.Stream.validate_idle_check!(unquote(idle_check))
      @dstar_max_signal_bytes Dstar.Signals.validate_max_bytes!(unquote(max_signal_bytes))

      @doc false
      def __dstar__(:idle_check), do: @dstar_idle_check
      def __dstar__(:max_signal_bytes), do: @dstar_max_signal_bytes
    end
  end
end
