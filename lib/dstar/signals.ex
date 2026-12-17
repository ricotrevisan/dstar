defmodule Dstar.Signals do
  @moduledoc """
  Functions for reading and patching Datastar signals via SSE.

      {:ok, signals, conn} = Dstar.Signals.fetch(conn)
      conn |> patch(%{count: 42, message: "Hello"})
      conn |> patch(%{count: 42}, only_if_missing: true)
      conn |> remove_signals("user.session")

  Every function that takes options raises `ArgumentError` on one its docs do
  not list, so a misspelt key such as `max_byte:` cannot quietly leave a
  default in place.
  """

  alias Dstar.{Options, SSE}

  @datastar_key "datastar"
  @event_type "datastar-patch-signals"
  @default_max_bytes 1_000_000
  @nudge_key_format ~r/^[a-zA-Z0-9_]+$/

  # The options each function accepts: the same keys as its @spec and its docs.
  @fetch_opts [:max_bytes]
  @patch_opts [:only_if_missing, :event_id, :retry]

  @typedoc "Why a signal payload could not be fetched"
  @type fetch_error :: :malformed | :not_an_object | :too_large | {:read_body, term()}

  @doc false
  def default_max_bytes, do: @default_max_bytes

  @doc false
  def validate_max_bytes!(max_bytes) when is_integer(max_bytes) and max_bytes > 0, do: max_bytes

  def validate_max_bytes!(value) do
    raise ArgumentError, ":max_bytes must be a positive integer, got: #{inspect(value)}"
  end

  @doc """
  Safely fetches signals and returns the connection that owns the body state.

  Only JSON objects are accepted. GET reads the `datastar` query parameter.
  DELETE reads it when present and otherwise the JSON body: Datastar v1.0.0
  to v1.0.5 send DELETE signals in the query parameter, and the release
  candidates before v1.0.0 sent them as a JSON body. Other methods use
  already-fetched body params or read the raw JSON body. Missing signals or an empty raw body produce an empty object;
  an explicitly empty `datastar=` query value is malformed.

  Raw reads bound both `Plug.Conn.read_body/2`'s `:length` and
  `:read_length`. The default maximum is #{@default_max_bytes} bytes and can
  be changed per call with `:max_bytes`. When a parser already populated
  `body_params`, that parser owns raw-body limits; configure it to the same
  or a smaller limit.

  The returned conn must be threaded forward:

      case Dstar.Signals.fetch(conn, max_bytes: 64_000) do
        {:ok, signals, conn} -> handle(conn, signals)
        {:error, reason, conn} -> Dstar.Signals.send_error(conn, reason)
      end

  ## Options

  - `:max_bytes` — maximum raw JSON payload size (default #{@default_max_bytes})

  Any other option raises `ArgumentError`.
  """
  @spec fetch(Plug.Conn.t(), [{:max_bytes, pos_integer()}]) ::
          {:ok, map(), Plug.Conn.t()} | {:error, fetch_error(), Plug.Conn.t()}
  def fetch(conn, opts \\ []) do
    Options.reject_unknown!(opts, "Dstar.Signals.fetch/2", @fetch_opts)
    max_bytes = validate_max_bytes!(Keyword.get(opts, :max_bytes, @default_max_bytes))
    conn = if conn.method in ["GET", "DELETE"], do: Plug.Conn.fetch_query_params(conn), else: conn

    if query_signals?(conn) do
      with_conn(decode_query_signals(conn.query_params, max_bytes), conn)
    else
      fetch_body_signals(conn, max_bytes)
    end
  end

  @doc """
  Reads signals only when the relevant params have already been fetched.

  This convenience API cannot safely own a raw request body because it cannot
  return Plug's updated conn. Use `fetch/2` when `body_params` (or GET/DELETE
  `query_params`) are unfetched. Invalid JSON and non-object JSON raise; code
  that needs a controlled 400/413 response should use `fetch/2`.
  """
  @spec read(Plug.Conn.t()) :: map()
  def read(%Plug.Conn{method: method, query_params: %Plug.Conn.Unfetched{}})
      when method in ["GET", "DELETE"] do
    raise ArgumentError,
          "query params are unfetched; use Dstar.Signals.fetch/2 and thread its returned conn"
  end

  def read(%Plug.Conn{} = conn) do
    result =
      cond do
        query_signals?(conn) ->
          decode_query_signals(conn.query_params, @default_max_bytes)

        match?(%Plug.Conn.Unfetched{}, conn.body_params) ->
          raise ArgumentError,
                "body params are unfetched; use Dstar.Signals.fetch/2 and thread its returned conn"

        true ->
          body_signals(conn.body_params)
      end

    case result do
      {:ok, signals} -> signals
      {:error, reason} -> raise ArgumentError, invalid_message(reason, conn)
    end
  end

  @doc """
  Sends a controlled plain-text response for a `fetch/2` error.

  Oversized payloads receive 413; every other input failure receives 400.
  This is safe to call before starting SSE.
  """
  @spec send_error(Plug.Conn.t(), fetch_error()) :: Plug.Conn.t()
  def send_error(conn, :too_large), do: send_input_error(conn, 413, "Signal payload too large")
  def send_error(conn, _reason), do: send_input_error(conn, 400, "Invalid signal payload")

  @doc """
  Patches signals on the client by sending an SSE event.

  A `nil` value removes the signal, and elements already bound to it keep
  what they showed and stop updating. To hide or clear something, patch an
  empty value such as `""`. See `remove_signals/3`.

  ## Options

  - `:only_if_missing` - Only patch signals that don't exist on the client (default: false)
  - `:event_id` - Event ID for client tracking
  - `:retry` - Retry duration in milliseconds

  Any other option raises `ArgumentError`.

  ## Example

      conn
      |> Dstar.Signals.patch(%{count: 42})
      |> Dstar.Signals.patch(%{message: "Hello"}, only_if_missing: true)

  """
  @spec patch(Plug.Conn.t(), map(), [
          {:only_if_missing, boolean()}
          | {:event_id, String.Chars.t()}
          | {:retry, non_neg_integer()}
        ]) :: Plug.Conn.t()
  def patch(conn, signals, opts \\ []) when is_map(signals) do
    Options.reject_unknown!(opts, "Dstar.Signals.patch/3", @patch_opts)
    send_patch(conn, Jason.encode!(signals), opts)
  end

  @doc """
  Patches signals using a raw JSON string.

  Multi-line JSON is sent as one `data: signals <line>` per line, which the
  client reassembles into a single payload.

  Accepts the options of `patch/3`: `:only_if_missing`, `:event_id` and
  `:retry`. Any other option raises `ArgumentError`.

  ## Example

      conn
      |> Dstar.Signals.patch_raw(~s({"count": 42}))

  """
  @spec patch_raw(Plug.Conn.t(), String.t(), [
          {:only_if_missing, boolean()}
          | {:event_id, String.Chars.t()}
          | {:retry, non_neg_integer()}
        ]) :: Plug.Conn.t()
  def patch_raw(conn, json, opts \\ []) when is_binary(json) do
    Options.reject_unknown!(opts, "Dstar.Signals.patch_raw/3", @patch_opts)
    send_patch(conn, json, opts)
  end

  @doc """
  Formats a signals patch as an SSE event string (for stateless responses).

  Produces the event `patch/3` sends, and accepts the same options:
  `:only_if_missing`, `:event_id` and `:retry`. Any other option raises
  `ArgumentError`.

  ## Example

      format_patch(%{count: 42})
      # => "event: datastar-patch-signals\\ndata: signals {\\"count\\":42}\\n\\n"

  """
  @spec format_patch(map(), [
          {:only_if_missing, boolean()}
          | {:event_id, String.Chars.t()}
          | {:retry, non_neg_integer()}
        ]) :: String.t()
  def format_patch(signals, opts \\ []) when is_map(signals) do
    Options.reject_unknown!(opts, "Dstar.Signals.format_patch/2", @patch_opts)
    format(signals, opts)
  end

  @doc """
  Removes signals from the browser's signal store. The page does not change.

  Accepts a single dot-notated path string or a list of paths. Each path is
  sent as `null`, exactly as `patch/3` sends a `nil` value, and Datastar
  deletes a signal that is patched to `null`.

  ## What the user sees

  Datastar deletes the signal without telling the elements that read it.
  Seen in a browser on Datastar v1.0.0 and v1.0.5:

  - An element bound to the signal with `data-show`, `data-text`,
    `data-class`, `data-attr` or `data-bind` keeps what it showed. An alert
    stays visible, a text keeps its last value, an input keeps its content.
  - The element stops following the signal. A later patch to the same path
    creates a new signal that the element does not read, so the new value
    does not appear either.
  - A `data-bind` input stops writing as well. What the user types after the
    removal is not in the next request, until a patch creates the signal
    again.
  - The signal is no longer sent with requests.

  This holds for a top-level signal, a nested one and a whole parent, and
  whether the signal was declared with `data-signals` or created by a patch.

  An element catches up only when its expression runs again for another
  reason: another signal in the same expression changes, or a patch replaces
  the element (`mode: :replace`; a morph of the same element is not enough).
  It then reads the removed signal as `""`. A removed parent reads as `""`
  too, so `data-text="$user.name"` shows the word `undefined`.

  To hide or clear something on screen, patch an empty value instead:

      # Hides data-show="$error" and empties data-text="$error"
      conn |> patch(%{error: ""})

  Use the empty value of the signal's type: `""` for text, `false` for a
  flag, `0` for a count. Keep `remove_signals/3` for a signal that no element
  on the page reads, to stop it being sent with later requests.

  ## Examples

      # Remove a single signal
      conn |> remove_signals("user.profile.theme")

      # Remove multiple signals with shared prefix
      conn |> remove_signals(["user.name", "user.email"])

      # Remove top-level signal
      conn |> remove_signals("count")

  ## Overlapping paths

  Removing a signal removes everything nested under it, so when a list names
  both a signal and one of its descendants, the ancestor wins. The order of
  the list does not matter, and neither do duplicates:

      # Both send {"user": null}
      conn |> remove_signals(["user", "user.name"])
      conn |> remove_signals(["user.name", "user"])

  ## Options

  - `:only_if_missing` - With `true`, nothing is removed: Datastar skips a
    `null` value in that mode (default: false)
  - `:event_id` - Event ID for client tracking
  - `:retry` - Retry duration in milliseconds

  Any other option raises `ArgumentError`.

  ## Path validation

  Raises `ArgumentError` on a path that is not a string, is empty, starts or
  ends with a dot, or contains consecutive dots — each of the last three
  would otherwise produce a signal name with an empty segment.

  """
  @spec remove_signals(Plug.Conn.t(), String.t() | [String.t()], [
          {:only_if_missing, boolean()}
          | {:event_id, String.Chars.t()}
          | {:retry, non_neg_integer()}
        ]) :: Plug.Conn.t()
  def remove_signals(conn, paths, opts \\ []) when is_binary(paths) or is_list(paths) do
    Options.reject_unknown!(opts, "Dstar.Signals.remove_signals/3", @patch_opts)
    send_patch(conn, Jason.encode!(paths_to_nil_map(paths)), opts)
  end

  @doc """
  Signals that a collection changed, without saying how.

  Patches `nudges.<key>` with a fresh integer. Tabs watching that signal
  (see `Dstar.Actions.on_nudge/2`) re-run their own load action, which
  carries *their* current filter/sort/page signals — so every tab gets a
  view correct for that tab. This is the default for any list that is
  filtered, sorted or paginated; the stream is one-way and cannot learn a
  tab's view state after connect. See the
  [Live collections](live-collections.html) guide.

  The value is `System.unique_integer([:positive, :monotonic])`. The client
  only fires its handler when a signal's value actually *changes*, so
  re-sending a constant would be a silent no-op.

  `key` is a single signal path segment: `~r/^[a-zA-Z0-9_]+$/`.

  ## Options

  - `:only_if_missing` - With `true`, a tab that already has `nudges.<key>`
    ignores the nudge, because Datastar skips a signal that exists
    (default: false)
  - `:event_id` - Event ID for client tracking
  - `:retry` - Retry duration in milliseconds

  Any other option raises `ArgumentError`.

  ## Example

      def handle_info({:posts_changed, _}, conn), do: nudge(conn, "posts")

  """
  @spec nudge(Plug.Conn.t(), String.t() | atom(), [
          {:only_if_missing, boolean()}
          | {:event_id, String.Chars.t()}
          | {:retry, non_neg_integer()}
        ]) :: Plug.Conn.t()
  def nudge(conn, key, opts \\ []) do
    Options.reject_unknown!(opts, "Dstar.Signals.nudge/3", @patch_opts)
    key = nudge_key!(key)
    signals = %{nudges: %{key => System.unique_integer([:positive, :monotonic])}}
    send_patch(conn, Jason.encode!(signals), opts)
  end

  @doc false
  # Shared by Dstar.Actions.on_nudge/2 so both halves reject the same keys.
  def nudge_key!(key) when is_atom(key), do: nudge_key!(Atom.to_string(key))

  def nudge_key!(key) when is_binary(key) do
    unless Regex.match?(@nudge_key_format, key) do
      raise ArgumentError,
            "nudge key must be a single signal path segment matching " <>
              "#{inspect(@nudge_key_format)}, got: #{inspect(key)}"
    end

    key
  end

  @doc """
  Formats a signal removal as an SSE event string (for stateless responses).

  Paths are validated and overlapping paths resolved as in `remove_signals/3`.
  The browser treats the event the same way: the signals leave the store, and
  elements bound to them keep what they showed and stop updating. See "What
  the user sees" in `remove_signals/3`.

  Accepts the options of `remove_signals/3`: `:only_if_missing`, `:event_id`
  and `:retry`. Any other option raises `ArgumentError`.

  ## Examples

      format_remove("user.profile")
      # => "event: datastar-patch-signals\\ndata: signals {\\"user\\":{\\"profile\\":null}}\\n\\n"

      format_remove(["user.a", "user.b"])
      # => "event: datastar-patch-signals\\ndata: signals {\\"user\\":{\\"a\\":null,\\"b\\":null}}\\n\\n"

  """
  @spec format_remove(String.t() | [String.t()], [
          {:only_if_missing, boolean()}
          | {:event_id, String.Chars.t()}
          | {:retry, non_neg_integer()}
        ]) :: String.t()
  def format_remove(paths, opts \\ []) when is_binary(paths) or is_list(paths) do
    Options.reject_unknown!(opts, "Dstar.Signals.format_remove/2", @patch_opts)
    format(paths_to_nil_map(paths), opts)
  end

  # Private helpers

  # The public functions check their options, then build the event here, so a
  # function that forwards to another does not check twice.
  defp send_patch(conn, json, opts) do
    SSE.send_datastar!(conn, @event_type, data_lines(json, opts), opts)
  end

  defp format(signals, opts) do
    SSE.format_datastar(@event_type, data_lines(Jason.encode!(signals), opts), opts)
  end

  defp data_lines(json, opts), do: signal_fields(json, Keyword.get(opts, :only_if_missing, false))
  defp signal_fields(json, false), do: [{"signals", json}]
  defp signal_fields(json, true), do: [{"onlyIfMissing", "true"}, {"signals", json}]

  defp send_input_error(conn, status, body) do
    conn
    |> Plug.Conn.put_resp_content_type("text/plain")
    |> Plug.Conn.send_resp(status, body)
    |> Plug.Conn.halt()
  end

  defp query_signals?(conn) do
    conn.method == "GET" or
      (conn.method == "DELETE" and Map.has_key?(conn.query_params, @datastar_key))
  end

  defp with_conn({status, value}, conn), do: {status, value, conn}

  defp fetch_body_signals(%Plug.Conn{body_params: %Plug.Conn.Unfetched{}} = conn, max_bytes),
    do: read_raw_body(conn, max_bytes, max_bytes, [])

  defp fetch_body_signals(conn, _max_bytes), do: with_conn(body_signals(conn.body_params), conn)

  # Plug.Parsers wraps a non-object JSON document under `_json` so it can
  # merge params. Datastar never sends underscore-prefixed signals, so that
  # shape is "not an object" — also when RenameCsrfParam has added
  # `_csrf_token` beside it. `_json` next to real signal keys is an object.
  defp body_signals(%{"_json" => _} = body_params) do
    if body_params |> Map.delete("_csrf_token") |> map_size() == 1,
      do: {:error, :not_an_object},
      else: {:ok, body_params}
  end

  defp body_signals(body_params) when is_map(body_params), do: {:ok, body_params}
  defp body_signals(_body_params), do: {:error, :not_an_object}

  defp decode_query_signals(params, max_bytes) do
    case Map.fetch(params, @datastar_key) do
      :error -> {:ok, %{}}
      {:ok, json} -> decode_payload(json, max_bytes)
    end
  end

  defp read_raw_body(conn, max_bytes, remaining, chunks) do
    read_opts = [length: remaining, read_length: remaining]

    case Plug.Conn.read_body(conn, read_opts) do
      {:ok, chunk, conn} ->
        if byte_size(chunk) > remaining do
          {:error, :too_large, conn}
        else
          decode_raw_body([chunks, chunk], conn, max_bytes)
        end

      {:more, "", conn} ->
        {:error, {:read_body, :no_progress}, conn}

      {:more, chunk, conn} ->
        chunk_size = byte_size(chunk)

        if chunk_size >= remaining do
          {:error, :too_large, conn}
        else
          read_raw_body(conn, max_bytes, remaining - chunk_size, [chunks, chunk])
        end

      {:error, reason} ->
        {:error, {:read_body, reason}, conn}
    end
  end

  defp decode_raw_body(chunks, conn, max_bytes) do
    result =
      case IO.iodata_to_binary(chunks) do
        "" -> {:ok, %{}}
        body -> decode_payload(body, max_bytes)
      end

    case result do
      {:ok, signals} -> {:ok, signals, %{conn | body_params: signals}}
      {:error, reason} -> {:error, reason, conn}
    end
  end

  defp decode_payload("", _max_bytes), do: {:error, :malformed}

  defp decode_payload(json, max_bytes) when is_binary(json) do
    if byte_size(json) > max_bytes do
      {:error, :too_large}
    else
      case Jason.decode(json) do
        {:ok, signals} when is_map(signals) -> {:ok, signals}
        {:ok, _json} -> {:error, :not_an_object}
        {:error, _reason} -> {:error, :malformed}
      end
    end
  end

  defp decode_payload(_payload, _max_bytes), do: {:error, :not_an_object}

  defp invalid_message(reason, conn) do
    "invalid signal payload (#{inspect(reason)}) for #{conn.method}; " <>
      "use Dstar.Signals.fetch/2 for a controlled error response"
  end

  defp paths_to_nil_map(paths) do
    Enum.reduce(List.wrap(paths), %{}, fn path, acc ->
      validate_path!(path)
      put_removal(acc, String.split(path, "."))
    end)
  end

  # An ancestor wins over its descendants whatever the order: a leaf replaces
  # any subtree already built under it, and a path that reaches a key already
  # set to nil stops there.
  defp put_removal(map, [key]), do: Map.put(map, key, nil)

  defp put_removal(map, [key | rest]) do
    case map do
      %{^key => nil} -> map
      %{^key => subtree} -> Map.put(map, key, put_removal(subtree, rest))
      %{} -> Map.put(map, key, put_removal(%{}, rest))
    end
  end

  defp validate_path!(path) when not is_binary(path) do
    raise ArgumentError, "Signal path must be a string, got: #{inspect(path)}"
  end

  defp validate_path!(path) do
    cond do
      path == "" ->
        raise ArgumentError, "Signal path cannot be empty"

      String.starts_with?(path, ".") ->
        raise ArgumentError, "Signal path cannot start with a dot: #{inspect(path)}"

      String.ends_with?(path, ".") ->
        raise ArgumentError, "Signal path cannot end with a dot: #{inspect(path)}"

      String.contains?(path, "..") ->
        raise ArgumentError, "Signal path cannot contain consecutive dots: #{inspect(path)}"

      true ->
        :ok
    end
  end
end
