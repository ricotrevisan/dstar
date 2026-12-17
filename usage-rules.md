# Dstar Usage Rules

## Pages first

Prefer `use Dstar.Page` + `dstar/2` for new pages. Use `Dstar.Component` +
`dstar_components/2` for shared UI with colocated event handlers. Reach for
the functional core (`Dstar.*` on a conn) in plain controllers or custom plugs.

### Canonical example — full counter page

```elixir
# router.ex
import Dstar.Router
dstar "/counter", MyAppWeb.CounterPage
```

```elixir
defmodule MyAppWeb.CounterPage do
  use Dstar.Page

  # GET — load data, assign, render
  def mount(conn, _params) do
    assign(conn, count: 0, page_title: "Counter")
  end

  def render(assigns) do
    ~H"""
    <div data-signals:count={@count}>
      <h1 data-text="$count"></h1>
      <span id="history">—</span>
      <button data-on:click={event("increment")}>+1</button>
      <button data-on:click={event("reset")}>Reset</button>
    </div>
    """
  end

  # POST /counter/_event/<name> — SSE already started for you
  def handle_event(conn, "increment", signals) do
    count = (signals["count"] || 0) + 1

    conn
    |> patch_signals(%{count: count})
    |> patch(&history/1, last: "+1 → #{count}")
  end

  def handle_event(conn, "reset", _signals) do
    conn
    |> patch_signals(%{count: 0})
    |> patch(&history/1, last: "Reset")
    |> console_log("Counter reset")
  end

  # Colocated components — used by render/1 and by patches alike
  defp history(assigns) do
    ~H"""
    <span id="history">Last: {@last}</span>
    """
  end
end
```

Key rules:
- One module per page — no separate controller, HTML module, or template file.
- `event("name")` generates the `@post(...)` expression client-side; no path
  threading needed for path params. The name is encoded as one literal route
  segment; empty, `.` and `..` names are rejected.
- Page and component events are POST-only. `event/2` has no `:verb` option
  and raises `ArgumentError` for any verb other than `:post`, because
  `dstar/2` and `dstar_components/2` register only POST routes. For another
  method, define the route yourself and use `Dstar.get/2`, `Dstar.put/2`,
  `Dstar.patch/2` or `Dstar.delete/2`.
- The library calls `Dstar.start/1` before `handle_event/3` — do not call it
  again inside the handler. Optional `authorize/2` runs *before* that start
  and can return a normal 401/403.
- An event that no `handle_event/3` clause matches ends as an empty 200 SSE
  response and logs one warning; it does not raise. Add a catch-all clause
  to answer unknown events. A page without `handle_event/3` answers its
  event route with a plain-text 404 before SSE, as a page without
  `handle_connect/2` answers its stream route. Components and
  `Dstar.Plugs.Dispatch` handlers follow the same rule, but have sent
  nothing yet, so their unmatched event answers a plain-text 404.
- `dstar "/path", PageModule` is the *code* allowlist. It does not authorize
  the current user. `mount/2` runs only on GET; put session auth on the
  router pipeline and page/resource checks in `authorize/2`.

## Authorization

`dstar/2` registers three independent routes (GET render, POST stream,
POST `_event/:event`). Pipe them through the same authenticated pipeline
as the rest of the app — that covers GET, events, streams, and
`dstar_components/2`.

`mount/2` authorizes only its GET. A check performed only there does not
protect a direct event or stream POST, and those callbacks cannot return
a normal 401/403 once SSE has started.

```elixir
# router.ex
scope "/", MyAppWeb do
  pipe_through [:browser, :require_authenticated_user]

  dstar "/items", ItemPage
  dstar_components "/ds", [DetailDrawer]
end
```

```elixir
# page-local / resource-specific
def authorize(conn, {:event, "change_title:" <> id}) do
  case Items.fetch_for_user(conn.assigns.current_user, id) do
    {:ok, item} -> assign(conn, :item, item)
    :error ->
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
```

In component handlers, authorize the record before the first patch
or explicit `start/1` if you need a normal 401/403 — interpolating an id
into the event name is not an authorization check.

## What Dstar Is

Dstar is a **minimalist SSE library** providing pure functions over `Plug.Conn` to format and send Server-Sent Events for Datastar client-side framework.

**Not:** LiveView, PhoenixDatastar, a framework, or a state management system. The **functional core** has no processes, GenServers, supervision trees, behaviours, or macros — two deps: `plug` and `jason`. The page layer (`Dstar.Page`, `Dstar.Component`, `Dstar.Router`) adds one behaviour, one plug, and two router macros on top. It is entirely opt-in and needs `phoenix` and `phoenix_live_view` in your app. The only process in the package is `Dstar.Utility.StreamRegistry`, which is also opt-in: you add it to your supervision tree only for per-tab stream deduplication.

## Core Pattern

**Read → Process → Patch**

The first patch starts SSE on an unhalted, unset conn with status `nil` or
`200`. Use the returned conn for subsequent patches. Start explicitly for
raw SSE events or to send headers early. Claim keyed streams before patching.

```elixir
def handle_event(conn, _params) do
  signals = Dstar.read_signals(conn)  # Read input
  new_count = (signals["count"] || 0) + 1  # Process
  Dstar.patch_signals(conn, %{count: new_count})
end
```

This map-only form is for Phoenix/Plug pipelines where `Plug.Parsers` already
populated `body_params`. A plain Plug that owns the raw body must thread the
updated conn:

```elixir
case Dstar.fetch_signals(conn, max_bytes: 64_000) do
  {:ok, signals, conn} ->
    Dstar.patch_signals(conn, process(signals))

  {:error, reason, conn} ->
    Dstar.Signals.send_error(conn, reason)
end
```

Signal JSON must be an object. Malformed/non-object input is a 400; oversized
input is a 413. Raw bodies and GET/DELETE `datastar` JSON use the same byte
limit before decoding (a DELETE without `datastar` reads its JSON body). Configure `Plug.Parsers` with bounded `:length` and
`:read_length` (at or below Dstar's limit); after parsing, the original byte
size is unavailable. Page and Dispatch default to 1,000,000 bytes and accept
`:max_signal_bytes`.

## Core API

All functions in `Dstar` module:

Every function that takes options raises `ArgumentError` on a key it does not accept, so a misspelt `selectr:` or `max_byte:` fails instead of being ignored. The option lists below are complete. The same holds for `use Dstar.Page` (`:idle_check`, `:max_signal_bytes`; checked at compile time), `use Dstar.Component` (no options), `Dstar.Plugs.Dispatch` (`:modules`, `:max_signal_bytes`) and `Dstar.Plugs.RenameCsrfParam` (`:from`, `:datastar_param`, `:max_bytes`), which check in `init/1`.

### Connection

- **`Dstar.start(conn)`** — Opens SSE connection (chunked, text/event-stream)
- **`Dstar.Stream.open(conn, opts \\ [])` / `Dstar.Stream.run(conn, opts \\ [])`** — Opens a (optionally `key:`-deduplicated) stream and owns its receive loop via `:connect`/`:info`/`:replaced`/`:disconnect` callbacks; preferred for plain controllers
  - `open` opts: `:key`, and for a keyed stream `:max_bytes` and `:claim_timeout`
  - `run` opts: the callbacks `:connect`, `:info`, `:replaced`, `:disconnect`, and `:idle_check`. `:info` and `:replaced` return the conn or `{:halt, conn}`
- **`Dstar.start_stream(conn, scope_key, opts \\ [])`** — Atomically claims a per-tab keyed stream, or returns a halted non-SSE 503 on keyed claim failure; missing/invalid `tabId` is the intentional unkeyed fallback
  - Opts: `:max_bytes`, `:claim_timeout` (ms to wait for the claim, default 5000)
- **`Dstar.check_connection(conn)`** — Tests if SSE connection is still open. Returns `{:ok, conn}` if active, `{:error, conn}` if closed. Useful for detecting disconnections in streaming loops

### Signals

- **`Dstar.fetch_signals(conn, opts \\ [])`** — Safely fetches object-only signals and returns the updated conn; `:max_bytes`, the only option, bounds raw/query JSON
- **`Dstar.read_signals(conn)`** — Map-only convenience for already-fetched body/query params
- **`Dstar.patch_signals(conn, signals, opts \\ [])`** — Sends datastar-patch-signals event
  - Opts: `:only_if_missing`, `:event_id`, `:retry`
  - To hide or clear what an element shows, patch an empty value: `%{error: ""}`, not `%{error: nil}`
  - A `nil` value removes the signal from the browser's store, with everything under it: `%{user: %{token: nil}}`. There is no `remove_signals` function. The page does not change: an element bound to a removed signal (`data-show`, `data-text`, `data-class`, `data-attr`, `data-bind`) keeps what it showed and stops updating, even when the signal is patched again, and a `data-bind` input stops sending what is typed. Patch `nil` only for a signal no element reads

### DOM Manipulation

- **`Dstar.patch_elements(conn, html, opts \\ [])`** — Sends datastar-patch-elements event
  - Opts: `:selector` (optional; without it, each top-level element of `html` is targeted by its `id`), `:mode` (`:outer`/`:inner`/`:append`/`:prepend`/`:before`/`:after`/`:replace`/`:remove`), `:namespace` (`:html`/`:svg`/`:mathml`), `:use_view_transitions`, `:view_transition_selector` (CSS selector for the one element the view transition is scoped to; sent only with `use_view_transitions: true`; needs Datastar v1.0.2 or later, and an older client ignores it and transitions the whole document), `:event_id`, `:retry`
- **`Dstar.remove_elements(conn, selector, opts \\ [])`** — Removes the elements matching `selector`
  - Opts: `:namespace` (sent, but changes nothing on a removal), `:use_view_transitions`, `:view_transition_selector`, `:event_id`, `:retry`
- **`Dstar.append_elements(conn, html, container, opts \\ [])`** — Appends `html` as the last child of `container`
- **`Dstar.upsert_elements(conn, html, opts \\ [])`** — Morphs the element whose id matches the root of `html`
  - Opts for both: `:namespace`, `:use_view_transitions`, `:view_transition_selector`, `:event_id`, `:retry`
- `remove_elements`, `append_elements` and `upsert_elements` raise `ArgumentError` when given `:selector` or `:mode`. Use `patch_elements/3` to choose them.

### Scripts & Actions

- **`Dstar.execute_script(conn, script, opts \\ [])`** — Executes JS on client
  - Opts: `:auto_remove`, `:attributes` (map of script tag attributes, e.g. `%{type: "module"}`), `:event_id`, `:retry`
- **`Dstar.redirect(conn, url, opts \\ [])`** — Client-side redirect.
  Default destination policy is same-origin path-absolute (`/path`, `?q`, `#frag`).
  Rejects `javascript:`/`data:`/`vbscript:` (any case, including
  whitespace/control-obfuscated forms), protocol-relative URLs, URLs with
  userinfo, and off-origin `http`/`https`. Opt in with `external: true` or
  `allow: ["host"]`. `Jason.encode!/1` prevents JS string breakout, not a
  dangerous destination. Also takes the opts of `execute_script`.
- **`Dstar.console_log(conn, message, opts \\ [])`** — Browser console output
  - `message` is encoded as data with `Dstar.js_value/1` (any
    `Jason`-encodable value), so user input in it cannot run as script.
  - Opts: `:level` (`:log`/`:warn`/`:error`/`:info`/`:debug`), and the opts of `execute_script`

### HTTP Verb Helpers

- **`Dstar.post(module, event_name)`** — Generates `@post("/ds/:module/:event")` for attributes.
- **`Dstar.post(module, event_name, opts)`** — `:prefix` is a local absolute app path beginning with one `/`; relative, protocol-relative, cross-origin, dot-segment, query, fragment, backslash, and control-containing, malformed-percent, and non-UTF-8 prefixes are rejected.
- **`Dstar.post(event_name, opts)`** — Dynamic module variant. Without `:module`, it reads and percent-encodes `$_dstar_module` in the browser. `:module` is a literal module override, not JavaScript.
- Event and module values are UTF-8 percent-encoded as one route segment. `/`, `\`, `?`, `#`, `%`, controls, quotes, and Unicode round-trip to the handler. Empty, `.` and `..` values raise `ArgumentError`.
- Page/Component `event(..., opts: "...")` and page `connect(opts: "...")` treat `:opts` as raw **trusted developer code**. Never interpolate request or stored data into it.
- All HTTP verbs available: `Dstar.get/2,3`, `Dstar.put/2,3`, `Dstar.patch/2,3`, `Dstar.delete/2,3`. These are for routes you define; Page/Component `event/2` is POST-only.
- An option a helper does not list raises `ArgumentError`. `Dstar.post(module, event_name, opts)` accepts only `:prefix`, `Dstar.post(event_name, opts)` only `:module`, `event/2` only `:opts` (and `verb: :post`), `connect/1` only `:opts` and `:include_search`.

## CSRF Setup

Phoenix expects the CSRF token in the `_csrf_token` body param — and
Datastar can't deliver that: its `_`-prefixed signal keys are front-end-only
and never sent to the backend. So the token travels as a non-prefixed
signal, and one plug copies it into place.

```elixir
# In your router pipeline, BEFORE :protect_from_forgery:
plug Dstar.Plugs.RenameCsrfParam
plug :protect_from_forgery
```

```heex
<body data-signals:csrf={Dstar.js_value(get_csrf_token())}>
```

Because `csrf` is not `_`-prefixed, Datastar includes it in every request — as a body param for POST/PUT/PATCH, and in the `datastar` query parameter for GET/DELETE (those methods carry no body). `Dstar.Plugs.RenameCsrfParam` copies that value into `_csrf_token` for `Plug.CSRFProtection` from either channel. This one setup covers page events, stream connects, component events, and state-changing verb helpers (`post`, `put`, `patch`, `delete`). `Plug.CSRFProtection` never checks `GET`, `HEAD`, or `OPTIONS`, so keep `GET` handlers safe and idempotent. Ensure your app resolves `plug_crypto >= 2.2.1` (CVE-2026-105963). The plug safely no-ops when the param isn't present, so it's fine to use globally.

The plug writes `body_params["_csrf_token"]` only when that key is missing, in this order: existing body `_csrf_token`, body `csrf`, `csrf` inside `datastar`, then a last-resort top-level `csrf` param. A query `_csrf_token` is not a source and does not hide a valid body or `datastar` token. `Plug.CSRFProtection` then checks the body token first, then `x-csrf-token`. The plug skips GET/HEAD/OPTIONS (never CSRF-checked) and decodes `datastar` only when the body has no token, up to `:max_bytes`.

Cookie-authenticated state-changing routes need a real CSRF defense — normally this plug plus `:protect_from_forgery`, or an `x-csrf-token` header (strongest hygiene: the token never lands in a URL), or a deliberately implemented Origin / Fetch-Metadata policy. Session/auth checks and SameSite cookies identify the victim; they do not prove who initiated the request.

On GET/DELETE the token rides in the URL, so it lands in access logs and same-origin `Referer` headers. Validation is unaffected, but redact the entire `datastar` query value from logs/APM and set `Referrer-Policy` to `no-referrer` or `origin` (`same-origin` still sends path/query on same-origin requests).

## Dynamic Dispatch

**Router:**
```elixir
post "/ds/:module/:event", Dstar.Plugs.Dispatch,
  modules: [MyApp.CounterHandler],
  max_signal_bytes: 1_000_000
```

**Handler:**
```elixir
defmodule MyApp.CounterHandler do
  def handle_event(conn, "increment", signals) do
    count = (signals["count"] || 0) + 1
    Dstar.patch_signals(conn, %{count: count})
  end
end
```

Client: `data-on:click={Dstar.post(CounterHandler, "increment")}`. The helper
encodes both route values as literal path segments; do not concatenate a URL or
a Datastar expression by hand when either value contains data.

An event that no `handle_event/3` clause matches answers a plain-text 404 and
logs one warning; it does not raise. A head that pattern-matches signals
misses the same way when they are absent. A listed module without
`handle_event/3` answers the same 404. Add a catch-all clause to answer
unknown events.

## Real-time Streaming Pattern

```elixir
def stream(conn, _params) do
  case Dstar.Stream.open(conn) do
    {:ok, conn} ->
      Dstar.Stream.run(conn,
        connect: fn conn ->
          Phoenix.PubSub.subscribe(MyApp.PubSub, "topic")
          conn
        end,
        info: fn {:update, data}, conn -> Dstar.patch_signals(conn, %{data: data}) end
      )

    {:error, conn} ->
      conn
  end
end
```

`Dstar.Stream.run/2` owns the receive loop: `:info` returns the conn or
`{:halt, conn}`, `:disconnect` runs once at the end (also after a callback
raises, before the error is re-raised), and adapter/takeover messages (e.g.
Bandit's HTTP/2 flow control) are handled for you. A write that fails
because the client has gone ends the stream at that write without an error,
as it ends a `Dstar.Page` event or a Dispatch handler: code after the write
does not run and nothing is logged above debug level.
`Dstar.start/1` plus a hand-written `receive` remains supported as the
lower-level path when a loop must own its `receive`.

For optional per-tab deduplication, supervise
`Dstar.Utility.StreamRegistry`, provide a `data-signals:tab-id` backed by
`sessionStorage`, and pass a user- or session-scoped `key:` (e.g., `user.id`)
to `Dstar.Stream.open/2` — never a global key shared across users. `{:error, conn}`
means a plain HTTP 400/413/503 — never subscribe on it. A valid keyed claim
failure fails closed, while a missing/invalid `tabId` intentionally starts
unkeyed. Claims are linearizable; `run/2` releases the exact claim before
`:disconnect`, also when a callback raises, and `Dstar.Page` (which runs on
it) does the same before `handle_disconnect/1` when `stream_key/1` is
defined. After a raise, `handle_disconnect/1` gets the conn the failing
callback was given, so read assigns with `conn.assigns[:key]`. The
lower-level `Dstar.start_stream/2` path must check `conn.halted` and call
`Dstar.Utility.StreamRegistry.release(conn)` in an `after` block.

Client reconnection:
```heex
<div data-init="@post('/stream', {retryMaxCount: Infinity})"
     data-on:online__window="@post('/stream', {retryMaxCount: Infinity})">
```

Reconnecting is the client's job; noticing that a client left is the
server's, and a stream process learns it only when a write fails.
`Dstar.Stream.run/2` and `Dstar.Page` streams write an SSE comment every
`:idle_check` ms (default 30_000) for that. A hand-written `receive` loop
must do it itself: add an `after` clause that calls
`Dstar.check_connection/1` and stops on `{:error, conn}`. See
`usage-rules/streaming.md`.

## Live Collections

Keeping a list current in every open tab? The stream is one-way and cannot
learn a tab's filter/sort/page after connect, so blindly appending or morphing
rows silently corrupts any non-plain view. **Default to the nudge:**
`nudge(conn, "posts")` bumps a signal, each tab re-runs its own load action
with its own signals. Row mutation (`append_elements`, `upsert_elements`,
`remove_elements`) is the fast path for plain feeds only. Full pattern:
`usage-rules/live-collections.md`.

## JavaScript Islands

Embedding a stateful, JS-managed-DOM component (rich-text editor, map, chart,
canvas) in a Datastar page? Make it a **custom element that is also a Datastar
form control**: `data-bind` a `value` property for state, patch the signal for
content, dispatch element-targeted `CustomEvent`s for commands, and add
`data-ignore-morph` so the morph leaves its subtree alone. Full pattern + gotchas:
`usage-rules/javascript-islands.md`.

## Configuration

`config :dstar` has one key, `debug_errors`, and it is for development only.
Set `config :dstar, debug_errors: true` in `config/dev.exs` to also send a
crashing `Dstar.Page` callback's exception message and stack trace to the
browser console. `true` relays only under Mix with `Mix.env() == :dev`; in a
release or any other environment nothing is sent. `:force` relays everywhere,
for a remote development machine only. Details: `usage-rules/error-handling.md`.

## Anti-patterns

**❌ Don't:**
- Set `debug_errors` outside `config/dev.exs` (it sends stack traces to the browser)
- Use GenServers to store per-connection state (stateless functions only)
- Keep server-side state between events (except PubSub for streaming)
- Wrap `conn` in custom structs
- Call `Dstar.start()` multiple times per response
- Use in same controller action as `render/3` or `json/2`

**✅ Do:**
- Keep handlers pure: `(conn, signals) -> conn`
- Store state in signals (client-side) or database
- Chain patches on the returned conn; the first one starts SSE if needed
- Chain patches: `conn |> patch_signals(...) |> patch_elements(...)`

## Signal Value Quoting

Datastar signal values are JavaScript expressions:
```heex
data-signals:count="0"           <%!-- Number --%>
data-signals:name="''"           <%!-- Empty string (JS quotes needed) --%>
data-signals:id={Dstar.js_value(@id)}  <%!-- Dynamic value: never hand-quote data --%>
data-signals:active="false"      <%!-- Boolean --%>
data-signals:items="[]"          <%!-- Array --%>
data-signals:errors="{}"         <%!-- Object --%>
```

## Key Datastar Attributes

- `data-signals:name="value"` — Declare reactive signal (JS expression)
- `data-signals:_name="value"` — Client-only signal (not sent in body, used for headers)
- `data-text="$signalName"` — Text binding
- `data-show="$condition"` — Conditional visibility
- `data-on:click="..."` — Event handler
- `data-init="..."` — Run on mount
- `data-class:class-name="$condition"` — Conditional CSS class
- `data-bind:signal-name` — Two-way input binding to `$signalName`

These are Datastar 1.x forms. `usage-rules/datastar-attributes.md` has the
full list, and the forms Datastar 1.x ignores.

## Dependencies

The functional core needs only two: `{:plug, "~> 1.14"}` and
`{:jason, "~> 1.4"}`. The page layer also needs `{:phoenix, "~> 1.7"}` and
`{:phoenix_live_view, "~> 1.0"}` in your app; they are optional dependencies
of Dstar. Dstar needs Elixir 1.16 or later.
