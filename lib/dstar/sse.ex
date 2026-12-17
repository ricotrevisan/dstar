defmodule Dstar.SSE do
  # The Datastar SDK's default reconnection time, in ms. See maybe_add_retry/2.
  @default_retry 1000

  # Datastar data keys whose values may span lines. See datastar_data/1.
  @multi_line_keys ["elements", "signals"]

  # The options send_event/4, send_event!/4 and format_event/3 accept: the
  # same keys as their @spec and their docs.
  @event_opts [:event_id, :retry]

  # The `reason`s from `Plug.Conn.chunk/2` that mean the client has gone.
  # Only Bandit returns one: `Bandit.Adapter.chunk/2` turns the
  # `Bandit.TransportError` of a failed socket write (HTTP/1) or a client's
  # RST_STREAM with NO_ERROR or CANCEL (HTTP/2, reported as `:closed`) into
  # `{:error, reason}`. This is the list `Bandit.Logger` keeps quiet as a
  # client closure (`@client_closure_errors`, Bandit 1.16). Plug.Cowboy's
  # chunk/2 never returns an error: when the client goes, Cowboy stops the
  # request process with an exit signal, so no handler code runs after it.
  @client_gone [:closed, :enotconn, :einval, :econnaborted, :econnreset]

  @moduledoc """
  Server-Sent Event (SSE) connection helpers.

  Sets up a Plug conn for chunked SSE streaming and provides
  functions to send events over it.

  ## Example

      conn
      |> Dstar.SSE.start()
      |> Dstar.SSE.send_event!("my-event", ["data line 1", "data line 2"])

  """

  @doc """
  Starts an SSE connection from a Plug conn.

  Sets the required SSE response headers (`Content-Type: text/event-stream`,
  `Cache-Control: no-cache`) and sends a chunked 200 response.

  The `Connection` header is intentionally NOT set — it is forbidden in
  HTTP/2 (RFC 9113 §8.2.2) and browsers/curl reject the entire response
  body when they see it. `Connection: keep-alive` is an HTTP/1.1-only
  header and is already the default there.

  ## Example

      conn = Dstar.SSE.start(conn)

  """
  @spec start(Plug.Conn.t()) :: Plug.Conn.t()
  def start(conn) do
    conn
    |> Plug.Conn.put_resp_content_type("text/event-stream")
    |> Plug.Conn.put_resp_header("cache-control", "no-cache")
    |> Plug.Conn.send_chunked(200)
  end

  @doc """
  Checks if an SSE connection is still open by sending a comment line.

  SSE comments (lines starting with `:`) are ignored by clients but
  will fail if the connection has been closed. Useful for detecting
  disconnections in streaming loops.

  Returns `{:ok, conn}` if the connection is open, `{:error, conn}` if closed
  or not yet started.

  ## Example

      case Dstar.SSE.check_connection(conn) do
        {:ok, conn} ->
          # Continue streaming
          stream_loop(conn)

        {:error, _conn} ->
          # Connection closed, clean up
          :ok
      end

  """
  @spec check_connection(Plug.Conn.t()) :: {:ok, Plug.Conn.t()} | {:error, Plug.Conn.t()}
  def check_connection(conn) do
    try do
      case Plug.Conn.chunk(conn, ": \n\n") do
        {:ok, conn} -> {:ok, conn}
        {:error, _reason} -> {:error, conn}
      end
    rescue
      ArgumentError -> {:error, conn}
    end
  end

  @doc """
  Sends a raw SSE event to the client. Unlike Datastar patches, raw
  events require a connection already opened with `start/1`.

  Returns `{:ok, conn}` on success, `{:error, reason}` on failure.

  ## Options

  - `:event_id` — Event ID for client tracking
  - `:retry` — Retry duration in milliseconds

  Any other option raises `ArgumentError`.

  ## Example

      {:ok, conn} = Dstar.SSE.send_event(conn, "my-event", ["line1", "line2"])

  """
  @spec send_event(Plug.Conn.t(), String.t() | nil, list(String.t()) | String.t(), [
          {:event_id, String.Chars.t()} | {:retry, non_neg_integer()}
        ]) ::
          {:ok, Plug.Conn.t()} | {:error, term()}
  def send_event(conn, event_type, data_lines, opts \\ []) do
    Dstar.Options.reject_unknown!(opts, "Dstar.SSE.send_event/4", @event_opts)
    Plug.Conn.chunk(conn, encode(event_type, data_lines, opts))
  end

  @doc false
  # Datastar events from `Dstar.Elements` and `Dstar.Signals`: takes the
  # `{key, value}` fields directly so each value is split once and the frame
  # stays iodata until the adapter writes it.
  @spec send_datastar!(Plug.Conn.t(), String.t(), [{String.t(), String.t()}], keyword()) ::
          Plug.Conn.t()
  def send_datastar!(conn, event_type, fields, opts) do
    # Encode before committing the HTTP response: invalid fields can raise.
    frame = encode_datastar(event_type, fields, opts)

    conn = start_for_patch(conn)

    case Plug.Conn.chunk(conn, frame) do
      {:ok, conn} -> conn
      {:error, reason} -> send_failed!(conn, reason)
    end
  end

  # A client that has gone is the end of the request, not a crash: the
  # dedicated exception lets Dstar's plugs and `Dstar.Stream.run/2` end the
  # request quietly. Every other failure raises as it always has.
  defp send_failed!(conn, reason) when reason in @client_gone,
    do: raise(Dstar.SSE.ClientGoneError, reason: reason, conn: conn)

  defp send_failed!(_conn, reason), do: raise("Failed to send SSE event: #{inspect(reason)}")

  # Never replace a pending response or an error status. Plug handles writes
  # to existing streams and rejects other connection states as before.
  defp start_for_patch(%Plug.Conn{state: :unset, halted: false, status: status} = conn)
       when status in [nil, 200],
       do: start(conn)

  defp start_for_patch(conn), do: conn

  @doc false
  @spec format_datastar(String.t(), [{String.t(), String.t()}], keyword()) :: String.t()
  def format_datastar(event_type, fields, opts) do
    event_type |> encode_datastar(fields, opts) |> IO.iodata_to_binary()
  end

  @doc """
  Sends an SSE event, raising on error. Returns the updated conn.

  Useful for pipelines:

      conn
      |> send_event!("event-a", "data a")
      |> send_event!("event-b", "data b")

  Accepts the options of `send_event/4`: `:event_id` and `:retry`. Any other
  option raises `ArgumentError`.

  When the write fails because the client has gone, the exception it raises
  is not a crash. `Dstar.Page`, `Dstar.Plugs.Dispatch` and
  `Dstar.Stream.run/2` end the request at that write and log it at debug
  level only, and Plug adapters do not log it as an error. The code after
  the write does not run. Use `send_event/4` to carry on after a failed
  write.

  """
  @spec send_event!(Plug.Conn.t(), String.t() | nil, list(String.t()) | String.t(), [
          {:event_id, String.Chars.t()} | {:retry, non_neg_integer()}
        ]) ::
          Plug.Conn.t()
  def send_event!(conn, event_type, data_lines, opts \\ []) do
    Dstar.Options.reject_unknown!(opts, "Dstar.SSE.send_event!/4", @event_opts)

    case Plug.Conn.chunk(conn, encode(event_type, data_lines, opts)) do
      {:ok, conn} -> conn
      {:error, reason} -> send_failed!(conn, reason)
    end
  end

  @doc """
  Formats a single SSE event as a string (no connection needed).

  Useful for building SSE response bodies without chunked streaming. Produces
  exactly the bytes `send_event/4` would chunk, and accepts the same options:
  `:event_id` and `:retry`. Any other option raises `ArgumentError`.

  ## Example

      Dstar.SSE.format_event("datastar-patch-signals", ["signals {\\"count\\":42}"])
      # => "event: datastar-patch-signals\\ndata: signals {\\"count\\":42}\\n\\n"

  """
  @spec format_event(String.t() | nil, list(String.t()) | String.t(), [
          {:event_id, String.Chars.t()} | {:retry, non_neg_integer()}
        ]) :: String.t()
  def format_event(event_type, data_lines, opts \\ []) do
    Dstar.Options.reject_unknown!(opts, "Dstar.SSE.format_event/3", @event_opts)
    event_type |> encode(data_lines, opts) |> IO.iodata_to_binary()
  end

  @doc false
  # Datastar event payloads are `key value` data lines. The client splits the
  # `data:` block on newlines and joins repeated keys with "\n", so a value
  # spanning several lines must repeat its key on each line. Only `elements`
  # and `signals` carry multi-line values; every other key is single-valued and
  # has its line terminators stripped — a terminator there would open a second
  # field in the same event (see the framing notes below). A key not listed
  # here is therefore single-valued by default.
  @spec datastar_data([{String.t(), String.t()}]) :: [String.t()]
  def datastar_data(fields) do
    Enum.flat_map(fields, fn
      {key, value} when key in @multi_line_keys ->
        value |> split_lines() |> Enum.map(&(key <> " " <> &1))

      {key, value} ->
        [key <> " " <> strip_line_breaks(value)]
    end)
  end

  # The one SSE frame builder, as iodata: send_event/4 chunks it,
  # format_event/3 flattens it. These were separate copies until
  # format_event dropped `id`/`retry` and emitted an empty `event:` line for
  # a nil type.
  defp encode(event_type, data_lines, opts) do
    data_lines = if is_binary(data_lines), do: [data_lines], else: data_lines

    [
      header(event_type, opts),
      Enum.map(data_lines, fn value ->
        value |> split_lines() |> Enum.map(&["data: ", &1, ?\n])
      end),
      ?\n
    ]
  end

  # Same frame as `encode(event_type, datastar_data(fields), opts)`, without
  # building, re-splitting and joining an intermediate string per line.
  defp encode_datastar(event_type, fields, opts) do
    [header(event_type, opts), Enum.map(fields, &datastar_field/1), ?\n]
  end

  defp datastar_field({key, value}) when key in @multi_line_keys do
    prefix = ["data: ", key, ?\s]
    value |> split_lines() |> Enum.map(&[prefix, &1, ?\n])
  end

  defp datastar_field({key, value}), do: ["data: ", key, ?\s, strip_line_breaks(value), ?\n]

  defp header(event_type, opts) do
    [
      field("event", event_type),
      field("id", opts[:event_id]),
      retry_field(opts[:retry])
    ]
  end

  # Private helpers — SSE framing safety
  #
  # Per the WHATWG EventSource spec an SSE line ends on CR, LF, or CRLF, so a
  # value carrying any of those could otherwise inject a blank line
  # (dispatching a forged event) or a forged field into the stream. We defend
  # both shapes of field:
  #
  #   * `data:` is multi-line — each terminator starts a *new* `data:` line.
  #   * `event:` / `id:` / `retry:` are single-valued — terminators are
  #     stripped, since a multi-line value is never meaningful for them.

  defp split_lines(value), do: :binary.split(value, ["\r\n", "\r", "\n"], [:global])

  defp strip_line_breaks(value),
    do: value |> to_string() |> :binary.replace(["\r", "\n"], "", [:global])

  defp field(_name, nil), do: []
  defp field(name, value), do: [name, ": ", strip_line_breaks(value), ?\n]

  # The Datastar SDK ADR specifies emitting `retry:` only when it differs
  # from the SDK default ("unless default of 1000"), and the official Go
  # golden suite asserts it — so this omission is conformance, not a
  # byte-shaving optimization. Do not "fix" it without running that suite.
  #
  # Known corner case: EventSource persists the reconnection time once set,
  # so a stream that already sent `retry: 5000` cannot lower itself back to
  # the default — `retry: 1000` is omitted rather than re-sent. Send a
  # non-default value if you need to reset an elevated retry mid-stream.
  defp retry_field(nil), do: []
  defp retry_field(@default_retry), do: []
  defp retry_field(retry), do: field("retry", retry)
end
