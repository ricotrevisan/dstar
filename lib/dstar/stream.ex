defmodule Dstar.Stream do
  @moduledoc """
  Opens a long-lived SSE stream and owns its receive loop.

  `Dstar.Page` streams run on this module; plain controllers use it the same
  way. It owns the parts of a stream's lifecycle that are easy to get subtly
  wrong in a hand-rolled `receive`:

  - **Keyed claims.** With `key:`, `open/2` claims `{key, tabId}` through the
    opt-in `Dstar.Utility.StreamRegistry` before SSE starts, and reports a
    refused claim as `{:error, conn}`.
  - **Takeover.** When a newer stream for the same tab claims the key, the
    registry signals this stream with its exact claim generation. `run/2`
    recognises only its own generation, releases the claim, then tears down.
    Stale signals from an earlier stream on a reused keep-alive process are
    ignored.
  - **Adapter plumbing.** `{:plug_conn, :sent}` is skipped, and Bandit's
    `{:bandit, _}` flow-control messages are left in the mailbox for Bandit's
    own selective receive. A catch-all `receive` would swallow them and can
    stall an HTTP/2 stream. Thousand Island's `:read_timeout` is left there
    too: its connection process checks it once the request is done, and
    without it a keep-alive connection is never closed when it goes idle.
  - **Server shutdown.** See "When the server shuts down" below.
  - **Liveness and teardown.** An idle stream is probed every `:idle_check`
    ms and torn down once the client is gone. Every way out of the loop that
    the process survives tears down in the same order: the claim is
    released, then `:disconnect` runs once. That includes a callback that
    raises, whose error is re-raised afterwards.
  - **A client that went away.** A write in a callback that fails because
    the client has gone ends the stream there, as a halt would: the code
    after the write does not run, `:disconnect` runs once, nothing is
    re-raised and nothing is logged above debug level. Any other failure to
    send is an error like any other.

  ## Example

      def stream(conn, _params) do
        user = conn.assigns.current_user

        case Dstar.Stream.open(conn, key: user.id) do
          {:ok, conn} ->
            Dstar.Stream.run(conn,
              connect: fn conn ->
                Phoenix.PubSub.subscribe(MyApp.PubSub, "user:\#{user.id}")
                conn
              end,
              info: fn
                {:notification, n}, conn -> Dstar.Elements.append(conn, row(n), "#inbox")
                :logout, conn -> {:halt, conn}
              end,
              disconnect: fn _conn ->
                Phoenix.PubSub.unsubscribe(MyApp.PubSub, "user:\#{user.id}")
              end
            )

          {:error, conn} ->
            # 400/413 (bad signals) or 503 (claim refused): plain HTTP, no SSE.
            conn
        end
      end

  `Dstar.start_stream/2,3` and `Dstar.Utility.StreamRegistry.release/1`
  remain available for loops that must own their `receive`.

  ## When the server shuts down

  What a stream sees depends on the adapter, because it runs in the
  adapter's process:

  - **Bandit over HTTP/1.1** runs it in a Thousand Island connection
    process, which traps exits. On shutdown its supervisor's exit signal
    arrives as an `{:EXIT, supervisor, reason}` message. The stream ends:
    the claim is released, `:disconnect` runs once, `run/2` returns and
    nothing is logged. The message goes back in the mailbox, so the
    connection process closes the connection as it does when idle.
  - **Bandit over HTTP/2 and Cowboy** run it in a process that does not
    trap exits, so the same signal stops the process at once, as a kill
    would. Nothing runs, `:disconnect` included.

  An exit is the server's shutdown only when it comes from the process
  that started the stream's process. `{:EXIT, pid, reason}` from any other
  process, such as one the application linked to, reaches `:info` as
  before.
  """

  require Logger

  alias Dstar.Utility.StreamRegistry

  @default_idle_check 30_000

  # The options each function accepts: the same keys as its @spec and its docs.
  @open_opts [:key, :max_bytes, :claim_timeout]
  @run_opts [:connect, :info, :replaced, :disconnect, :idle_check]

  @typedoc "What an `:info` or `:replaced` callback of `run/2` returns."
  @type info_result :: Plug.Conn.t() | {:halt, Plug.Conn.t()}

  @doc """
  Starts SSE on `conn`, claiming a per-tab key first when `:key` is given.

  Returns `{:ok, conn}` with a chunked SSE conn, or `{:error, conn}` with an
  ordinary halted HTTP response already sent: 400/413 when a keyed stream's
  signals cannot be read, 503 when the registry refuses the claim. Never
  start subscriptions on the error path.

  Without `:key`, this is `Dstar.start/1`. With `:key`, it is
  `Dstar.start_stream/3`: a missing or invalid `tabId` signal falls back to an
  ordinary unkeyed stream.

  ## Options

  - `:key` — scope key for per-tab deduplication (any term, e.g. `user.id`).
    Requires `Dstar.Utility.StreamRegistry` in the supervision tree.
  - `:max_bytes` — limit for reading signals on a keyed stream (see
    `Dstar.Signals.fetch/2`).
  - `:claim_timeout` — how long a keyed stream waits for the registry to
    answer its claim, in ms (default 5000). When it runs out, the claim is
    refused with the 503 above.

  `:max_bytes` and `:claim_timeout` do nothing without `:key`. Any other
  option raises `ArgumentError`, before anything is claimed or sent.
  """
  @spec open(Plug.Conn.t(), [
          {:key, term()} | {:max_bytes, pos_integer()} | {:claim_timeout, pos_integer()}
        ]) :: {:ok, Plug.Conn.t()} | {:error, Plug.Conn.t()}
  def open(%Plug.Conn{} = conn, opts \\ []) do
    Dstar.Options.reject_unknown!(opts, "Dstar.Stream.open/2", @open_opts)

    conn =
      case Keyword.fetch(opts, :key) do
        {:ok, key} ->
          StreamRegistry.start_stream(conn, key, Keyword.take(opts, [:max_bytes, :claim_timeout]))

        :error ->
          Dstar.SSE.start(conn)
      end

    if conn.state == :chunked, do: {:ok, conn}, else: {:error, conn}
  end

  @doc """
  Runs the receive loop for a conn returned by `open/2`, until the client
  disconnects, a callback halts, or a newer stream takes over the key.

  Returns the final conn. The stream's claim is released before
  `:disconnect` runs. On a server shutdown it ends the same way where the
  process survives the signal; see "When the server shuts down" above.

  If `:connect`, `:info` or `:replaced` raises, throws or exits, the claim is
  released and `:disconnect` runs before the error is re-raised, so
  `:disconnect` can undo a `:connect` that failed halfway. Nothing runs when
  the process is killed outright.

  A write in those callbacks that fails because the client has gone is not
  an error. The stream ends at that write, `:disconnect` runs once with the
  conn the write was given, and `run/2` returns that conn.

  ## Options

  - `:connect` — `(conn -> conn)`, called once before the loop. Subscribe
    here.
  - `:info` — `(message, conn -> conn | {:halt, conn})`, called for every
    application message. `{:halt, conn}` ends the stream. Without it,
    messages are logged and dropped.
  - `:replaced` — `(message, conn -> conn | {:halt, conn})`, called when a
    newer stream takes over this key, after the claim is released and before
    `:disconnect`. `message` is `{:EXIT, pid, :replaced}`. The stream ends
    whichever it returns, so `{:halt, conn}` means the same as `conn`. It is
    accepted so that one function can serve as both `:info` and `:replaced`.
  - `:disconnect` — `(conn -> any)`, called once when the loop ends for any
    reason. After a callback failed it gets the conn that callback was given,
    and an exception it raises itself is logged so the first error is the one
    re-raised. A write in it that fails because the client has gone is
    logged at debug level only.
  - `:idle_check` — the connection is probed at least this often, in ms
    (default #{@default_idle_check}). Messages do not postpone the probe.

  Any other option raises `ArgumentError`. The stream's claim is released
  first and no callback runs.
  """
  @spec run(Plug.Conn.t(), [
          {:connect, (Plug.Conn.t() -> Plug.Conn.t())}
          | {:info, (message :: term(), Plug.Conn.t() -> info_result())}
          | {:replaced, ({:EXIT, pid(), :replaced}, Plug.Conn.t() -> info_result())}
          | {:disconnect, (Plug.Conn.t() -> any())}
          | {:idle_check, pos_integer()}
        ]) :: Plug.Conn.t()
  def run(%Plug.Conn{} = conn, opts \\ []) do
    claim_conn = conn

    {callbacks, exit_action} =
      try do
        Dstar.Options.reject_unknown!(opts, "Dstar.Stream.run/2", @run_opts)
        idle_check = validate_idle_check!(Keyword.get(opts, :idle_check, @default_idle_check))

        callbacks = %{
          info: Keyword.get(opts, :info, &unhandled/2),
          replaced: Keyword.get(opts, :replaced, fn _msg, conn -> conn end),
          disconnect: Keyword.get(opts, :disconnect, fn _conn -> :ok end),
          idle_check: idle_check,
          claim_conn: claim_conn,
          parent: parent()
        }

        connect = Keyword.get(opts, :connect, & &1)

        result =
          case attempt(conn, fn -> connect.(conn) end) do
            {:ok, conn} -> loop(conn, callbacks, probe_deadline(callbacks))
            failed -> failed
          end

        {callbacks, result}
      catch
        kind, reason ->
          StreamRegistry.release(claim_conn)
          :erlang.raise(kind, reason, __STACKTRACE__)
      end

    # Release once using the original conn that owns the claim metadata,
    # before :replaced / :disconnect run — and outside the cleanup catch so
    # release timeouts exit immediately and post-release callback crashes
    # never call the registry a second time.
    StreamRegistry.release(claim_conn)

    outcome =
      case exit_action do
        {:replaced, msg, loop_conn} ->
          case attempt(loop_conn, fn -> msg |> callbacks.replaced.(loop_conn) |> unwrap_halt() end) do
            {:done, conn} -> {:ok, conn}
            result -> result
          end

        {:done, loop_conn} ->
          {:ok, loop_conn}

        failed ->
          failed
      end

    case outcome do
      {:ok, final_conn} ->
        disconnect(callbacks, final_conn)
        final_conn

      {:failed, conn, {kind, reason, stacktrace}} ->
        disconnect_after_failure(callbacks, conn)
        :erlang.raise(kind, reason, stacktrace)
    end
  end

  # Runs an application callback. Its failure comes back as a value instead
  # of unwinding the loop, so a failed stream tears down in the same order as
  # any other, release then :disconnect, with the conn the callback was given.
  #
  # A write that failed because the client has gone is not a failure: the
  # stream is over, so it ends as if the callback had halted, with the conn
  # that write was given.
  defp attempt(conn, fun) do
    {:ok, fun.()}
  catch
    :error, %Dstar.SSE.ClientGoneError{} = gone ->
      log_client_gone(gone)
      {:done, gone.conn}

    kind, reason ->
      {:failed, conn, {kind, reason, __STACKTRACE__}}
  end

  # The callback's failure is the one the caller must see, so an exception
  # from :disconnect on this path is logged instead of replacing it.
  defp disconnect_after_failure(callbacks, conn) do
    disconnect(callbacks, conn)
  rescue
    exception ->
      Logger.error(
        "Dstar.Stream: :disconnect raised while tearing down a failed stream:\n" <>
          Dstar.CrashReport.format(exception, __STACKTRACE__)
      )
  end

  # :disconnect runs when the client is usually gone, so a farewell write
  # that fails for that reason is expected, not an error.
  defp disconnect(callbacks, conn) do
    callbacks.disconnect.(conn)
  rescue
    gone in Dstar.SSE.ClientGoneError -> log_client_gone(gone)
  end

  defp log_client_gone(gone) do
    Logger.debug("Dstar.Stream: the client has gone (#{inspect(gone.reason)}), ending the stream")
  end

  @doc false
  def validate_idle_check!(ms) when is_integer(ms) and ms > 0, do: ms

  def validate_idle_check!(value) do
    raise ArgumentError, ":idle_check must be a positive integer, got: #{inspect(value)}"
  end

  # The probe runs on an absolute deadline, not "idle_check ms after the
  # last message": a steady flow of messages the app ignores (filtered
  # PubSub traffic) would otherwise postpone it forever and keep a stream
  # whose client is gone alive. The deadline is checked before every
  # receive, so a mailbox that is never empty cannot starve it either.
  defp loop(conn, callbacks, probe_at) do
    timeout = probe_at - now()

    if timeout <= 0 do
      probe(conn, callbacks)
    else
      await(conn, callbacks, probe_at, timeout)
    end
  end

  defp probe(conn, callbacks) do
    case Dstar.SSE.check_connection(conn) do
      {:ok, conn} -> loop(conn, callbacks, probe_deadline(callbacks))
      {:error, conn} -> {:done, conn}
    end
  end

  defp probe_deadline(%{idle_check: idle_check}), do: now() + idle_check

  # The process that started this one: the adapter's connection supervisor
  # (Thousand Island) or connection process (Bandit HTTP/2, Cowboy). Its
  # exit, as a gen_server would treat it, means the server is stopping us.
  defp parent do
    case Process.info(self(), :parent) do
      {:parent, pid} when is_pid(pid) -> pid
      _ -> nil
    end
  end

  # Messages the HTTP server sends itself. Bandit's HTTP/2 stream consumes
  # its two-tuple flow-control messages by selective receive inside the send
  # path, and the stream can stall when its send window drains without them.
  # Thousand Island's connection process handles :read_timeout once the
  # request returns; if it is taken, the keep-alive connection that follows
  # never times out.
  defguardp server_message?(msg)
            when msg == :read_timeout or
                   (is_tuple(msg) and tuple_size(msg) == 2 and elem(msg, 0) == :bandit)

  defp now, do: System.monotonic_time(:millisecond)

  defp await(conn, callbacks, probe_at, timeout) do
    parent = callbacks.parent

    receive do
      # Plug adapters notify the conn owner when the response is sent;
      # this is internal plumbing, never an application message.
      {:plug_conn, :sent} ->
        loop(conn, callbacks, probe_at)

      # The coordinator tags replacement signals with the exact claim
      # generation. A matching signal ends this stream; a stale generation
      # left in a reused keep-alive process's mailbox is ignored.
      {:EXIT, _pid, {:replaced, _claim}} = msg ->
        if StreamRegistry.replacement_for?(callbacks.claim_conn, msg) do
          {:replaced, StreamRegistry.public_replacement(msg), conn}
        else
          loop(conn, callbacks, probe_at)
        end

      # Pre-generation replacement messages can only be stale after this
      # implementation is running. Ignore them rather than poisoning the
      # next request on a keep-alive connection.
      {:EXIT, _pid, :replaced} ->
        loop(conn, callbacks, probe_at)

      # The server is shutting down (Thousand Island's connection supervisor
      # stopping its trapping connection process). End the stream, and put
      # the signal back so the process stops once the request returns, as it
      # would have if the stream were not running.
      {:EXIT, ^parent, _reason} = msg ->
        send(self(), msg)
        {:done, conn}

      # Left in the mailbox for the server; see server_message?/1.
      msg when not server_message?(msg) ->
        case attempt(conn, fn -> callbacks.info.(msg, conn) end) do
          {:ok, {:halt, conn}} -> {:done, conn}
          {:ok, conn} -> loop(conn, callbacks, probe_at)
          failed -> failed
        end
    after
      timeout -> probe(conn, callbacks)
    end
  end

  defp unwrap_halt({:halt, conn}), do: conn
  defp unwrap_halt(conn), do: conn

  defp unhandled(msg, conn) do
    Logger.warning("Dstar.Stream received unhandled message: #{inspect(msg)}")
    conn
  end
end
