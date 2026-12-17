# Migrating from PhoenixDatastar to Dstar

This guide walks you through migrating an existing [PhoenixDatastar](https://github.com/elixir-datastar/phoenix_datastar) application to [Dstar](https://github.com/ricotrevisan/dstar).

## Why Migrate?

PhoenixDatastar is **deprecated as of v0.2.0** — no further updates are planned. Dstar is its successor, built on the same SSE/Datastar foundations but with a radically simpler architecture:

| | PhoenixDatastar | Dstar |
|---|---|---|
| **Architecture** | Behaviours, GenServers, Socket structs, Registry, supervision trees | Functional core of pure functions; optional Page layer and one opt-in stream coordinator |
| **State** | `Socket` with assigns + signals + event queue | Direct `Plug.Conn` — no wrapper structs |
| **Routing** | Custom macros (`datastar_session`, `datastar`) | Standard Phoenix routes |
| **Views** | Stateless + Live view modes via `use` macro | Plain controller actions |
| **Real-time** | Built-in GenServer per session | PubSub + receive loop (you own it) |
| **Navigation** | Soft nav system (NavPlug, RouteRegistry, tokens) | Standard links / Datastar client-side nav |
| **Dependencies** | Phoenix (full framework) | Plug + Jason only |
| **Config** | `config :phoenix_datastar`, Registry in supervision tree | Zero required config; optionally supervise `Dstar.Utility.StreamRegistry` for per-tab dedup |

The tradeoff is clear: PhoenixDatastar gave you more batteries (session management, soft navigation, process-backed state). Dstar gives you **raw primitives** and gets out of your way. You write less library code and more application code.

---

## Step 1: Update Dependencies

```elixir
# mix.exs

# Before
def deps do
  [
    {:phoenix_datastar, "~> 0.2.0"}
  ]
end

# After
def deps do
  [
    {:dstar, "~> 0.4.0"}
  ]
end
```

Run `mix deps.get`. Dstar needs Elixir 1.16 or later.

## Step 2: Remove PhoenixDatastar Infrastructure

### Supervision tree

Remove the Registry from your `application.ex`:

```elixir
# Before — application.ex
children = [
  {Registry, keys: :unique, name: PhoenixDatastar.Registry},
  # ...
]

# After — just remove the Registry line
children = [
  # ...
]
```

If you opt into Dstar's per-tab stream deduplication, add its coordinator
instead of the old PhoenixDatastar registry:

```elixir
children = [
  Dstar.Utility.StreamRegistry,
  # ...
]
```

This coordinator is optional. Its claims are linearizable and generation-safe;
a valid keyed request that cannot claim returns a halted non-SSE 503 instead of
starting an untracked stream. Missing/invalid `tabId` remains an intentional
unkeyed rollout fallback.

### Configuration

Remove all `config :phoenix_datastar` entries from `config/`:

```elixir
# Before — config.exs
config :phoenix_datastar,
  html_module: MyAppWeb.DatastarHTML,
  strip_debug_annotations: true,
  stream_token_max_age: 3600

# After — delete these lines entirely. Dstar has no config.
```

### Web module helpers

Remove the `datastar` and `live_datastar` helper functions from your `*_web.ex`:

```elixir
# Before — my_app_web.ex
def datastar do
  quote do
    use PhoenixDatastar
    import PhoenixDatastar.Actions
    unquote(html_helpers())
  end
end

def live_datastar do
  quote do
    use PhoenixDatastar, :live
    import PhoenixDatastar.Actions
    unquote(html_helpers())
  end
end

# After — delete both functions. You won't need them.
```

## Step 3: Rewrite Routes

PhoenixDatastar used custom router macros. Dstar uses standard Phoenix routes.

### Basic routes

```elixir
# Before — router.ex
import PhoenixDatastar.Router

scope "/__datastar" do
  pipe_through [:fetch_session]
  post "/stream", PhoenixDatastar.StreamPlug, :stream
end

scope "/__datastar" do
  pipe_through [:fetch_session, :protect_from_forgery]
  post "/nav", PhoenixDatastar.NavPlug, :navigate
end

scope "/", MyAppWeb do
  pipe_through :browser

  datastar_session :default do
    datastar "/counter", CounterStar
    datastar "/todos", TodoStar
  end
end

# After — router.ex
scope "/", MyAppWeb do
  pipe_through :browser

  get "/counter", CounterController, :show
  post "/counter/increment", CounterController, :increment

  get "/todos", TodoController, :show
  post "/todos/add", TodoController, :add
  post "/todos/toggle", TodoController, :toggle
end
```

The `/__datastar/*` routes (stream, nav) are no longer needed — there are no session processes or soft navigation tokens.

### Using dynamic dispatch (optional)

If you have many events per view, you can use `Dstar.Plugs.Dispatch` instead of individual routes:

```elixir
# After (alternative) — router.ex
scope "/", MyAppWeb do
  pipe_through :browser

  get "/counter", CounterController, :show
  get "/todos", TodoController, :show
end

# Single route handles all Datastar events
post "/ds/:module/:event", Dstar.Plugs.Dispatch, modules: [
  MyAppWeb.CounterHandler,
  MyAppWeb.TodoHandler
]
```

## Step 4: Convert Views to Controllers

This is the biggest change. PhoenixDatastar views are **behaviour modules** with callbacks. Dstar uses **plain controller actions** (or handler modules with `handle_event/3`).

### Stateless views

```elixir
# Before — counter_star.ex
defmodule MyAppWeb.CounterStar do
  use MyAppWeb, :datastar

  @impl PhoenixDatastar
  def mount(_params, _session, socket) do
    {:ok, put_signal(socket, :count, 0)}
  end

  @impl PhoenixDatastar
  def handle_event("increment", payload, socket) do
    count = (payload["count"] || 0) + 1
    {:noreply, put_signal(socket, :count, count + 1)}
  end

  @impl PhoenixDatastar
  def render(assigns) do
    ~H"""
    <div>
      Count: <span data-text="$count"></span>
      <button data-on:click={event("increment")}>+</button>
    </div>
    """
  end
end
```

```elixir
# After — counter_controller.ex (the first patch starts SSE)
defmodule MyAppWeb.CounterController do
  use MyAppWeb, :controller

  def show(conn, _params) do
    render(conn, :counter)
  end

  def increment(conn, _params) do
    signals = Dstar.read_signals(conn)
    count = (signals["count"] || 0) + 1

    Dstar.patch_signals(conn, %{count: count})
  end
end
```

```heex
<%!-- After — counter.html.heex --%>
<div data-signals:count="0">
  Count: <span data-text="$count"></span>
  <button data-on:click="@post('/counter/increment')">+</button>
</div>
```

### Signal parsing and raw body ownership

Phoenix controllers normally receive a conn whose JSON `body_params` were
already fetched by `Plug.Parsers`, so `Dstar.read_signals/1` remains the
map-only convenience used in the examples here. Bound both the parser's
`:length` and `:read_length` at or below your signal limit; Dstar cannot
retroactively measure an already-parsed map.

For a plain Plug or custom controller pipeline with an unfetched body, migrate
to the conn-returning boundary:

```elixir
case Dstar.fetch_signals(conn, max_bytes: 64_000) do
  {:ok, signals, conn} -> handle(conn, signals)
  {:error, reason, conn} -> Dstar.Signals.send_error(conn, reason)
end
```

This accepts JSON objects only, returns observable 400 errors for
malformed/non-object input and 413 for oversized input, and threads the conn
updated by every `Plug.Conn.read_body/2` call. GET/DELETE still use the
`datastar` query parameter and enforce the same configured limit before
decoding; a DELETE without it reads its JSON body. Dstar Page and Dispatch perform this boundary automatically
(default 1,000,000 bytes; configure `:max_signal_bytes`).

**Key differences:**
- No `mount/3` — initial state goes in the template via `data-signals`
- No `socket` — work directly with `conn`
- No `{:noreply, socket}` tuples — just return the conn
- No `put_signal/3` — use `Dstar.patch_signals/3`
- No `render/1` callback — use standard Phoenix templates
- No `event("name")` — use `@post('/path')` or `Dstar.post(Module, "name")`

If you migrate onto `Dstar.Page` instead of a controller: **`mount/2` is
not PhoenixDatastar/LiveView `mount`.** It runs only on the GET. Event
and stream POSTs are separate routes; they skip `mount/2` and start SSE
before `handle_event/3` / `handle_connect/2`. Put session-wide
authentication on the router pipeline (it already covers GET, event,
stream, and `dstar_components/2`). Put page/resource checks in
`authorize/2`, which can still return a normal 401/403. The `dstar/2`
route and the component-module list select *code* — they do not
authorize the current user to touch a record id interpolated into the
event name.

An event that no `handle_event/3` clause matches does not raise, on a
`Dstar.Page`, a `Dstar.Component` or a `Dstar.Plugs.Dispatch` handler: one
warning is logged. A page has already answered 200, so its response ends
empty. A component or Dispatch handler has sent nothing, so it answers a
plain-text 404. Add a catch-all clause if the user should see something. A
module that defines no `handle_event/3` answers its event route with a
plain-text 404, and a page that defines no `handle_connect/2` answers its
stream route the same way.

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

### Stateless views using dynamic dispatch

If you prefer handler modules over controller actions (closer to the PhoenixDatastar pattern):

```elixir
# After (alternative) — counter_handler.ex
defmodule MyAppWeb.CounterHandler do
  def handle_event(conn, "increment", signals) do
    count = (signals["count"] || 0) + 1

    conn
    |> Dstar.start()
    |> Dstar.patch_signals(%{count: count})
  end
end
```

```heex
<%!-- Template uses Dstar.post/2 for dispatch routing --%>
<div data-signals:count="0">
  Count: <span data-text="$count"></span>
  <button data-on:click={Dstar.post(MyAppWeb.CounterHandler, "increment")}>+</button>
</div>
```

> **Note:** The `handle_event/3` signature is different — Dstar passes `(conn, event, signals)` instead of PhoenixDatastar's `(event, payload, socket)`.

Dstar's core, Page, and Component action helpers encode event and module values
as one UTF-8 URL segment; the handler receives the decoded original. This is a
compatibility change if code compared the emitted expression string or expected
slashes/query/fragment characters to alter routing. Empty, `.` and `..` values
now raise because browsers normalize them. The dynamic form encodes
`$_dstar_module` at runtime, while `module:` is a literal override. A `prefix:`
must be a local absolute app path beginning with one `/`; external,
protocol-relative, dot-segment, backslash, query, fragment, and control-containing, malformed-percent, and non-UTF-8 prefixes are rejected.
`prefix:` belongs to the form that takes a module and `module:` to the dynamic
form. Any other option raises `ArgumentError`.

### Live views (with PubSub)

Live views require the most thought. PhoenixDatastar managed a GenServer per session with persistent SSE. In Dstar, **you manage the SSE loop yourself**.

```elixir
# Before — multiplayer_star.ex
defmodule MyAppWeb.MultiplayerStar do
  use MyAppWeb, :live_datastar

  @impl PhoenixDatastar
  def mount(_params, _session, socket) do
    Phoenix.PubSub.subscribe(MyApp.PubSub, "game:updates")
    {:ok, assign(socket, players: [])}
  end

  @impl PhoenixDatastar
  def handle_event("join", %{"name" => name}, socket) do
    Phoenix.PubSub.broadcast(MyApp.PubSub, "game:updates", {:player_joined, name})
    {:noreply, update(socket, :players, &[name | &1])}
  end

  @impl PhoenixDatastar
  def handle_info({:player_joined, name}, socket) do
    socket = update(socket, :players, &[name | &1])
    {:noreply, patch_elements(socket, "#players", &render_players/1)}
  end

  @impl PhoenixDatastar
  def render(assigns) do
    ~H"""
    <div>
      <div id="players"><.render_players players={@players} /></div>
      <button data-on:click={event("join")}>Join</button>
    </div>
    """
  end

  defp render_players(assigns) do
    ~H"<ul><li :for={p <- @players}>{p}</li></ul>"
  end
end
```

```elixir
# After — split into controller + stream controller

# game_controller.ex (page load + events)
defmodule MyAppWeb.GameController do
  use MyAppWeb, :controller

  def show(conn, _params) do
    render(conn, :game)
  end

  def join(conn, _params) do
    signals = Dstar.read_signals(conn)
    name = signals["name"]
    Phoenix.PubSub.broadcast(MyApp.PubSub, "game:updates", {:player_joined, name})

    conn
    |> Dstar.start()
    |> Dstar.patch_signals(%{joined: true})
  end
end

# game_stream_controller.ex (persistent SSE connection)
defmodule MyAppWeb.GameStreamController do
  use MyAppWeb, :controller

  def stream(conn, _params) do
    Phoenix.PubSub.subscribe(MyApp.PubSub, "game:updates")

    conn
    |> Dstar.start()
    |> loop()
  end

  defp loop(conn) do
    receive do
      {:player_joined, name} ->
        html = Phoenix.Template.render_to_string(MyAppWeb.GameHTML, "players", %{name: name})

        conn
        |> Dstar.patch_elements(html, selector: "#players ul", mode: :append)
        |> loop()
    after
      # The loop learns that the client left only when a write fails, so
      # write an SSE comment on a timer and stop when it does.
      30_000 ->
        case Dstar.check_connection(conn) do
          {:ok, conn} -> loop(conn)
          {:error, conn} -> conn
        end
    end
  end
end
```

Dstar also ships `Dstar.Stream`, which owns this loop for plain controllers
(subscribe in `:connect`, handle messages in `:info`, clean up in
`:disconnect`, which also runs after a callback raises) and handles the
adapter and takeover messages a hand-written
`receive` can get wrong. The loop above keeps working; prefer
`Dstar.Stream.open/2` + `Dstar.Stream.run/2` for new streams.

For navigation-heavy streams, add the coordinator and `tabId` signal above and
pass `key:` to `Dstar.Stream.open/2`; `{:error, conn}` is a plain HTTP response
(keyed claim failure = non-SSE 503), and `run/2` releases the exact claim
generation before `:disconnect`. A loop that keeps its own `receive` can use
the lower-level `Dstar.start_stream/2` instead: return immediately when the
conn is halted, subscribe only after success, and call
`Dstar.Utility.StreamRegistry.release(conn)` in an `after` block. Page modules
get the fail-closed claim and exact generation release automatically from
`stream_key/1`.

```heex
<%!-- game.html.heex --%>
<div data-signals:name="''"
     data-signals:joined="false"
     data-init="@post('/game/stream', {retryMaxCount: Infinity})"
     data-on:online__window="@post('/game/stream', {retryMaxCount: Infinity})">

  <div id="players"><ul></ul></div>

  <input data-bind:name placeholder="Your name" />
  <button data-on:click="@post('/game/join')">Join</button>
</div>
```

```elixir
# Routes
get "/game", GameController, :show
post "/game/join", GameController, :join
post "/game/stream", GameStreamController, :stream
```

**Key differences:**
- No GenServer — the stream action *is* the long-lived process
- No `handle_info/2` callback — use a `receive` loop directly
- Reconnection is the client's job: Datastar's `retryMaxCount: Infinity` handles it
- Noticing that a client left is yours in a hand-written loop: it only learns on a write, hence the `after` clause. `Dstar.Stream.run/2` and `Dstar.Page` streams probe the connection for you
- No session management — each stream connection is independent
- `assigns` (server-side state) don't survive across requests — use the database, ETS, or PubSub to share state

## Step 5: Update Templates

### Signals initialization

```heex
<%!-- Before: signals were set in mount/3 via put_signal --%>
<%!-- The template just referenced them with $signal_name --%>

<%!-- After: initialize signals directly in the template --%>
<div data-signals:count="0"
     data-signals:name="''"
     data-signals:items="[]">
  ...
</div>
```

### Event bindings

```heex
<%!-- Before --%>
<button data-on:click={event("increment")}>+</button>
<button data-on:click={event("save", method: :put)}>Save</button>

<%!-- After — explicit routes --%>
<button data-on:click="@post('/counter/increment')">+</button>
<button data-on:click="@put('/items/save')">Save</button>

<%!-- After — using dynamic dispatch --%>
<button data-on:click={Dstar.post(MyAppWeb.CounterHandler, "increment")}>+</button>
```

For Page/Component events, `opts: "..."` (and Page `connect(opts: "...")`) is
raw executable JavaScript for trusted developer configuration only. Do not
interpolate request, stored, slug, or user data into it.

`Dstar.Page` and `Dstar.Component` events are POST-only: `event/2` raises
`ArgumentError` for `method:`, for any `:verb` other than `:post` and for any
other option it does not list, and `dstar/2` and `dstar_components/2` register
only POST routes. Where PhoenixDatastar used `event("save", method: :put)`,
either keep it a POST event, or define the `put` route yourself and use
`Dstar.put/2` or a hand-written `@put(...)`.

### Navigation links

```heex
<%!-- Before — soft navigation --%>
<.ds_link navigate="/settings">Settings</.ds_link>
<button data-on:click={navigate("/settings")}>Go</button>

<%!-- After — standard links (full page load) --%>
<a href="/settings">Settings</a>

<%!-- After — Datastar client-side nav (if you want SPA-like behavior) --%>
<%!-- See Datastar docs for data-on:click with fetch + DOM swap patterns --%>
```

> **Note:** Dstar does not include a soft navigation system. If you relied heavily on PhoenixDatastar's in-session navigation, you'll need to either accept full page loads or implement client-side navigation yourself using Datastar's primitives.

### Server-rendered patches

```elixir
# Before — patch_elements on socket with render function
def handle_event("refresh", _payload, socket) do
  {:noreply, patch_elements(socket, "#items", &render_items/1)}
end

defp render_items(assigns) do
  ~H"<ul id='items'><li :for={i <- @items}>{i}</li></ul>"
end

# After — patch_elements on conn with HTML string
def refresh(conn, _params) do
  items = MyApp.Items.list()
  html = Phoenix.Template.render_to_string(MyAppWeb.ItemHTML, "list", %{items: items})

  conn
  |> Dstar.start()
  |> Dstar.patch_elements(html, selector: "#items")
end
```

## Step 6: Update CSRF Setup

Phoenix expects the CSRF token in the `_csrf_token` body param — and Datastar can't deliver that: its `_`-prefixed signal keys are front-end-only and never sent to the backend. So the token travels as a non-prefixed signal, and one plug copies it into place. The Phoenix meta tag can stay in your layout (other tooling may use it), but Datastar ignores it.

```elixir
# Before — router.ex
plug Dstar.Plugs.RenameCsrfParam

# After — same plug, same setup (before :protect_from_forgery)
plug Dstar.Plugs.RenameCsrfParam
plug :protect_from_forgery
```

Expose the token as a **non-prefixed** signal in your root layout:

```heex
<body data-signals:csrf={Dstar.js_value(get_csrf_token())}>
```

Because `csrf` is not `_`-prefixed, Datastar includes it in every request — as a body param for POST/PUT/PATCH, and in the `datastar` query parameter for GET/DELETE (those methods carry no body). `Dstar.Plugs.RenameCsrfParam` copies that value into `_csrf_token` for `Plug.CSRFProtection` from either channel. This covers the state-changing verb helpers (`post/2,3`, `put/2,3`, `patch/2,3`, `delete/2,3`) and hand-written `@post(...)` expressions alike — no `headers:` option needed. `Plug.CSRFProtection` skips `GET`, so keep `GET` handlers safe and idempotent.

The plug writes `body_params["_csrf_token"]` only when that key is missing, in this order: existing body `_csrf_token`, body `csrf`, `csrf` inside `datastar`, then a last-resort top-level `csrf` param. A query `_csrf_token` is not a source and does not hide a valid body or `datastar` token. `Plug.CSRFProtection` then checks the body token first, then `x-csrf-token`. The plug skips GET/HEAD/OPTIONS (never CSRF-checked) and decodes `datastar` only when the body has no token, up to `:max_bytes`.

Cookie-authenticated state-changing routes need a real CSRF defense — normally this plug plus `:protect_from_forgery`, or an `x-csrf-token` header (strongest hygiene: the token never lands in a URL), or a deliberately implemented Origin / Fetch-Metadata policy. Session/auth checks and SameSite cookies identify the victim; they do not prove who initiated the request.

On GET/DELETE the token rides in the URL, so it lands in access logs and same-origin `Referer` headers. Validation is unaffected, but redact the entire `datastar` query value from logs/APM and set `Referrer-Policy` to `no-referrer` or `origin` (`same-origin` still sends path/query on same-origin requests).

## Step 7: Update Script Execution & Redirects

The API is nearly identical, just swap `socket` for `conn`. `Dstar.redirect/2,3`
only accepts same-origin path-absolute destinations by default (`/results`,
`?x=1`, `#frag`); off-origin `http`/`https` needs `external: true` or
`allow: ["host"]`. `javascript:`/`data:`/`vbscript:`, protocol-relative URLs,
and URLs with userinfo raise `ArgumentError` before any SSE patch is emitted:

```elixir
# Before
def handle_event("export", _payload, socket) do
  {:noreply,
   socket
   |> execute_script("window.alert('Done!')")
   |> redirect("/results")}
end

# After
def export(conn, _params) do
  conn
  |> Dstar.start()
  |> Dstar.execute_script("window.alert('Done!')")
  |> Dstar.redirect("/results")
end
```

## Step 8: Clean Up

1. **Delete** old view modules (`*_star.ex` or similar) once they've been converted to controllers/handlers.
2. **Delete** any custom `DatastarHTML` mount template module — Dstar doesn't use one.
3. **Remove** `import PhoenixDatastar.Router` from your router.
4. **Remove** `import PhoenixDatastar.Actions` from any modules still referencing it.
5. **Run** `mix compile --warnings-as-errors` to catch any remaining references to PhoenixDatastar modules.

---

## API Mapping Reference

| PhoenixDatastar | Dstar | Notes |
|---|---|---|
| `put_signal(socket, key, val)` | `Dstar.patch_signals(conn, %{key => val})` | Template `data-signals` for initial values |
| `put_signal(socket, map)` | `Dstar.patch_signals(conn, map)` | |
| `update_signal(socket, key, fun)` | Read + transform + `Dstar.patch_signals` | No shortcut — apply the function yourself |
| `assign(socket, key, val)` | N/A | Use controller assigns or local variables |
| `update(socket, key, fun)` | N/A | Use local variables |
| `patch_elements(socket, sel, fn)` | `Dstar.patch_elements(conn, html, selector: sel)` | Render HTML before calling |
| `patch_elements(socket, sel, html)` | `Dstar.patch_elements(conn, html, selector: sel)` | |
| `execute_script(socket, js)` | `Dstar.execute_script(conn, js)` | |
| `redirect(socket, url)` | `Dstar.redirect(conn, url)` | Same-origin path-absolute by default; off-origin `http`/`https` needs `external: true` or `allow: ["host"]` |
| `console_log(socket, msg)` | `Dstar.console_log(conn, msg)` | |
| `event("name")` | `Dstar.post(Module, "name")` or `@post('/path')` | All verbs available: `get`, `put`, `patch`, `delete` |
| `navigate("/path")` | Standard `<a href>` | No soft nav in Dstar |
| `PhoenixDatastar.Router.datastar/3` | Standard `get`/`post` routes | |
| `PhoenixDatastar.Router.datastar_session/3` | N/A | No sessions in Dstar |
| `{:noreply, socket}` | Return `conn` | |
| `{:stop, socket}` | Return `conn` (connection closes naturally) | |
| `handle_info/2` callback | `receive` block in stream loop | |
| `terminate/1` callback | `handle_disconnect/1` on a `Dstar.Page`, `:disconnect` in `Dstar.Stream.run/2` | Best-effort: nothing runs when the process is killed |

Every Dstar function that takes options raises `ArgumentError` on a key its
docs do not list, and so do the options of `use Dstar.Page` and of both plugs.
An option carried over from PhoenixDatastar under a name Dstar does not use
fails when the call runs instead of being ignored.

## Common Patterns Comparison

### Flash messages

```elixir
# Before
def handle_event("save", _payload, socket) do
  socket = assign(socket, flash: %{"info" => "Saved!"})
  {:noreply, patch_elements(socket, "#flash", &render_flash/1)}
end

# After
def save(conn, _params) do
  # ... save logic ...
  html = ~s(<div id="flash" class="alert alert-info">Saved!</div>)

  conn
  |> Dstar.start()
  |> Dstar.patch_elements(html, selector: "#flash")
end
```

### Conditional rendering

```elixir
# Before — use assigns to control render
def handle_event("toggle", _payload, socket) do
  {:noreply, update(socket, :show, &(!&1))}
end

# After — use signals (client-side)
# No server round-trip needed! Use Datastar's data-show:
# <div data-show="$show">...</div>
# <button data-on:click="$show = !$show">Toggle</button>
#
# Or if server logic is needed:
def toggle(conn, _params) do
  signals = Dstar.read_signals(conn)
  conn
  |> Dstar.start()
  |> Dstar.patch_signals(%{show: !signals["show"]})
end
```

### Loading states

```elixir
# Before — signals on socket
def handle_event("search", %{"query" => q}, socket) do
  socket = put_signal(socket, :loading, true)
  results = MyApp.Search.run(q)
  {:noreply,
   socket
   |> put_signal(:loading, false)
   |> put_signal(:results, results)}
end

# After — signals on conn
def search(conn, _params) do
  signals = Dstar.read_signals(conn)
  results = MyApp.Search.run(signals["query"])

  conn
  |> Dstar.start()
  |> Dstar.patch_signals(%{loading: false, results: results})
end
```

```heex
<%!-- In both cases, the template stays the same --%>
<div data-show="$loading">Searching...</div>
```

> **Tip:** For instant feedback, use Datastar's `data-indicator` attribute to show a loading state client-side *before* the server responds, without any server-side signal patching.

---

## FAQ

### Do I need to migrate all at once?

No. You can run both libraries side-by-side during migration since they use different routes and modules. Remove `phoenix_datastar` from your deps only after all views are converted.

### What about session state across requests?

PhoenixDatastar kept state in a GenServer between requests. Dstar is stateless — each request starts fresh. Move persistent state to:

- **The client** (Datastar signals — they're sent with every request)
- **The database** (for data that must survive across sessions)
- **ETS / Agent** (for in-memory shared state)
- **Plug session** (for user-specific server state)

### What about `terminate/1`?

If you used `terminate/1` for cleanup in live views, move what the stream itself acquired (PubSub subscriptions, presence) to `handle_disconnect/1` on a `Dstar.Page`, or to `:disconnect` in `Dstar.Stream.run/2`. Both are best-effort and run nothing when the process is killed, so cleanup that must happen belongs wherever you manage the resource lifecycle (e.g., a supervised process, or database cleanup on session expiry).

### Can I still use HEEx templates?

Yes. Dstar works with standard Phoenix templates. The only difference is you render them in the controller and pass the HTML string to `Dstar.patch_elements/3` instead of returning them from a `render/1` callback.

### What replaces the mount template / DefaultHTML?

Nothing. Your standard Phoenix layout (`root.html.heex`, `app.html.heex`) serves this purpose. Initialize signals with `data-signals` attributes directly in your templates.
`data-signals` attributes directly in your templates.
