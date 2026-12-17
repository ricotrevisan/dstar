defmodule Dstar do
  @moduledoc """
  Datastar SSE helpers for Elixir/Phoenix.

  This module is the functional core's front door: SSE connection
  management, signal patching, DOM element patching and action expressions,
  as plain functions over a `Plug.Conn`. It needs only `plug` and `jason`
  and starts no processes.

  `Dstar.Page`, `Dstar.Component` and `Dstar.Router` are the optional page
  layer on top, which needs Phoenix and Phoenix LiveView. The only process in
  the package is `Dstar.Utility.StreamRegistry`, and it is opt-in.

  ## Quick Example

      def increment(conn, _params) do
        signals = Dstar.read_signals(conn)
        count = signals["count"] || 0

        Dstar.patch_signals(conn, %{count: count + 1})
      end

  The first signal or element patch opens SSE on an unhalted, unset conn
  with status `nil` or `200`. This includes helpers that emit patches, such
  as `execute_script/3`. Authorize first and keep using the returned conn.

  ## Options

  Every function that takes options accepts the keys its docs list and raises
  `ArgumentError` on any other, so a misspelt key such as `selectr:` or
  `max_byte:` cannot pass silently. The message names the function that
  checked, the keys it rejected and the keys it accepts. The functions here
  hand their options to the module that does the work, so the message names
  that module's function: `Dstar.patch_elements/3` reports as
  `Dstar.Elements.patch/3`.

  ## Modules

  - `Dstar.SSE` — Open SSE connections, send raw events
  - `Dstar.Stream` — Open a long-lived stream and own its receive loop
  - `Dstar.Signals` — Read signals from requests, patch signals on the client
  - `Dstar.Elements` — Patch and remove DOM elements
  - `Dstar.Actions` — Generate `@post(...)` expressions for Datastar attributes
  - `Dstar.Scripts` — Run JavaScript, redirect and log on the client
  - `Dstar.Plugs.Dispatch` — Optional dynamic event dispatch plug
  - `Dstar.Plugs.RenameCsrfParam` — CSRF token compatibility plug
  """

  @doc """
  Starts an SSE connection on the given Plug conn.

  Sets content type to `text/event-stream`, disables caching,
  and initiates a chunked response. Returns the conn. Use this to send
  headers before waiting for data or sending raw SSE events. Datastar
  patches start SSE automatically; do not call `start/1` after a patch.

  ## Example

      conn = Dstar.start(conn)

  """
  @spec start(Plug.Conn.t()) :: Plug.Conn.t()
  defdelegate start(conn), to: Dstar.SSE

  @doc """
  Starts an SSE stream with per-tab deduplication.

  Requires `Dstar.Utility.StreamRegistry` in your supervision tree and a
  `tabId` signal in your root layout. A usable `tabId` is claimed atomically
  before SSE starts. Claim failure returns a halted, plain-text 503 conn; it
  never starts an undeduplicated keyed stream. Missing/invalid `tabId` is the
  intentional unkeyed fallback.

  Prefer `Dstar.Stream.open/2` with `key:` in plain controllers — it returns
  `{:ok, conn}` / `{:error, conn}` and `Dstar.Stream.run/2` handles takeover and
  release. Hand-rolled loops that own their `receive` must check `conn.halted`
  before subscribing/looping and call
  `Dstar.Utility.StreamRegistry.release(conn)` during teardown. See that
  module's docs for setup.

  ## Options

  - `:max_bytes` — limit for reading the signals (see `fetch_signals/2`).
  - `:claim_timeout` — how long to wait for the registry to answer the
    claim, in ms (default 5000). When it runs out, the claim fails with the
    503 above.

  Any other option raises `ArgumentError`.

  ## Example

      conn = Dstar.start_stream(conn, current_user.id)

  """
  @spec start_stream(Plug.Conn.t(), term(), [
          {:max_bytes, pos_integer()} | {:claim_timeout, pos_integer()}
        ]) :: Plug.Conn.t()
  defdelegate start_stream(conn, scope_key, opts \\ []), to: Dstar.Utility.StreamRegistry

  @doc """
  Checks if an SSE connection is still open.

  Returns `{:ok, conn}` if open, `{:error, conn}` if closed.
  Useful in streaming loops to detect disconnections.

  ## Example

      case Dstar.check_connection(conn) do
        {:ok, conn} -> stream_loop(conn)
        {:error, _} -> :ok
      end

  """
  @spec check_connection(Plug.Conn.t()) :: {:ok, Plug.Conn.t()} | {:error, Plug.Conn.t()}
  defdelegate check_connection(conn), to: Dstar.SSE

  @doc """
  Safely fetches Datastar signals and returns the updated Plug conn.

  Use this for plain Plug conns whose body has not already been parsed. It
  accepts JSON objects only and bounds raw/query payloads with `:max_bytes`,
  the only option. Any other raises `ArgumentError`. See
  `Dstar.Signals.fetch/2`.

      case Dstar.fetch_signals(conn, max_bytes: 64_000) do
        {:ok, signals, conn} -> handle(conn, signals)
        {:error, reason, conn} -> Dstar.Signals.send_error(conn, reason)
      end
  """
  @spec fetch_signals(Plug.Conn.t(), [{:max_bytes, pos_integer()}]) ::
          {:ok, map(), Plug.Conn.t()} | {:error, Dstar.Signals.fetch_error(), Plug.Conn.t()}
  def fetch_signals(conn, opts \\ []), do: Dstar.Signals.fetch(conn, opts)

  @doc """
  Reads already-fetched Datastar signals as a map.

  `Plug.Parsers`/Phoenix body params and already-fetched GET/DELETE query
  params work here. For an unfetched raw body, use `fetch_signals/2`; this
  convenience function cannot return the adapter-updated conn.
  """
  @spec read_signals(Plug.Conn.t()) :: map()
  defdelegate read_signals(conn), to: Dstar.Signals, as: :read

  @doc """
  Patches signals on the client via SSE.

  A `nil` value removes the signal, and elements already bound to it keep
  what they showed and stop updating. To hide or clear something, patch an
  empty value such as `""`. See `remove_signals/3`.

  Accepts `:only_if_missing`, `:event_id` and `:retry`; any other option
  raises `ArgumentError`. See `Dstar.Signals.patch/3`.

  ## Example

      conn |> Dstar.patch_signals(%{count: 42})

  """
  @spec patch_signals(Plug.Conn.t(), map(), [
          {:only_if_missing, boolean()}
          | {:event_id, String.Chars.t()}
          | {:retry, non_neg_integer()}
        ]) :: Plug.Conn.t()
  def patch_signals(conn, signals, opts \\ []) do
    Dstar.Signals.patch(conn, signals, opts)
  end

  @doc """
  Removes signals from the browser's signal store. The page does not change.

  Elements already bound to a removed signal (`data-show`, `data-text`,
  `data-class`, `data-attr`, `data-bind`) keep what they showed and stop
  updating, even when the signal is patched again later. To hide or clear
  something on screen, patch an empty value instead:
  `Dstar.patch_signals(conn, %{error: ""})`. Use this function for a signal
  that no element on the page reads. `Dstar.Signals.remove_signals/3` has the
  details.

  Accepts a single path string or list of dot-notated paths. When a list
  names a signal and one of its descendants, the ancestor wins whatever the
  order.

  Accepts `:only_if_missing`, `:event_id` and `:retry`; any other option
  raises `ArgumentError`.

  ## Examples

      conn |> Dstar.remove_signals("user.profile.theme")
      conn |> Dstar.remove_signals(["user.name", "user.email"])

  """
  @spec remove_signals(Plug.Conn.t(), String.t() | [String.t()], [
          {:only_if_missing, boolean()}
          | {:event_id, String.Chars.t()}
          | {:retry, non_neg_integer()}
        ]) :: Plug.Conn.t()
  def remove_signals(conn, paths, opts \\ []) do
    Dstar.Signals.remove_signals(conn, paths, opts)
  end

  @doc """
  Patches a DOM element on the client via SSE.

  Takes a `:selector`, or — with no selector — targets by the `id` on each
  top-level element of `html`.

  Accepts `:selector`, `:mode`, `:namespace`, `:use_view_transitions`,
  `:event_id` and `:retry`; any other option raises `ArgumentError`. See
  `Dstar.Elements.patch/3` for what each does.

  ## Examples

      conn |> Dstar.patch_elements("<span id=\\"count\\">42</span>", selector: "#count")

      # No selector: targets the element whose id is "count"
      conn |> Dstar.patch_elements("<span id=\\"count\\">42</span>")

  """
  @spec patch_elements(
          Plug.Conn.t(),
          String.t() | Phoenix.HTML.safe() | Phoenix.HTML.Safe.t() | nil,
          [
            {:selector, String.t()}
            | {:mode,
               :outer | :inner | :remove | :replace | :prepend | :append | :before | :after}
            | {:namespace, :html | :svg | :mathml}
            | {:use_view_transitions, boolean()}
            | {:event_id, String.Chars.t()}
            | {:retry, non_neg_integer()}
          ]
        ) :: Plug.Conn.t()
  defdelegate patch_elements(conn, html, opts \\ []), to: Dstar.Elements, as: :patch

  @doc """
  Removes DOM elements on the client via SSE.

  Always removes the elements matching `selector`. Accepts `:namespace`,
  `:use_view_transitions`, `:event_id` and `:retry`; passing `:selector` or
  `:mode` raises `ArgumentError`, and so does any other option. Use
  `patch_elements/3` to choose the selector and mode yourself. See
  `Dstar.Elements.remove/3`.

  ## Example

      conn |> Dstar.remove_elements("#old-item")

  """
  @spec remove_elements(Plug.Conn.t(), String.t(), [
          {:namespace, :html | :svg | :mathml}
          | {:use_view_transitions, boolean()}
          | {:event_id, String.Chars.t()}
          | {:retry, non_neg_integer()}
        ]) :: Plug.Conn.t()
  def remove_elements(conn, selector, opts \\ []) do
    Dstar.Elements.remove(conn, selector, opts)
  end

  @doc """
  Appends an element as the last child of a container, via SSE.

  Always appends to `container`. Accepts `:namespace`,
  `:use_view_transitions`, `:event_id` and `:retry`; passing `:selector` or
  `:mode` raises `ArgumentError`, and so does any other option. Use
  `patch_elements/3` to choose the selector and mode yourself. See
  `Dstar.Elements.append/4`.

  ## Example

      conn |> Dstar.append_elements(post_row(%{post: post}), "#posts")

  """
  @spec append_elements(
          Plug.Conn.t(),
          String.t() | Phoenix.HTML.safe() | Phoenix.HTML.Safe.t(),
          String.t(),
          [
            {:namespace, :html | :svg | :mathml}
            | {:use_view_transitions, boolean()}
            | {:event_id, String.Chars.t()}
            | {:retry, non_neg_integer()}
          ]
        ) :: Plug.Conn.t()
  def append_elements(conn, html, container, opts \\ []) do
    Dstar.Elements.append(conn, html, container, opts)
  end

  @doc """
  Morphs the element whose DOM id matches the root of `html`, via SSE.

  Dropped by the client if this tab has no element with that id — see
  `Dstar.Elements.upsert/3`.

  Always targets by id with an outer morph. Accepts `:namespace`,
  `:use_view_transitions`, `:event_id` and `:retry`; passing `:selector` or
  `:mode` raises `ArgumentError`, and so does any other option. Use
  `patch_elements/3` to choose the selector and mode yourself.

  ## Example

      conn |> Dstar.upsert_elements(post_row(%{post: post}))

  """
  @spec upsert_elements(Plug.Conn.t(), String.t() | Phoenix.HTML.safe() | Phoenix.HTML.Safe.t(), [
          {:namespace, :html | :svg | :mathml}
          | {:use_view_transitions, boolean()}
          | {:event_id, String.Chars.t()}
          | {:retry, non_neg_integer()}
        ]) :: Plug.Conn.t()
  def upsert_elements(conn, html, opts \\ []) do
    Dstar.Elements.upsert(conn, html, opts)
  end

  @doc """
  Signals that a collection changed, so each tab reloads it with its own
  filter/sort/page signals.

  Accepts `:only_if_missing`, `:event_id` and `:retry`; any other option
  raises `ArgumentError`. See `Dstar.Signals.nudge/3`.

  ## Example

      conn |> Dstar.nudge("posts")

  """
  @spec nudge(Plug.Conn.t(), String.t() | atom(), [
          {:only_if_missing, boolean()}
          | {:event_id, String.Chars.t()}
          | {:retry, non_neg_integer()}
        ]) :: Plug.Conn.t()
  def nudge(conn, key, opts \\ []) do
    Dstar.Signals.nudge(conn, key, opts)
  end

  # ── HTTP verb helpers ─────────────────────────────────────────────────

  @doc """
  Generates a `@post(...)` expression for Datastar attributes.

  ## Examples

      Dstar.post(MyAppWeb.CounterHandler, "increment")
      # => ~s|@post("/ds/my_app_web-counter_handler/increment")|

      expression = Dstar.post("increment")
      # The `$_dstar_module` signal is percent-encoded at runtime.
      String.contains?(expression, "encodeURIComponent")
      # => true

  Event and module values are percent-encoded as one route segment. Exact empty
  and dot segments are rejected. In the module form, `:prefix` must be a local
  absolute application path beginning with one `/`; `:module` on the dynamic
  form is a literal module override, not JavaScript or a signal name.

  Those are the only options: `:prefix` for `post(module, event_name, opts)`
  and `:module` for `post(event_name, opts)`. Any other key raises
  `ArgumentError`. See `Dstar.Actions.post/2`.

  """
  @spec post(module(), String.t()) :: String.t()
  @spec post(String.t(), [{:module, String.t()}]) :: String.t()
  defdelegate post(module_or_name, name_or_opts \\ []), to: Dstar.Actions

  @spec post(module(), String.t(), [{:prefix, String.t()}]) :: String.t()
  defdelegate post(module, event_name, opts), to: Dstar.Actions

  @doc """
  Generates a `@get(...)` expression for Datastar attributes.
  See `Dstar.post/2` for usage — same API, different HTTP verb.
  """
  @spec get(module(), String.t()) :: String.t()
  @spec get(String.t(), [{:module, String.t()}]) :: String.t()
  defdelegate get(module_or_name, name_or_opts \\ []), to: Dstar.Actions

  @spec get(module(), String.t(), [{:prefix, String.t()}]) :: String.t()
  defdelegate get(module, event_name, opts), to: Dstar.Actions

  @doc """
  Generates a `@put(...)` expression for Datastar attributes.
  See `Dstar.post/2` for usage — same API, different HTTP verb.
  """
  @spec put(module(), String.t()) :: String.t()
  @spec put(String.t(), [{:module, String.t()}]) :: String.t()
  defdelegate put(module_or_name, name_or_opts \\ []), to: Dstar.Actions

  @spec put(module(), String.t(), [{:prefix, String.t()}]) :: String.t()
  defdelegate put(module, event_name, opts), to: Dstar.Actions

  @doc """
  Generates a `@patch(...)` expression for Datastar attributes.
  See `Dstar.post/2` for usage — same API, different HTTP verb.
  """
  @spec patch(module(), String.t()) :: String.t()
  @spec patch(String.t(), [{:module, String.t()}]) :: String.t()
  defdelegate patch(module_or_name, name_or_opts \\ []), to: Dstar.Actions

  @spec patch(module(), String.t(), [{:prefix, String.t()}]) :: String.t()
  defdelegate patch(module, event_name, opts), to: Dstar.Actions

  @doc """
  Generates a `@delete(...)` expression for Datastar attributes.
  See `Dstar.post/2` for usage — same API, different HTTP verb.
  """
  @spec delete(module(), String.t()) :: String.t()
  @spec delete(String.t(), [{:module, String.t()}]) :: String.t()
  defdelegate delete(module_or_name, name_or_opts \\ []), to: Dstar.Actions

  @spec delete(module(), String.t(), [{:prefix, String.t()}]) :: String.t()
  defdelegate delete(module, event_name, opts), to: Dstar.Actions

  @doc """
  Encodes a value as a JavaScript literal for a Datastar expression
  attribute. See `Dstar.Actions.js_value/1`.

      <div data-signals:user_name={Dstar.js_value(@user.name)}>
  """
  @spec js_value(term()) :: String.t()
  defdelegate js_value(value), to: Dstar.Actions

  @doc """
  Executes JavaScript on the client by appending a script tag via SSE.

  Accepts `:auto_remove`, `:attributes`, `:event_id` and `:retry`; any other
  option raises `ArgumentError`. See `Dstar.Scripts.execute/3`.

  ## Example

      conn |> Dstar.execute_script("alert('Hello!')")

  """
  @spec execute_script(Plug.Conn.t(), String.t(), [
          {:auto_remove, boolean()}
          | {:attributes, %{optional(atom() | String.t()) => String.Chars.t()}}
          | {:event_id, String.Chars.t()}
          | {:retry, non_neg_integer()}
        ]) :: Plug.Conn.t()
  def execute_script(conn, script, opts \\ []) do
    Dstar.Scripts.execute(conn, script, opts)
  end

  @doc """
  Redirects the client to the given URL via JavaScript.

  Default destination policy is same-origin and path-absolute
  (`/workspaces`, `?x=1`, `#frag`). Off-origin `http`/`https` requires
  `external: true` or `allow: ["host"]`. See `Dstar.Scripts.redirect/3`.

  Accepts `:external` and `:allow`, and the options of `execute_script/3`:
  `:auto_remove`, `:attributes`, `:event_id` and `:retry`. Any other option
  raises `ArgumentError`.

  ## Example

      conn |> Dstar.redirect("/workspaces")
      conn |> Dstar.redirect("https://ok.example/docs", external: true)

  """
  @spec redirect(Plug.Conn.t(), String.t(), [
          {:external, boolean()}
          | {:allow, [String.t()]}
          | {:auto_remove, boolean()}
          | {:attributes, %{optional(atom() | String.t()) => String.Chars.t()}}
          | {:event_id, String.Chars.t()}
          | {:retry, non_neg_integer()}
        ]) :: Plug.Conn.t()
  def redirect(conn, url, opts \\ []) do
    Dstar.Scripts.redirect(conn, url, opts)
  end

  @doc """
  Logs a message to the browser console via SSE.

  Accepts `:level` (`:log`, `:warn`, `:error`, `:info` or `:debug`), and the
  options of `execute_script/3`: `:auto_remove`, `:attributes`, `:event_id`
  and `:retry`. Any other option raises `ArgumentError`. See
  `Dstar.Scripts.console_log/3`.

  ## Example

      conn |> Dstar.console_log("Debug info")

  """
  @spec console_log(Plug.Conn.t(), term(), [
          {:level, :log | :warn | :error | :info | :debug}
          | {:auto_remove, boolean()}
          | {:attributes, %{optional(atom() | String.t()) => String.Chars.t()}}
          | {:event_id, String.Chars.t()}
          | {:retry, non_neg_integer()}
        ]) :: Plug.Conn.t()
  def console_log(conn, message, opts \\ []) do
    Dstar.Scripts.console_log(conn, message, opts)
  end
end
