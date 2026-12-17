defmodule Dstar.Plugs.Dispatch do
  @moduledoc """
  Dynamic event dispatch plug.

  Routes `POST /ds/:module/:event` requests to handler modules.
  Each handler module implements `handle_event(conn, event, signals)`.

  ## Usage

      # In your Phoenix router:
      post "/ds/:module/:event", Dstar.Plugs.Dispatch, modules: [
        MyAppWeb.CounterHandler,
        MyAppWeb.TodoHandler
      ]

      # Handler module — just a plain module with a function:
      defmodule MyAppWeb.CounterHandler do
        def handle_event(conn, "increment", signals) do
          count = signals["count"] || 0

          conn
          |> Dstar.start()
          |> Dstar.patch_signals(%{count: count + 1})
        end
      end

  ## Options

  - `:modules` — Required. List of allowed handler modules.
  - `:max_signal_bytes` — Maximum raw signal JSON size (default `1_000_000`).
    If `Plug.Parsers` runs first, configure its `:length` and `:read_length`
    to the same or a smaller value.

  `init/1` raises `ArgumentError` when `:modules` is missing, and on any other
  option. A misspelt key therefore fails when the plug is initialised: when
  the router compiles, or on the first request where plugs are initialised at
  run time, as Phoenix does in development.

  Malformed and non-object signal payloads receive 400, and oversized raw
  payloads receive 413. Dispatch returns those responses before calling the
  handler, so an SSE response has not yet started.

  ## Requests a handler has no code for

  Neither of these raises:

  - A module in `:modules` that does not define `handle_event/3` answers a
    plain-text 404, the same answer as for a module that is not in the list.
    Signals are not read.
  - An event that no `handle_event/3` clause matches answers a plain-text
    404, and one warning is logged with the module and the event name
    (truncated). A clause that also pattern-matches the conn or the signals
    in its head misses the same way when they do not match. To answer
    unknown events yourself, add a catch-all clause.

  `Dstar.Page` follows the same rule. Only the response to an unmatched event
  differs: a page has started SSE before it calls `handle_event/3`, so its
  response ends as an empty 200. Here the handler starts SSE, so nothing has
  been sent and the status can still say that nothing was found.

  ## Crashes

  A raise in `handle_event/3` is logged, with call arguments and sensitive
  fields scrubbed, and re-raised. That includes a `FunctionClauseError`
  raised inside a clause that matched.

  ## When the client goes away

  A write that fails because the client has gone, for example after
  Datastar cancelled the request, is not a crash. The handler stops at that
  write, so the code after it does not run, and the response ends with what
  was sent before. Nothing is re-raised or logged above debug level. Any
  other failure to send is a crash. `Dstar.Page.Plug` describes the same
  rule for pages, including what Cowboy does instead.

  """

  @behaviour Plug

  require Logger
  import Plug.Conn
  import Dstar.Callback

  alias Dstar.{Actions, Signals}

  @impl Plug
  @spec init([{:modules, [module()]} | {:max_signal_bytes, pos_integer()}]) :: Plug.opts()
  def init(opts) do
    Dstar.Options.reject_unknown!(opts, "Dstar.Plugs.Dispatch.init/1", [
      :modules,
      :max_signal_bytes
    ])

    modules =
      case Keyword.fetch(opts, :modules) do
        {:ok, modules} ->
          modules

        :error ->
          raise ArgumentError,
                "Dstar.Plugs.Dispatch.init/1 requires the :modules option, " <>
                  "the list of handler modules it may dispatch to"
      end

    # Pre-build lookup map: encoded_name => module
    lookup =
      Map.new(modules, fn mod ->
        {Actions.encode_module(mod), mod}
      end)

    %{
      lookup: lookup,
      max_signal_bytes:
        Dstar.Signals.validate_max_bytes!(
          Keyword.get(opts, :max_signal_bytes, Dstar.Signals.default_max_bytes())
        )
    }
  end

  @impl Plug
  @spec call(Plug.Conn.t(), Plug.opts()) :: Plug.Conn.t()
  def call(conn, %{lookup: lookup, max_signal_bytes: max_signal_bytes}) do
    conn = fetch_query_params(conn)

    module_param = conn.path_params["module"] || conn.params["module"]
    event = conn.path_params["event"] || conn.params["event"]

    # The handler check comes before signals are read, as on a page route.
    with {:ok, module} <- Map.fetch(lookup, module_param),
         true <- exported?(module, :handle_event, 3) do
      case Signals.fetch(conn, max_bytes: max_signal_bytes) do
        {:ok, signals, conn} -> dispatch(conn, module, event, signals)
        {:error, reason, conn} -> Signals.send_error(conn, reason)
      end
    else
      _ -> not_found(conn)
    end
  end

  # An event no handle_event/3 clause matches is a request for something the
  # handler does not have, not a crash. Dstar.Page.Plug applies the same rule
  # after SSE has started; here the head failed before the handler ran any
  # code, so nothing is sent yet and the answer can still be a 404. Errors
  # inside a matched clause propagate.
  defp dispatch(conn, module, event, signals) do
    module.handle_event(conn, event, signals)
  rescue
    # A write that failed because the client has gone ends the request there,
    # with the conn that write was given. It is not a crash.
    gone in Dstar.SSE.ClientGoneError ->
      Logger.debug(
        "Dstar.Plugs.Dispatch: the client has gone (#{inspect(gone.reason)}) during " <>
          "#{inspect(module)}.handle_event(#{inspect(event, printable_limit: 100)}), " <>
          "ending the request"
      )

      gone.conn

    exception in FunctionClauseError ->
      if own_clause_miss?(exception, module, :handle_event, 3) do
        warn_unknown_event(__MODULE__, module, event)
        not_found(conn)
      else
        crash(module, event, exception, __STACKTRACE__)
      end

    exception ->
      crash(module, event, exception, __STACKTRACE__)
  end

  defp crash(module, event, exception, stacktrace) do
    # Scrubbed: raw frames and exception terms can carry the conn and
    # signals into the log and into whatever reports the re-raise (see
    # Dstar.CrashReport).
    exception = Dstar.CrashReport.scrub_exception(exception)
    stacktrace = Dstar.CrashReport.scrub(stacktrace)

    Logger.error(
      "Dstar.Plugs.Dispatch: #{inspect(module)}.handle_event(#{inspect(event, printable_limit: 100)}) raised:\n" <>
        Exception.format(:error, exception, stacktrace)
    )

    reraise exception, stacktrace
  end
end
