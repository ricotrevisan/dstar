---
name: use-dstar
description: "Use when working with Dstar (Datastar SSE helpers for Elixir). Covers controller actions, template markup, real-time streaming, CSRF setup, and dynamic dispatch."
---

# Dstar Skill

## Overview

Dstar is the Datastar toolkit for Elixir/Phoenix apps. It has two layers:

- **Functional core** (`Dstar`, `Dstar.SSE`, `Dstar.Stream`, `Dstar.Signals`, `Dstar.Elements`, `Dstar.Actions`, `Dstar.Scripts`, `Dstar.Plugs.*`): pure functions over `Plug.Conn` that send Server-Sent Events. No processes, GenServers, macros, or behaviours. Just `plug` and `jason` deps.
- **Page layer** (`Dstar.Page`, `Dstar.Component`, `Dstar.Router`): opt-in. One behaviour, one plug and two router macros; needs `phoenix` and `phoenix_live_view` in your app. Prefer it for new pages (see `usage-rules.md`).

The only process in the package is `Dstar.Utility.StreamRegistry`. It is opt-in: supervise it only for per-tab stream deduplication.

**What it's NOT:** LiveView replacement, PhoenixDatastar, framework, or state manager.

## Core Pattern: Read → Process → Patch

The first patch starts SSE on an unhalted, unset conn with status `nil` or
`200`. Use `Dstar.start/1` for raw events or early headers. Open keyed streams
before sending patches.

```elixir
def handle_event(conn, _params) do
  signals = Dstar.read_signals(conn)  # 1. Read input
  new_value = process(signals)        # 2. Process
  Dstar.patch_signals(conn, %{key: new_value})  # 3. Send updates
end
```

Use that map-only reader only after Phoenix/`Plug.Parsers` fetched params.
For a raw body, preserve Plug's updated conn:

```elixir
case Dstar.fetch_signals(conn, max_bytes: 64_000) do
  {:ok, signals, conn} ->
    Dstar.patch_signals(conn, process(signals))

  {:error, reason, conn} ->
    Dstar.Signals.send_error(conn, reason)
end
```

Accept signal JSON objects only. Missing signals/empty raw bodies are `%{}`;
malformed/non-object payloads are 400 and oversized payloads are 413. The same
limit applies to GET/DELETE `datastar` JSON before decoding (a DELETE without
`datastar` reads its JSON body). If `Plug.Parsers`
runs first, bound both its `:length` and `:read_length` at or below Dstar's
limit because the original size is unavailable after parsing. Page and
Dispatch use `:max_signal_bytes` (default 1,000,000).

## API Reference

Every function that takes options raises `ArgumentError` on a key it does not accept, so a misspelt `selectr:` or `max_byte:` fails instead of being ignored. So do `use Dstar.Page` (at compile time) and both plugs (in `init/1`). Check a function's docs for its options before passing one that is not shown here.

### Connection & Signals

- `Dstar.start(conn)` — Open SSE (chunked, text/event-stream)
- `Dstar.fetch_signals(conn, max_bytes: limit)` — Safe raw/query fetch; returns signals plus updated conn or an input error
- `Dstar.read_signals(conn)` — Map-only reader for already-fetched body/query params
- `Dstar.patch_signals(conn, %{key: value}, opts)` — Send signal updates
  - `only_if_missing: true` — Only set if client doesn't have key
  - `event_id: "123"`, `retry: 5000`
  - Hide or clear with an empty value (`%{error: ""}`), never `nil`: `nil` removes the signal
  - Remove a signal from the browser's store with `nil` (`%{user: %{token: nil}}`); there is no `remove_signals` function. Elements bound to a removed signal keep what they showed and stop updating, so do it only for a signal no element reads

### DOM Manipulation

- `Dstar.patch_elements(conn, html, selector: "#id", mode: :inner)` — Patch HTML
  - Modes: `:outer`, `:inner`, `:append`, `:prepend`, `:before`, `:after`, `:replace`, `:remove`
  - `use_view_transitions: true`
  - `view_transition_selector: "#main"` — scope the transition to one element. Sent only with `use_view_transitions: true`; needs Datastar v1.0.2 or later
- `Dstar.remove_elements(conn, "#selector")`
- `Dstar.append_elements(conn, html, "#container")` / `Dstar.upsert_elements(conn, html)` — plain feeds only
  - These three raise `ArgumentError` on `:selector` or `:mode`; use `patch_elements/3` for those

### Scripts & Navigation

- `Dstar.execute_script(conn, "console.log('hi')", auto_remove: true)`
- `Dstar.redirect(conn, "/path")` — same-origin path-absolute by default (`/path`, `?q`, `#frag`). Off-origin `http`/`https` needs `external: true` or `allow: ["host"]`. Rejects `javascript:`/`data:`/`vbscript:`, protocol-relative URLs, and userinfo. `Jason.encode!/1` prevents JS string breakout, not a dangerous destination.
- `Dstar.console_log(conn, "Debug info", level: :warn)` — Levels: `:log`, `:warn`, `:error`, `:info`, `:debug`

### HTTP Verb Helpers

- `Dstar.post(MyHandler, "increment")` → `~s|@post("/ds/my_handler/increment")|`
- `Dstar.delete(MyHandler, "remove")` — Same path rules, different verb.
- `Dstar.post(MyHandler, "save", prefix: "/workspace")` — Prefix must be a local absolute app path beginning with one `/`; never a URL, dot segment, query, fragment, backslash, or data-derived origin; percent escapes must be valid UTF-8.
- `Dstar.post("increment")` — Dynamic module; reads and percent-encodes `$_dstar_module` in the browser. `module:` is a literal module override, not JavaScript.
- Event and module values are UTF-8 percent-encoded as one route segment. Empty, `.` and `..` are rejected because browsers normalize them.
- Page/Component `event(..., opts: "...")` and `connect(opts: "...")` accept raw **trusted developer JavaScript only**. Never put request, stored, or user data in `:opts`.
- All HTTP verbs available: `get/2,3`, `put/2,3`, `patch/2,3`, `delete/2,3`. These are for routes you define.
- Page/Component `event/2` is POST-only: it always emits `@post` and raises `ArgumentError` for any other `:verb`, because `dstar/2` and `dstar_components/2` register only POST routes.
- An option a helper does not list raises `ArgumentError`: the module form accepts only `prefix:`, the dynamic form only `module:`, `event/2` only `opts:` (and `verb: :post`), `connect/1` only `opts:` and `include_search:`. Datastar action options such as `contentType` or `retryMaxCount` go inside the `opts:` string of `event/2` or `connect/1`.

## Controller Patterns

### Stateless Event Handler

```elixir
def increment(conn, _params) do
  signals = Dstar.read_signals(conn)
  count = (signals["count"] || 0) + 1
  
  conn
  |> Dstar.start()
  |> Dstar.patch_signals(%{count: count})
end
```

### With DOM Patching

```elixir
def add_item(conn, _params) do
  signals = Dstar.read_signals(conn)
  item = %{id: UUID.uuid4(), name: signals["new_item"]}
  
  html = Phoenix.Template.render_to_string(
    MyAppWeb.ItemView, "item.html", item: item
  )
  
  conn
  |> Dstar.start()
  |> Dstar.patch_elements(html, selector: "#items", mode: :append)
  |> Dstar.patch_signals(%{new_item: ""})
end
```

### Real-time Streaming

```elixir
def live_feed(conn, _params) do
  Phoenix.PubSub.subscribe(MyApp.PubSub, "feed")
  conn = Dstar.start(conn)
  stream_loop(conn)
end

defp stream_loop(conn) do
  receive do
    {:new_post, post} ->
      conn = Dstar.patch_signals(conn, %{latest: post})
      stream_loop(conn)
  after
    # A loop learns that the client left only when a write fails.
    30_000 ->
      case Dstar.check_connection(conn) do
        {:ok, conn} -> stream_loop(conn)
        {:error, conn} -> conn
      end
  end
end
```

Prefer `Dstar.Stream.open/2` + `Dstar.Stream.run/2` (or `handle_connect/2` and
`handle_info/2` on a `Dstar.Page`): they own this loop, the liveness write and
the cleanup. See `usage-rules/streaming.md`.

## Template Patterns

### Signal Value Quoting

Signal values are **JavaScript expressions**:
```heex
data-signals:count="0"           <%!-- Number --%>
data-signals:name="''"           <%!-- Empty string (JS quotes needed) --%>
data-signals:id={Dstar.js_value(@id)}  <%!-- Dynamic value: never hand-quote data --%>
data-signals:active="false"      <%!-- Boolean --%>
data-signals:items="[]"          <%!-- Array --%>
```

### Basic Signals & Binding

```heex
<div data-signals:count="0">
  <p>Count: <span data-text="$count"></span></p>
  <button data-on:click={Dstar.post(CounterHandler, "increment")}>
    Increment
  </button>
</div>
```

### Forms with Input Binding

```heex
<div data-signals:name="''"
     data-signals:email="''">
  <input type="text" data-bind:name placeholder="Name">
  <input type="email" data-bind:email placeholder="Email">
  <button data-on:click={Dstar.post(FormHandler, "submit")}>
    Submit
  </button>
  
  <p data-show="$name">Hello, <span data-text="$name"></span>!</p>
</div>
```

### Conditional Rendering

```heex
<div data-signals:loading="false"
     data-signals:error="''">
  <div data-show="$loading">Loading...</div>
  <div data-show="$error" data-text="$error" class="error"></div>
  <button data-show="!$loading"
          data-on:click={Dstar.post(DataHandler, "load")}>
    Load Data
  </button>
</div>
```

### Streaming Updates

```heex
<div data-init="@post('/stream', {retryMaxCount: Infinity})"
     data-on:online__window="@post('/stream', {retryMaxCount: Infinity})">
  <ul id="messages"></ul>
</div>
```

The stream renders each message on the server and appends it:
`Dstar.append_elements(conn, message_row(%{message: message}), "#messages")`.
`datastar.js` has no loop attribute, so a list is patched as elements, not
looped over from an array signal.

### Optional stream deduplication

Supervise `Dstar.Utility.StreamRegistry`, add a sessionStorage-backed
`data-signals:tab-id`, and define Page `stream_key/1` (preferred) or call
`Dstar.Stream.open(conn, key: scope_key)` in a plain controller, then
`Dstar.Stream.run/2` for the loop. Always scope `scope_key` to the current
user or session (e.g., `user.id`) so users cannot collide or replace each
other's streams.

Keyed claims are linearizable and fail closed. A claim failure returns a halted,
non-SSE 503 conn (`{:error, conn}`) and must not enter `handle_connect`/`:connect`
or the loop; missing or invalid `tabId` is the separate, intentional unkeyed
fallback. `Dstar.Stream.run/2` (which Page runs on) performs exact,
generation-safe release before `:disconnect`/`handle_disconnect/1`, also when
a callback raises (the error is re-raised afterwards), and stale replacement
messages from a reused keep-alive process cannot stop a newer stream. A server
shutdown ends the stream and runs `:disconnect` where the process traps exits
(Bandit over HTTP/1.1). A write
that fails because the client has gone is not an error: the stream, event or
Dispatch handler stops at that write and nothing is logged above debug level. Only a
loop that must own its `receive` should drop to
`Dstar.start_stream/2`: check `conn.halted` before subscribing and call
`Dstar.Utility.StreamRegistry.release(conn)` in `after` — takeover and adapter
messages are then the loop's problem.

## CSRF Setup

Phoenix expects the CSRF token in the `_csrf_token` body param — and Datastar can't deliver that: its `_`-prefixed signal keys are front-end-only and never sent to the backend. So the token travels as a non-prefixed signal, and one plug copies it into place.

**Router (before `:protect_from_forgery`):**
```elixir
pipeline :browser do
  plug Dstar.Plugs.RenameCsrfParam  # safely no-ops when param isn't present
  plug :protect_from_forgery
end
```

**Layout:**
```heex
<body data-signals:csrf={Dstar.js_value(get_csrf_token())}>
```

Because `csrf` is not `_`-prefixed, Datastar includes it in every request — as a body param for POST/PUT/PATCH, and in the `datastar` query parameter for GET/DELETE (those methods carry no body). `Dstar.Plugs.RenameCsrfParam` copies that value into `_csrf_token` for `Plug.CSRFProtection` from either channel. This one setup covers page events, stream connects, component events, and state-changing verb helpers (`post`, `put`, `patch`, `delete`). `Plug.CSRFProtection` skips `GET`, `HEAD`, and `OPTIONS`, so keep `GET` handlers safe and idempotent. Ensure your app resolves `plug_crypto >= 2.2.1` (CVE-2026-105963).

The plug writes `body_params["_csrf_token"]` only when that key is missing, in this order: existing body `_csrf_token`, body `csrf`, `csrf` inside `datastar`, then a last-resort top-level `csrf` param. A query `_csrf_token` is not a source and does not hide a valid body or `datastar` token. `Plug.CSRFProtection` then checks the body token first, then `x-csrf-token`. The plug skips GET/HEAD/OPTIONS (never CSRF-checked) and decodes `datastar` only when the body has no token, up to `:max_bytes`. Only binary values are treated as tokens; anything else (nil, list, number) is ignored so wrong-typed request data never reaches the crypto paths (see CVE-2026-105963).

Cookie-authenticated state-changing routes need a real CSRF defense — normally this plug plus `:protect_from_forgery`, or an `x-csrf-token` header (strongest hygiene: the token never lands in a URL), or a deliberately implemented Origin / Fetch-Metadata policy. Session/auth checks and SameSite cookies identify the victim; they do not prove who initiated the request.

## Page authorization

`dstar/2` registers GET, event POST, and stream POST as independent routes.
Put session-wide authentication on the surrounding `pipe_through` so it
covers all three plus `dstar_components/2`.

`mount/2` runs only on the GET. It does not protect a direct event or
stream POST, and those callbacks run *after* SSE has started (status 200).
Use optional `authorize/2` for page/resource checks **before** SSE:

```elixir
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

The route and the component-module list are *code* allowlists, not
authorization. Interpolating a record id into the event name is fine;
still prove the current user may touch that id. In component handlers,
authorize before the first patch or explicit `start/1` for a normal 401/403.

An event that no `handle_event/3` clause matches does not raise, on a page, a
component or a `Dstar.Plugs.Dispatch` handler: one warning is logged. A page
has already answered 200, so its response ends empty. A component or Dispatch
handler has sent nothing, so it answers a plain-text 404. Add a catch-all
clause to answer unknown events. A module without `handle_event/3` answers
its event route with a plain-text 404 before SSE, as a page without
`handle_connect/2` answers its stream route.

Session/auth checks are not a CSRF substitute; see CSRF Setup above.

On GET/DELETE the token rides in the URL, so it lands in access logs and same-origin `Referer` headers. Validation is unaffected, but redact the entire `datastar` query value from logs/APM and set `Referrer-Policy` to `no-referrer` or `origin` (`same-origin` still sends path/query on same-origin requests).

## Dynamic Dispatch

**Router:**
```elixir
post "/ds/:module/:event", Dstar.Plugs.Dispatch,
  modules: [MyApp.CounterHandler, MyApp.TodoHandler],
  max_signal_bytes: 1_000_000
```

**Handler Module:**
```elixir
defmodule MyApp.TodoHandler do
  def handle_event(conn, "add", signals) do
    user = conn.assigns.current_user
    {:ok, _todo} = Todos.create_todo(user, %{text: signals["new_todo"]})
    todos = Todos.list_for_user(user)
    
    conn
    |> Dstar.start()
    |> Dstar.patch_signals(%{new_todo: "", todos: todos})
  end
  
  def handle_event(conn, "toggle", signals) do
    todo_id = signals["todo_id"]
    # Toggle in DB
    
    conn
    |> Dstar.start()
    |> Dstar.patch_signals(%{updated_at: DateTime.utc_now()})
  end
end
```

**Template:**
```heex
<button data-on:click={Dstar.post(TodoHandler, "add")}>
  Add Todo
</button>
```

## Common Mistakes & Fixes

### ❌ Multiple start() calls
```elixir
# Wrong
conn = Dstar.start(conn)
conn = Dstar.start(conn)  # Error!
```

**✅ Fix:** Chain patches on the returned conn; explicit startup is optional
```elixir
conn
|> Dstar.start()
|> Dstar.patch_signals(...)
|> Dstar.patch_elements(...)
```

### ❌ Mixing with render/json
```elixir
# Wrong
conn
|> Dstar.patch_signals(...)
|> render("index.html")  # Conflict!
```

**✅ Fix:** SSE responses are complete, don't render after

### ❌ Storing conn state in GenServers
```elixir
# Wrong - connections are stateless
GenServer.start_link(ConnectionWorker, conn)
```

**✅ Fix:** Use PubSub for broadcasting, signals for client state

### ❌ Subscribing before a keyed stream is open
```elixir
# Wrong - a refused claim (503) leaves the subscription behind
PubSub.subscribe(...)
Dstar.Stream.open(conn, key: user.id)
```

**✅ Fix:** Open → subscribe in `:connect` → handle in `:info`
```elixir
case Dstar.Stream.open(conn, key: user.id) do
  {:ok, conn} -> Dstar.Stream.run(conn, connect: &subscribe/1, info: &handle/2)
  {:error, conn} -> conn
end
```

### ❌ A hand-written loop with no timer
```elixir
# Wrong - never notices that the client left while no messages arrive
receive do
  {:update, data} -> conn |> Dstar.patch_signals(%{data: data}) |> loop()
end
```

**✅ Fix:** Use `Dstar.Stream.run/2`, or add an `after` clause that calls
`Dstar.check_connection/1` and stops on `{:error, conn}`

## Chaining Multiple Updates

```elixir
conn
|> Dstar.start()
|> Dstar.patch_signals(%{loading: false})
|> Dstar.patch_elements("<p>Done!</p>", selector: "#status")
|> Dstar.console_log("Operation complete")
```

All patches sent in one SSE stream.
