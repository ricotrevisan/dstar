if Code.ensure_loaded?(Phoenix.Controller) do
  defmodule Dstar.Page.Plug do
    @moduledoc """
    The plug behind `Dstar.Router.dstar/2`. Drives `Dstar.Page` callbacks:

    - `{:page, Module}` — GET: `mount/2` then `render/1` through Phoenix's
      view pipeline (root layout, flash, `page_title` all apply).
    - `{:event, Module}` — POST `_event/:event`: reads signals, optional
      `authorize/2`, starts SSE, calls `handle_event/3`.
    - `{:stream, Module}` — POST: optional `authorize/2`, atomically claims
      dedup ownership when `stream_key/1` is defined, starts SSE, calls
      `handle_connect/2`, then runs the receive loop on `Dstar.Stream`,
      dispatching to `handle_info/2`. A keyed claim failure returns 503
      before the callback.

    `authorize/2` is the pre-SSE seam: a halted or already-staged
    response is returned as ordinary HTTP and SSE never starts.
    Before authorization, signals are fetched with the page's
    `:max_signal_bytes` limit; malformed/non-object payloads return 400 and
    oversized payloads return 413. `mount/2` does not run on event or stream
    POSTs.

    ## Callbacks a page does not define

    `Dstar.Router.dstar/2` registers the event and stream routes for every
    page. A page without `handle_event/3` answers the event route with a
    plain-text 404, and a page without `handle_connect/2` answers the stream
    route the same way. Neither reads signals, runs `authorize/2` or starts
    SSE.

    An event that no `handle_event/3` clause matches is found out only after
    SSE has answered 200. The response then ends with no events and one
    warning is logged, naming the page and the event (truncated). Nothing
    is re-raised and `debug_errors` relays nothing. A `handle_info/2` message
    no clause matches also logs a warning, and the stream goes on.

    ## Crashes

    A raise in `handle_event/3`, `handle_connect/2` or `handle_info/2` is
    logged and re-raised. That includes a `FunctionClauseError` raised inside
    a clause that matched.

    On a stream, teardown runs before the re-raise: the `stream_key/1` claim
    is released, then `handle_disconnect/1` is called once. See
    `c:Dstar.Page.handle_disconnect/1` for the paths it cannot cover.

    ## Relaying crashes to the browser (`debug_errors`)

    `config :dstar, debug_errors: true` is for development only. It also
    sends the crash to the browser console over the open stream: the
    exception message and the stack trace, with module names, file paths and
    line numbers. Call arguments, the conn and sensitive keys are redacted
    as they are in the log, but whatever else the exception message
    interpolates is sent as written.

    | Value | Effect |
    |-------|--------|
    | `false` (default) | Nothing is sent to the browser. |
    | `true` | Relays only while the app runs under Mix with `Mix.env()` equal to `:dev`. Anywhere else, including every release, nothing is sent and a warning is logged. |
    | `:force` | Relays everywhere. For a development machine you reach remotely that runs a release or another Mix environment. Never set it where real users connect. |

    The `Logger.error` on the server is the same for every value.

    All control flow lives here as plain functions — pages contain only
    callbacks.
    """

    @behaviour Plug

    require Logger
    import Plug.Conn

    @impl Plug
    @spec init({:page | :event | :stream, module()}) :: {:page | :event | :stream, module()}
    def init({action, page}) when action in [:page, :event, :stream] and is_atom(page) do
      {action, page}
    end

    @impl Plug
    @spec call(Plug.Conn.t(), {:page | :event | :stream, module()}) :: Plug.Conn.t()
    def call(conn, {:page, page}), do: page(conn, page)
    def call(conn, {:event, page}), do: event(conn, page)
    def call(conn, {:stream, page}), do: stream(conn, page)

    # ── GET: mount + render ─────────────────────────────────────────────

    defp page(conn, page) do
      conn = conn |> fetch_query_params() |> ensure_html_format()

      conn =
        if exported?(page, :mount, 2) do
          page.mount(conn, conn.params)
        else
          conn
        end

      # Skip render if mount halted OR staged/sent any response. A :set conn
      # (resp/3 without send_resp) must be honored, not overwritten: Plug
      # adapters auto-send staged responses (see Plug.Cowboy.Handler.maybe_send/2).
      if response_committed?(conn) do
        conn
      else
        conn
        |> Phoenix.Controller.put_view(html: page)
        |> Phoenix.Controller.render(:render)
      end
    end

    defp ensure_html_format(conn) do
      if Phoenix.Controller.get_format(conn) do
        conn
      else
        Phoenix.Controller.put_format(conn, "html")
      end
    end

    # ── POST _event/:event: read signals, authorize, start SSE, handle_event

    defp event(conn, page) do
      event =
        conn.path_params["event"] ||
          raise(
            ArgumentError,
            "missing :event path param — route the event POST with an `:event` segment"
          )

      if exported?(page, :handle_event, 3) do
        before_sse(conn, page, fn _conn -> {:event, event} end, fn conn, signals ->
          conn |> Dstar.SSE.start() |> dispatch_event(page, event, signals)
        end)
      else
        not_found(conn)
      end
    end

    # An event no handle_event/3 clause matches is a request for something
    # the page does not handle, not a crash. SSE has already answered 200, so
    # the response ends empty. As in dispatch_info/4, only the page's own
    # handle_event/3 failing to match is absorbed; errors inside a matched
    # clause propagate.
    defp dispatch_event(conn, page, event, signals) do
      page.handle_event(conn, event, signals)
    rescue
      exception in FunctionClauseError ->
        if own_clause_miss?(exception, page, :handle_event, 3) do
          # The name is the client's: inspected so it cannot forge log
          # lines, and truncated so it cannot flood them.
          Logger.warning(
            "Dstar.Page.Plug: no #{inspect(page)}.handle_event/3 clause matched event " <>
              inspect(event, printable_limit: 100)
          )

          conn
        else
          crash(page, :handle_event, conn, exception, __STACKTRACE__)
        end

      exception ->
        crash(page, :handle_event, conn, exception, __STACKTRACE__)
    end

    # ── POST stream: connect, then library-owned receive loop ───────────

    defp stream(conn, page) do
      if exported?(page, :handle_connect, 2) do
        before_sse(conn, page, &{:stream, &1.params}, fn conn, _signals ->
          open_stream(conn, page)
        end)
      else
        not_found(conn)
      end
    end

    # A page that does not define the route's callback has nothing there.
    defp not_found(conn) do
      conn
      |> put_resp_content_type("text/plain")
      |> send_resp(404, "Not found")
    end

    # ── Shared pre-SSE pipeline for event and stream POSTs ──────────────

    # Reads signals within the page's limit, answering malformed (400) or
    # oversized (413) payloads as plain HTTP. Then runs authorize/2 with the
    # action `authorize_as` builds from the signal-bearing conn. `start` runs
    # only if no response was committed, so a rejected request never sees SSE.
    defp before_sse(conn, page, authorize_as, start) do
      conn = fetch_query_params(conn)

      case Dstar.Signals.fetch(conn, max_bytes: page.__dstar__(:max_signal_bytes)) do
        {:ok, signals, conn} ->
          conn = maybe_authorize(conn, page, authorize_as.(conn))

          if response_committed?(conn) do
            conn
          else
            start.(conn, signals)
          end

        {:error, reason, conn} ->
          Dstar.Signals.send_error(conn, reason)
      end
    end

    defp open_stream(conn, page) do
      opts = [max_bytes: page.__dstar__(:max_signal_bytes)]

      opts =
        if function_exported?(page, :stream_key, 1),
          do: [key: page.stream_key(conn)] ++ opts,
          else: opts

      # A refused claim or unreadable signals is an ordinary halted HTTP
      # response. It must not reach application connect callbacks or the loop.
      case Dstar.Stream.open(conn, opts) do
        {:ok, conn} ->
          Dstar.Stream.run(conn,
            connect: &connect(&1, page),
            info: &dispatch_info(page, &1, &2),
            replaced: &offer_replaced(&2, &1, page),
            disconnect: &disconnect(&1, page),
            idle_check: page.__dstar__(:idle_check)
          )

        {:error, conn} ->
          conn
      end
    end

    defp connect(conn, page) do
      guard(page, :handle_connect, conn, fn -> page.handle_connect(conn, conn.params) end)
    end

    # Streaming pages need handle_connect/2 but not handle_info/2, so this
    # dispatch is speculative on both counts: the callback may not exist, and
    # if it does it may have no clause for this message. Neither is an error.
    defp offer_replaced(conn, msg, page) do
      if exported?(page, :handle_info, 2) do
        dispatch_info(page, msg, conn, warn_unhandled: false)
      else
        conn
      end
    end

    defp disconnect(conn, page) do
      if exported?(page, :handle_disconnect, 1) do
        try do
          page.handle_disconnect(conn)
        rescue
          exception -> log_crash(page, :handle_disconnect, exception, __STACKTRACE__)
        end
      end
    end

    defp maybe_authorize(conn, page, action) do
      if exported?(page, :authorize, 2) do
        page.authorize(conn, action)
      else
        conn
      end
    end

    # mount/2 and authorize/2 share this skip rule: a halted or already
    # staged/sent response must not be overwritten by render or SSE.
    defp response_committed?(%Plug.Conn{halted: true}), do: true
    defp response_committed?(%Plug.Conn{state: state}), do: state != :unset

    # function_exported?/3 alone returns false for modules the code server
    # has not loaded yet, so under lazy loading (dev/test, fresh VM) the
    # first request would silently skip mount/2 or 404 the stream.
    defp exported?(module, fun, arity) do
      Code.ensure_loaded?(module) and function_exported?(module, fun, arity)
    end

    # A message matching no handle_info/2 clause must not kill the stream.
    # Only a FunctionClauseError raised by the head of the page's own
    # handle_info/2 is absorbed; errors inside a matched clause propagate.
    defp dispatch_info(page, msg, conn, opts \\ []) do
      page.handle_info(msg, conn)
    rescue
      exception in FunctionClauseError ->
        if own_clause_miss?(exception, page, :handle_info, 2) do
          # Library-handled messages are dispatched speculatively, so "the
          # page has no clause for this" is the expected case, not a warning.
          if Keyword.get(opts, :warn_unhandled, true) do
            Logger.warning("#{inspect(page)} received unhandled message: #{inspect(msg)}")
          end

          conn
        else
          crash(page, :handle_info, conn, exception, __STACKTRACE__)
        end

      exception ->
        crash(page, :handle_info, conn, exception, __STACKTRACE__)
    end

    defp own_clause_miss?(%FunctionClauseError{} = exception, page, callback, arity) do
      exception.module == page and exception.function == callback and exception.arity == arity
    end

    # One crash policy for every callback that runs on an open SSE stream:
    # log it, relay it to the browser console when `debug_errors` allows,
    # then re-raise so the adapter ends the request.
    defp guard(page, callback, conn, fun) do
      fun.()
    rescue
      exception -> crash(page, callback, conn, exception, __STACKTRACE__)
    end

    defp crash(page, callback, conn, exception, stacktrace) do
      # Scrubbed once for the log, the console relay and the re-raise: raw
      # frames and exception terms can carry the conn and signals (see
      # Dstar.CrashReport).
      exception = Dstar.CrashReport.scrub_exception(exception)
      stacktrace = Dstar.CrashReport.scrub(stacktrace)
      formatted = Exception.format(:error, exception, stacktrace)

      Logger.error("Dstar.Page.Plug: #{inspect(page)}.#{callback} raised:\n" <> formatted)

      if relay_errors?() do
        # Best-effort: if the conn died mid-stream, console_log raising
        # here would shadow the original exception.
        try do
          Dstar.console_log(conn, formatted, level: :error)
        rescue
          _ -> :ok
        end
      end

      reraise exception, stacktrace
    end

    defp relay_errors? do
      case Application.get_env(:dstar, :debug_errors, false) do
        :force ->
          true

        true ->
          mix_dev?() or refuse_relay()

        _ ->
          false
      end
    end

    # Asked at run time: Dstar is compiled as a dependency, where a
    # compile-time `Mix.env()` is always `:prod`. Mix has to be running, not
    # just on the code path, or `Mix.env/0` raises. A release never starts it.
    defp mix_dev? do
      List.keymember?(Application.started_applications(), :mix, 0) and Mix.env() == :dev
    end

    defp refuse_relay do
      Logger.warning(
        "Dstar.Page.Plug: `debug_errors: true` relays crashes to the browser only in the " <>
          "dev Mix environment, so nothing was sent. Use `debug_errors: :force` to relay anyway."
      )

      false
    end

    defp log_crash(page, callback, exception, stacktrace) do
      Logger.error(
        "Dstar.Page.Plug: #{inspect(page)}.#{callback} raised:\n" <>
          Dstar.CrashReport.format(exception, stacktrace)
      )
    end
  end
end
