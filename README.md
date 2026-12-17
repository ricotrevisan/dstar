# Dstar

[![Hex.pm](https://img.shields.io/hexpm/v/dstar)](https://hex.pm/packages/dstar)
[![Documentation](https://img.shields.io/badge/hex-docs-blue)](https://hexdocs.pm/dstar)

**The batteries-included Datastar toolkit for Elixir.** SSE helpers, event dispatch, CSRF handling, stream deduplication — everything you need to ship Datastar apps, not just the wire protocol.

> Successor to [PhoenixDatastar](https://hex.pm/packages/phoenix_datastar).

**See it running:**

- [dstar.nocode-to-knowcode.com](https://dstar.nocode-to-knowcode.com/) explains
  one inbox built with Dstar and with LiveView, and has a
  [lab](https://dstar.nocode-to-knowcode.com/explained/lab) where you can break
  it on purpose. Source: [dstar-demo](https://github.com/ricotrevisan/dstar-demo).
- [One Billion Beats](https://beats.nocode-to-knowcode.com/rooms/42) is a shared
  drum machine. Open the same room in its
  [LiveView interface](https://beats.nocode-to-knowcode.com/rooms/42?view=live)
  in a second tab and edit one pattern from both. Source:
  [one-billion-beats](https://github.com/ricotrevisan/one-billion-beats).

## Why Dstar?

Other libraries give you SSE primitives and leave the rest to you. Dstar gives you the primitives **and** the utilities you'd end up building yourself:

- **Pages** — `use Dstar.Page` puts render, event handlers, streaming callbacks, and components in one module. One router line wires it.
- **Event dispatch** — One route, unlimited handlers. `Dstar.Plugs.Dispatch` routes events to handler modules by convention, so you never hand-wire a route per action.
- **Safe URL generation** — `Dstar.post/2`, `Dstar.get/2`, and the page/component helpers encode caller values as literal path segments and serialize JavaScript strings. No hand-written URLs or caller text in executable syntax.
- **CSRF handling** — Phoenix wants `_csrf_token`, but Datastar keeps
  `_`-prefixed signals client-side. So the token travels as a non-prefixed
  signal, and `Dstar.Plugs.RenameCsrfParam` maps it back — one plug, one
  `<body>` attribute, and forgery protection just works.
- **Stream deduplication** — `Dstar.Utility.StreamRegistry` gives each user+tab one linearizable active owner and tears replaced SSE streams down with a bounded, generation-safe handover.
- **Console logging** — `Dstar.console_log/2` sends log/warn/error messages straight to the browser DevTools. Debug from the server, read in the browser.
- **Phoenix.HTML support** — `patch_elements` accepts both raw strings and `Phoenix.HTML.safe()` tuples, so HEEx template output works without conversion.

The functional core is still a small bag of functions with no processes. The page layer on top is one behaviour, one plug, and two router macros — all opt-in, all readable. The one optional process — `StreamRegistry` — is opt-in only if you need stream deduplication.

Drop it into any Plug-based app: Phoenix controllers, plain Plug, Bandit. If you have a `%Plug.Conn{}`, you can use Dstar.

## Installation

Add `dstar` to your deps in `mix.exs`:

```elixir
def deps do
  [
    {:dstar, "~> 0.4.0"}
  ]
end
```

Dstar needs Elixir 1.16 or later. Pages need `{:phoenix, "~> 1.7"}` and `{:phoenix_live_view, "~> 1.0"}` in your app (any Phoenix app already has them). The functional core needs neither.

Then add the Datastar client script to your root layout's `<head>`. For production apps, vendor/bundle `datastar.js` in your own assets (or add a Subresource Integrity `integrity` hash and `crossorigin="anonymous"` if loading from a CDN):

```html
<!-- Quick start (vendor locally or add an SRI integrity hash for production) -->
<script type="module" src="https://cdn.jsdelivr.net/gh/starfederation/datastar@v1.0.5/bundles/datastar.js"></script>
```

That's it. No generators, no config, no application callback.

## Quick Start

A page is **one module and one router line**.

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

That's the whole page. Notice what's *absent*:

- No separate controller, HTML, or components module — one file.
- No `handler={...}` / `prefix={...}` threading: `event("increment")`
  resolves its URL in the browser (`location.pathname + '/_event/...'`),
  so path params like `/:workspace_slug` need no server-side plumbing.
- No `Dstar.start()` — event POSTs are SSE by definition, so the
  library starts the stream before calling `handle_event/3`.
- No allowlist registration — the `dstar` route *is* the code
  allowlist, not an authorization check.

> **Routing through `:protect_from_forgery`?** Event POSTs need the CSRF
> token as a signal — one plug plus one `<body>` attribute. See
> [CSRF Protection Setup](#csrf-protection-setup).

An event that no `handle_event/3` clause matches ends as an empty SSE
response and logs one warning: the 200 is already sent by the time the
clause is looked up, so it cannot become a 404. Add a catch-all clause to
answer unknown events yourself. A page with no `handle_event/3` at all
answers its event route with a plain-text 404 before SSE starts, as a page
with no `handle_connect/2` answers its stream route.

### Streaming

Declare how to subscribe; the library owns the receive loop:

```elixir
  # In the same page module:
  def handle_connect(conn, _params) do
    MyAppWeb.Endpoint.subscribe("ticker")
    conn
  end

  def handle_info(%Phoenix.Socket.Broadcast{payload: p}, conn) do
    patch_signals(conn, %{tick: p.count})
  end
```

```heex
<div data-init={connect()} data-on:online__window={connect()}>
  <span data-text="$tick"></span>
</div>
```

The loop checks connection liveness every 30s (tune with
`use Dstar.Page, idle_check: 10_000`) and survives stray messages. Add a
`stream_key/1` callback to enable per-tab stream deduplication via
`Dstar.Utility.StreamRegistry`. If a valid keyed stream cannot claim the
coordinator, Page returns a normal halted 503 before `handle_connect/2` or the
receive loop.

When the stream ends — a `{:halt, conn}`, a dead client, a takeover by a
newer stream for the same key, or a raise in `handle_connect/2` or
`handle_info/2` — the library synchronously releases that exact claim
generation, then calls `handle_disconnect/1` once. A stale takeover message
cannot stop a newer stream reusing the same keep-alive process, and an
escalation cannot kill the process after release returns. App-owned state
(PubSub subscriptions, presence, caches) is yours to release in the optional
callback:

```elixir
def handle_disconnect(conn) do
  if room_id = conn.assigns[:room_id] do
    Phoenix.PubSub.unsubscribe(MyApp.PubSub, "room:#{room_id}")
  end
end
```

After a raise, the callback gets the conn the failing callback was given and
the exception is re-raised once it returns. Nothing `handle_connect/2`
assigned before raising is there, which is why the example reads
`conn.assigns[:room_id]`. A raise inside `handle_disconnect/1` is logged and
does not stop teardown.

This matters on HTTP/1.1 keep-alive, where the connection process outlives
the stream and goes on to serve unrelated requests. It is best-effort: a
process that is killed outright runs nothing (see `handle_disconnect/1` in
the `Dstar.Page` docs).

### Authorization

`dstar/2` exposes three independent routes. Put session-wide
authentication on the surrounding pipeline so it covers GET, event POST,
stream POST, and `dstar_components/2`:

```elixir
scope "/", MyAppWeb do
  pipe_through [:browser, :require_authenticated_user]

  dstar "/settings", SettingsPage
  dstar_components "/ds", [DetailDrawer]
end
```

`mount/2` runs only on the GET. A tenant or ownership check there does
**not** protect a direct `POST /path/_event/:event` or `POST /path` —
those skip `mount/2` and start SSE before `handle_event/3` /
`handle_connect/2` can return a normal 401/403.

Use optional `authorize/2` for page-local checks. It runs after signals
are read and before SSE starts. Halt or send a response to reject;
return the conn (with any assigns you need) to continue:

```elixir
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
```

The route is a *code* allowlist. Interpolating a record id into the
event name is fine; `authorize/2` (or the component handler, before
the first patch or explicit `start/1`) must still prove the current user may touch that id.

### Shared components

UI used across many pages — with its event handlers in the same module:

```elixir
defmodule MyAppWeb.DetailDrawer do
  use Dstar.Component

  def drawer(assigns) do
    ~H"""
    <div id="detail-drawer">
      <input data-on:change={event("change_title:#{@item.id}")} value={@item.title} />
    </div>
    """
  end

  def handle_event(conn, "change_title:" <> id, signals) do
    # The module allowlist only selects this handler. Authorize the
    # record before the first patch commits a 200 SSE response.
    case Items.fetch_for_user(conn.assigns.current_user, id) do
      {:ok, item} ->
        {:ok, _} = Items.update_title(item, signals["title"])
        patch_signals(conn, %{saved: true})

      :error ->
        conn
        |> Plug.Conn.send_resp(403, "Forbidden")
        |> Plug.Conn.halt()
    end
  end
end
```

```elixir
# router.ex — one line for ALL components:
dstar_components "/ds", [MyAppWeb.DetailDrawer]
```

Pages embed `<MyAppWeb.DetailDrawer.drawer item={@item} />` and need zero
`handle_event` clauses for it. If your app mounts routes under a prefix,
declare the dispatch base once in the root layout: `<body data-ds-base={...}>`
(defaults to `/ds`; it must match the base given to `dstar_components/2`,
including any app path prefix). `data-ds-base` is trusted configuration and
must be a local absolute application path beginning with one `/`; the helper
rejects protocol-relative values, dot segments, backslashes, queries, fragments, and controls.

Unlike page handlers, component handlers receive a conn that hasn't started SSE. They can still send an ordinary HTTP error before the first patch.

Unknown events follow the same rule as on a page: an event that no
`handle_event/3` clause matches logs one warning and does not raise. Only the
response differs. Nothing has been sent yet, so a component, like any
`Dstar.Plugs.Dispatch` handler, answers a plain-text 404 where a page ends
its open response empty. A listed module with no `handle_event/3` answers
every event with that 404. Add a catch-all clause to answer unknown events
yourself.

## The functional core

The first signal or element patch opens a chunked 200 SSE response. This also
applies to scripts and redirects, which send element patches. Chain further
patches on the returned conn:

```elixir
conn
|> Dstar.patch_signals(%{saving: false})
|> Dstar.patch_elements(html, selector: "#results")
```

Automatic startup requires an unhalted conn in `:unset` state with status
`nil` or `200`. It never replaces a prepared response. Keep `Dstar.start/1`
when you need headers sent early or want to send raw events. For keyed
streams, claim the key with `Dstar.Stream.open/2` before any patch.

*Everything above is built from these functions. Use them directly in plain controllers, custom plugs, or anywhere you have a `%Plug.Conn{}` — pages are optional sugar, the core is the contract.*

Everything goes through the `Dstar` convenience module, which delegates to the lower-level modules listed below. Full signatures, options and examples live in the [API docs](https://hexdocs.pm/dstar/Dstar.html) — this table is a map, not a reference.

| Function | Does |
|----------|------|
| `start/1` | Open an SSE connection (`text/event-stream`, no-cache, chunked). |
| `start_stream/2,3` | Atomically claim and open a per-tab SSE stream. Keyed claim failure returns a halted non-SSE 503; arity 3 accepts `:max_bytes` and `:claim_timeout`. |
| `check_connection/1` | `{:ok, conn}` / `{:error, conn}` — is the client still there? |
| `fetch_signals/1,2` | Safely fetch object-only signals and return `{:ok, signals, conn}` or an input error with the updated conn. |
| `read_signals/1` | Read signals only when body/query params are already fetched. |
| `patch_signals/2,3` | Patch signals on the client. A `nil` value removes the signal, and everything under it, from the browser's store; there is no separate function for it. The page does not change: elements bound to a removed signal keep what they showed and stop updating, so to hide or clear something patch an empty value (`patch_signals(conn, %{error: ""})`). |
| `nudge/2,3` | Tell tabs a collection changed, so each reloads with its own filters. |
| `patch_elements/2,3` | Patch DOM elements. Needs a `:selector`, or ids on the HTML roots. |
| `remove_elements/2,3` | Remove DOM elements by selector. Rejects `:selector` and `:mode`. |
| `append_elements/3,4` | Append HTML as the last child of a container. Rejects `:selector` and `:mode`. |
| `upsert_elements/2,3` | Morph the element whose id matches the HTML root. Rejects `:selector` and `:mode`. |
| `execute_script/2,3` | Run JavaScript on the client. |
| `redirect/2,3` | Navigate the client. Same-origin path-absolute by default; off-origin `http`/`https` needs `external: true` or `allow:`. |
| `console_log/2,3` | Log to the browser console. The message is encoded as data, so user input in it cannot run as script. |
| `post/1,2,3` `get/1,2,3` `put/1,2,3` `patch/1,2,3` `delete/1,2,3` | Build `@post(...)`-style action expressions for Datastar attributes. Arity 1 is the dynamic form (`Dstar.post("increment")`), which resolves and encodes the module client-side. |

Every function that takes options raises `ArgumentError` on a key its docs do
not list, so a misspelt `selectr:` or `max_byte:` cannot pass silently. The
message names the function, the keys it rejected and the keys it accepts. The
same holds for the options of `use Dstar.Page`, checked when the page
compiles, and for both plugs, checked in `init/1`.

### Safe signal input

Signal documents are JSON **objects**. Arrays, scalars, and `null` are rejected;
malformed JSON is not treated as an empty object. Page routes and
`Dstar.Plugs.Dispatch` return 400 for malformed/non-object input and 413 for an
oversized payload, before SSE or an application handler starts. Their raw-input
limit defaults to 1,000,000 bytes. Pages can set
`use Dstar.Page, max_signal_bytes: ...`; Dispatch accepts the same plug option.

Phoenix normally runs `Plug.Parsers` first, so controller actions can use
`Dstar.read_signals/1` on the already-fetched map. Bound the parser too — Dstar
cannot recover the original byte size after parsing:

```elixir
plug Plug.Parsers,
  parsers: [:json],
  json_decoder: Jason,
  length: 1_000_000,
  read_length: 1_000_000
```

A plain Plug that still owns the raw body must use the conn-returning API:

```elixir
case Dstar.fetch_signals(conn, max_bytes: 64_000) do
  {:ok, signals, conn} ->
    Dstar.patch_signals(conn, process(signals))

  {:error, reason, conn} ->
    Dstar.Signals.send_error(conn, reason) # 400, or 413 for :too_large
end
```

Always thread the returned conn; `Plug.Conn.read_body/2` updates adapter/body
state. GET uses the `datastar` query parameter; DELETE uses it when present
and otherwise the JSON body (Datastar v1.0.0 to v1.0.5 send the query
parameter; the release candidates before v1.0.0 sent a body). The query
path enforces the same configured byte limit before JSON decoding. Missing signals and an empty raw
body mean `%{}`; an explicitly empty `datastar=` value is malformed.

### Safe action URL values

Core, Page, and Component actions share one URL builder. Event names and
literal module values are UTF-8 percent-encoded as **one route segment**, so
`/`, `\`, `?`, `#`, `%`, quotes, controls, and Unicode arrive at the handler
as data rather than executable syntax or URL structure. Empty, `.` and `..`
segments raise `ArgumentError` because browsers normalize them. The default
dynamic module signal is encoded under the same rules at runtime; `module:` is
a literal module override, not JavaScript or a signal name.

A core `prefix:` must be a local absolute application path beginning with one
`/`. Relative, protocol-relative/cross-origin, dot-segment, backslash, query, fragment, and
control-containing, malformed-percent, and non-UTF-8 prefixes raise `ArgumentError`.

The action helpers raise `ArgumentError` on an option they do not list, so a
misspelt key such as `prefx:` cannot quietly build a different URL.
`Dstar.post(module, event, opts)` and the other verbs accept only `:prefix`,
`Dstar.post(event, opts)` only `:module`, `event/2` only `:opts` (and
`verb: :post`), and `connect/1` only `:opts` and `:include_search`.

`event(..., opts: "...")` and `connect(opts: "...")` accept a raw JavaScript
options object for developer-authored Datastar configuration. This is an
explicit **trusted-code escape hatch**: never interpolate request parameters,
stored values, slugs, or other data into `:opts`. Put data in event/module
values or signals instead.

Page and component events are POST-only. `dstar/2` and `dstar_components/2`
register only POST routes for them, so `event/2` always emits `@post` and
raises `ArgumentError` when given a `:verb` other than `:post`. For GET, PUT,
PATCH or DELETE, define the route yourself and build the expression with
`Dstar.get/2`, `Dstar.put/2`, `Dstar.patch/2` or `Dstar.delete/2`.

## Real-time Streaming

With `Dstar.Page`, declare subscriptions in `handle_connect/2` and implement `handle_info/2` — the library owns the loop (see Quick Start). Plain controllers get the same loop from `Dstar.Stream`:

```elixir
defmodule MyAppWeb.TickerController do
  use MyAppWeb, :controller

  def stream(conn, _params) do
    case Dstar.Stream.open(conn) do
      {:ok, conn} ->
        Dstar.Stream.run(conn,
          connect: fn conn ->
            Phoenix.PubSub.subscribe(MyApp.PubSub, "ticker")
            conn
          end,
          info: fn {:tick, count}, conn -> Dstar.patch_signals(conn, %{tick: count}) end,
          disconnect: fn _conn -> Phoenix.PubSub.unsubscribe(MyApp.PubSub, "ticker") end
        )

      {:error, conn} ->
        # Plain HTTP error (400/413/503), never SSE. Don't subscribe.
        conn
    end
  end
end
```

`:connect` runs once after SSE starts, `:info` gets every application message
(return `{:halt, conn}` to end the stream), and `:disconnect` runs once when
the stream ends: the client went away, a callback halted or raised, a
newer stream took over, or the server is shutting down (see
`Dstar.Stream` for which adapters let it run then). After a raise the error is re-raised once
`:disconnect` returns. A write that fails because the client has gone is not
a raise: the stream ends at that write and nothing is logged above debug
level. The connection is probed every `:idle_check` ms
(default 30s), however many messages arrive in between. `run/2` also handles the adapter and takeover messages a
hand-written `receive` easily gets wrong, such as leaving Bandit's HTTP/2
flow-control messages and Thousand Island's `:read_timeout` alone.

A loop that must own its `receive` can still call `Dstar.start/1` (or
`Dstar.start_stream/2,3`) and recurse by hand; that lower-level path remains
supported, but those adapter and takeover details are then yours to handle,
and so is noticing a client that has left: write on a timer with
`Dstar.check_connection/1`.

**Template:**

Use `@post` with `retryMaxCount: Infinity` — Datastar handles reconnection
automatically. Add `data-on:online__window` to reconnect when the browser
comes back online (laptop lid, WiFi drop, etc.):

```heex
<div data-signals:tick="0"
     data-init="@post('/ticker/stream', {retryMaxCount: Infinity})"
     data-on:online__window="@post('/ticker/stream', {retryMaxCount: Infinity})">
  <span data-text="$tick"></span>
</div>
```

Reconnecting needs nothing from the server. Datastar's built-in retry handles
dropped connections, and `online__window` re-establishes the stream when the
network returns.

Noticing that a client has left is a separate, server-side job: a stream
process learns it only when a write fails. `Dstar.Stream.run/2` and
`Dstar.Page` streams write an SSE comment every `:idle_check` ms for that
reason. A hand-written loop has to do the same.

The library provides the SSE plumbing. Your app provides the PubSub topic and the business logic.

## Live Collections

Keeping a list current in every open tab is the most common streaming payload, and the obvious approach is a trap. The stream opened at page load and SSE is one-way, so it can never learn a tab's *current* filter, sort or page — blindly appending or morphing rows produces silently wrong UIs in every tab that isn't showing a plain feed.

The default is the **nudge**: push only "this data changed", and let each tab re-run its own load action, which carries that tab's signals.

```elixir
# Default — correct for filtered/sorted/paginated views
def handle_info({:posts_changed, _}, conn), do: nudge(conn, "posts")

# Fast path — plain, unfiltered feed only
def handle_info({:post_created, post}, conn),
  do: append_elements(conn, post_row(%{post: post}), "#posts")
```

```heex
<div id="posts" {on_nudge("posts", event("reload"))}>
```

Full pattern, DOM-id discipline and the consistency window: [Live collections](usage-rules/live-collections.md).

## Stream Deduplication (Optional)

With full-page navigation, SSE stream processes don't learn the client
disconnected until they try to write — which only happens on the next
PubSub broadcast or keepalive tick. In the meantime, zombie processes
hold subscriptions, run wasted DB queries on every broadcast, and on
HTTP/1.1 can exhaust the browser's 6-connection-per-origin limit.

`Dstar.Utility.StreamRegistry` fixes this. Its opt-in coordinator makes
claims linearizable: every user+tab key has one active owner, even when many
requests race. A new owner receives the key atomically, while the previous
generation gets a graceful Page teardown window and then bounded kill
escalation if it refuses to release.

This is the **one process** in Dstar. It's opt-in: if you don't need it,
the library stays zero-process. If you do, you add one child to your
existing supervision tree.

> With `Dstar.Page`, just define a `stream_key/1` callback — `Dstar.Page.Plug` claims the key for you. In a plain controller, pass `key:` to `Dstar.Stream.open/2` (step 3).

### 1. Add to your supervision tree

```elixir
# lib/my_app/application.ex
children = [
  Dstar.Utility.StreamRegistry,
  # ...
]
```

### 2. Add a `tabId` signal to your root layout

```heex
<body data-signals:tab-id="sessionStorage.getItem('_ds_tab') || (() => { const id = crypto.randomUUID(); sessionStorage.setItem('_ds_tab', id); return id; })()">
```

`sessionStorage` is per-tab — each tab gets its own UUID that persists
across navigations but is unique per tab. Multiple tabs work independently.

> **Why `tab-id` and not `tabId`?** HTML lowercases attribute names, so
> `data-signals:tabId` arrives as `tabid` and creates a signal named
> `tabid` — which never matches the `tabId` the registry reads, leaving
> dedup silently disabled. Datastar camelizes on hyphens, so `tab-id`
> is what produces `tabId`. This applies to every multi-word
> `data-signals:*` / `data-bind:*` attribute.

> **Why not `_tabId`?** Datastar treats `_`-prefixed signals as client-only
> and never sends them to the server. The signal needs to reach the backend,
> so it must not have a `_` prefix.

### 3. Pass a `key:` when opening controller streams

```elixir
case Dstar.Stream.open(conn, key: scope.user.id) do
  {:ok, conn} ->
    Dstar.Stream.run(conn,
      connect: fn conn ->
        Phoenix.PubSub.subscribe(MyApp.PubSub, "updates")
        conn
      end,
      info: &handle_update/2
    )

  {:error, conn} ->
    # 400/413 (bad signals) or 503 (claim refused): ordinary non-SSE
    # response. Do not subscribe.
    conn
end
```

The key is any term that identifies the user or session
(e.g., `user.id`, `{user.id, workspace.id}`). Always scope it to the
authenticated user or session — a shared key lets another user who knows or
guesses `tabId` replace that stream. The coordinator keys on
`{scope_key, tab_id}` so different users and different tabs never collide.
SSE starts only after a keyed claim succeeds. If that claim
fails (including a coordinator timeout, default 5s, set with
`claim_timeout:`), it fails closed with a
halted, plain-text 503 conn — never an undeduplicated stream advertised as
deduplicated.

If no usable `tabId` signal is present, the stream intentionally falls
back to an unkeyed `Dstar.start/1` so existing streams keep working during
rollout. That unkeyed fallback is different from a failed claim.
`Dstar.Stream.run/2` releases the claim before `:disconnect` (and
`Dstar.Page` before `handle_disconnect/1`), and recognises only its own
takeover signal, so a stale one on a reused keep-alive process cannot end
the next stream.

For a loop that must own its `receive`, the lower-level equivalent is
`Dstar.start_stream/2,3` plus `Dstar.Utility.StreamRegistry.release/1`:

```elixir
conn = Dstar.start_stream(conn, scope.user.id)

if conn.halted do
  conn
else
  try do
    loop(conn)
  after
    Dstar.Utility.StreamRegistry.release(conn)
  end
end
```

Recognising takeover and not swallowing adapter messages is then up to your
loop — the reason `Dstar.Stream.run/2` exists.

### What it does

| Scenario | Before | After |
|---|---|---|
| User clicks 5 pages in 3s (same tab) | 5 zombie processes doing wasted PubSub work | 1 active owner; displaced generations are tracked through bounded teardown |
| 3 tabs open | 3 streams (fine) | 3 active owners (unchanged) |
| Concurrent reconnect burst | Claim/register race can leave an untracked stream | Claims are serialized; final claimant is the sole active owner |

### Deduplication vs. auto-reconnect

A replaced stream that ends **cleanly** — the ordinary HTTP/1.1 takeover,
where the loop halts and the response terminates properly — does not
reconnect: the Datastar client only reconnects after a clean end when you
set `retry: "always"` (the default is `"auto"`).

When the takeover ends the stream as a **transport error** instead, the two
features fight: tab A reconnects, replacing tab B, which reconnects,
forever. That happens on HTTP/2 (the stream process is killed outright
rather than halting) and on the registry's kill escalation.

`retryMaxCount` cannot stop that loop. It counts *consecutive failures to
connect*, and the client resets it — and the backoff interval — on every
200, so a loop that connects successfully each pass never accumulates a
budget. Only `0` breaks the cycle:

```heex
<div data-init={connect(opts: "{retryMaxCount: 0}")}>
```

Note this also disables reconnection after ordinary network blips, so
apply it to the deduplicated stream, not indiscriminately.

## SSE Connection Limits & HTTP/2

Browsers allow only **6 concurrent HTTP/1.1 connections per domain**. Each
SSE stream holds one connection open. With rapid navigation, zombie streams
(server hasn't noticed the client left yet) plus the new page's stream can
exhaust the pool — silently stalling **all** requests to that domain: fetches,
asset loads, even page navigation. The page appears to hang with no error.

**HTTP/2 fixes this.** It multiplexes ~100 streams over a single TCP
connection, so SSE streams no longer compete with other requests. Bandit
(Phoenix's default adapter) auto-negotiates HTTP/2 over TLS — no extra
config beyond enabling HTTPS.

### Enable HTTPS in dev

The fast path is the built-in task ([mkcert](https://github.com/FiloSottile/mkcert) required, `brew install mkcert nss` on macOS):

```bash
mix dstar.https
```

It adds a `my-app.test` entry to `/etc/hosts` and generates a
**browser-trusted** certificate via mkcert's local CA — no certificate
warnings, and tools that reject self-signed certs keep working. It asks
before touching anything (`--dry-run` to preview, `mix help dstar.https`
for all options), then prints the `config/dev.exs` snippet to apply.
Steps 3–4 and 6 below still apply.

#### Manual setup (no mkcert)

1. Generate a self-signed certificate:

```bash
mix phx.gen.cert
```

If `mix phx.gen.cert` fails (missing `:public_key` on some OTP versions), use openssl:

```bash
mkdir -p priv/cert
openssl req -new -newkey rsa:2048 -days 365 -nodes -x509 \
  -subj "/CN=localhost" \
  -keyout priv/cert/selfsigned_key.pem \
  -out priv/cert/selfsigned.pem
```

2. Switch `http:` to `https:` in `config/dev.exs`:

```elixir
config :my_app, MyAppWeb.Endpoint,
  https: [
    ip: {127, 0, 0, 1},
    port: 4000,
    cipher_suite: :strong,
    keyfile: "priv/cert/selfsigned_key.pem",
    certfile: "priv/cert/selfsigned.pem"
  ],
  url: [host: "localhost", scheme: "https"]
  # ...
```

3. If `config/runtime.exs` sets `http: [port: ...]` for dev, change it to `https:` too.

4. Add `priv/cert/` to `.gitignore` — each developer generates their own.

5. Open `https://localhost:4000` and accept the self-signed cert warning once.

6. **Tidewave users:** switching to HTTPS means Tidewave's MCP endpoint
   (plain HTTP) is no longer auto-discovered. Re-add it explicitly:

   ```bash
   claude mcp add tidewave --transport http http://localhost:4000/tidewave/mcp -s local
   ```

### Alternative: terminate TLS at a local proxy (Caddy)

`mix dstar.https` puts HTTPS inside your app. A local reverse proxy puts
it in front instead — your app keeps serving plain HTTP on one port, and
the proxy handles TLS and HTTP/2. The connection limit is browser-side,
so fixing the browser↔proxy hop is enough.

Prefer this when you run several projects locally, or want zero TLS
config in the app.

1. Install and trust Caddy's local CA (once, for all projects):

   ```bash
   brew install caddy
   sudo caddy trust
   ```

2. Create a `Caddyfile` (e.g. `/opt/homebrew/etc/Caddyfile`):

   ```
   my-app.localhost {
       reverse_proxy localhost:4000
   }
   ```

3. Run it: `brew services start caddy`

4. Tell Phoenix its public URL in `config/dev.exs` (keep the `http:` key):

   ```elixir
   url: [host: "my-app.localhost", port: 443, scheme: "https"],
   ```

Open `https://my-app.localhost`. No `/etc/hosts` edits — `*.localhost`
always resolves to loopback. No per-project certs — every future project
is one more 3-line block. Caddy auto-detects `text/event-stream` and
streams SSE unbuffered. And since the app itself stays plain HTTP,
Tidewave's MCP endpoint keeps working with no reconfiguration.

### Verify HTTP/2 is active

Open DevTools → Network tab → right-click column headers → enable
**Protocol**. All requests should show `h2`.

### Recommendation

Use **Stream Deduplication** (previous section) and **HTTP/2** together.
Dedup kills zombie processes server-side so they stop doing wasted DB
queries. HTTP/2 prevents client-side connection exhaustion so the browser
never stalls. Either one helps on its own; both together eliminate the
problem entirely.

## Without Dispatch

You can skip both the page model and the dispatch plug entirely and use plain controller actions:

```elixir
# router.ex
post "/counter/increment", CounterController, :increment
```

```elixir
# controller — Phoenix's Plug.Parsers already populated body_params
def increment(conn, _params) do
  signals = Dstar.read_signals(conn)
  count = (signals["count"] || 0) + 1

  conn
  |> Dstar.start()
  |> Dstar.patch_signals(%{count: count})
end
```

```heex
<button data-on:click="@post('/counter/increment')">+1</button>
```

Dispatch gives you convention and a single route. Plain controllers give
you full routing control. Both use the same Dstar functions underneath.

## CSRF Protection Setup

Phoenix expects the CSRF token in the `_csrf_token` body param — and
Datastar can't deliver that: its `_`-prefixed signal keys are
front-end-only and never sent to the backend. So we do a little shimming:
carry the token as a non-prefixed signal, and one plug copies it into
`_csrf_token` before `Plug.CSRFProtection` runs.

### The signal pattern (pages, components, and helper routes alike)

1. Add the plug to your browser pipeline, before `:protect_from_forgery`:

```elixir
plug Dstar.Plugs.RenameCsrfParam
plug :protect_from_forgery
```

2. Expose the token as a **non-prefixed** signal in your root layout:

```heex
<body data-signals:csrf={Dstar.js_value(get_csrf_token())}>
```

Because `csrf` is not `_`-prefixed, Datastar includes it in every request.
How it travels depends on the HTTP method:

- **POST / PUT / PATCH** — in the JSON request body, as a top-level param.
- **GET / DELETE** — in the `datastar` URL query parameter (`?datastar={...}`),
  since these methods carry no body.

The plug copies the token into `body_params["_csrf_token"]` from either
channel, where `Plug.CSRFProtection` looks. This one setup covers page
`event()` POSTs, stream `connect()` POSTs, component events, and the
state-changing verb helpers (`post`, `put`, `patch`, `delete`) — including
`Dstar.delete/2,3`, which `:protect_from_forgery` does check. GET, HEAD and
OPTIONS pass through untouched, since `Plug.CSRFProtection` never validates
them — keep `GET` handlers safe and idempotent. A body no parser fetched
(e.g. a `text/plain` POST) also passes through untouched. The `datastar` value
is decoded only when the body has no token, and only up to `:max_bytes` — set
it to your smallest `:max_signal_bytes`
(`plug Dstar.Plugs.RenameCsrfParam, max_bytes: 64_000`).

> **Minimum `plug_crypto` version:** Ensure your app resolves `plug_crypto >= 2.2.1`
> (patches CVE-2026-105963). `RenameCsrfParam` also ignores non-binary token values
> so wrong-typed request data never reaches `Plug.Crypto`.

When more than one token is present, `RenameCsrfParam` only writes
`body_params["_csrf_token"]` if that key is missing, in this order:
existing body `_csrf_token`, the body `csrf` signal, `csrf` inside the
`datastar` query param, then a last-resort top-level `csrf` param. A
query-string `_csrf_token` is not a source and does not hide a valid body
or `datastar` token. `Plug.CSRFProtection` then checks the body token
first, then the `x-csrf-token` header.

Only binary values are treated as tokens. If the `csrf` signal carries
any other type — `nil`, a list (`?csrf[]=x`), a number from a JSON body —
the plug ignores it, and `Plug.CSRFProtection` fails the request with its
usual invalid-token error instead of `Plug.Crypto` seeing a wrong-typed
argument (the pattern CVE-2026-105963 hardened).

#### CSRF is not optional for cookie-authenticated mutations

Session and auth checks identify the victim; they do not prove who
initiated the request. A hostile same-site origin — or a cross-site origin
under permissive cookie settings — can POST to a predictable event or
dispatch route without reading the SSE response. SameSite cookies and
login checks are defense-in-depth, not CSRF validation.

Cookie-authenticated state-changing Datastar routes need a real CSRF
defense:

- **Default:** `Dstar.Plugs.RenameCsrfParam` then `:protect_from_forgery`.
- **Strongest hygiene:** send `x-csrf-token` from a custom Datastar action.
  `Plug.CSRFProtection` accepts that header directly, and the token never
  lands in a URL.
- **Alternative:** a deliberately implemented Origin / Fetch-Metadata
  policy of comparable strength. Skipping `:protect_from_forgery` without
  one of these is not a supported setup.

#### A note on GET/DELETE and the token in URLs

The token riding on every request is the point of this setup, but on
GET/DELETE that means a per-session credential ends up in the **URL query
string**, which flows into server/proxy access logs and same-origin
`Referer` headers. Validation is unaffected — `Plug.CSRFProtection` still
compares the token cryptographically against the session-derived value —
but if that exposure matters to you:

- Redact the entire `datastar` query value from access/proxy logs and APM
  (the token is nested JSON, not a `_csrf_token` field).
- Set `Referrer-Policy` to `no-referrer` or `origin`. `same-origin` still
  sends the full URL — including the query — on same-origin requests.
- Prefer `x-csrf-token` header transport when you want the token out of
  URLs entirely.

## Configuration

Dstar reads one key from the `:dstar` application environment. Everything
else is an option on the function, plug or `use` it belongs to.

| Key | Values | Default |
|-----|--------|---------|
| `debug_errors` | `false`, `true`, `:force` | `false` |

### `debug_errors` (development only)

```elixir
# config/dev.exs
config :dstar, debug_errors: true
```

When a `Dstar.Page` callback (`handle_event/3`, `handle_connect/2` or
`handle_info/2`) raises, Dstar logs the crash and re-raises. With
`debug_errors` on, it also sends the crash to the browser console over the
open SSE stream, so you see it next to the click that caused it. An event
that no `handle_event/3` clause matches is not a crash: it logs a warning on
the server and nothing is relayed.

A client that goes away is not a crash either. Datastar cancels a request
when a newer one from the same element replaces it, as in a debounced search
field. A write that fails because the client has gone stops the callback
there, so the code after it does not run, and nothing is logged above debug
level. On a stream, `handle_disconnect/1` then runs once. The same holds for
`Dstar.Plugs.Dispatch` handlers and `Dstar.Stream.run/2`.

What it sends is the exception message and the stack trace: module names,
file paths and line numbers. Call arguments, the conn and sensitive keys
(passwords, tokens, the CSRF token) are redacted, as they are in the log.
Anything else the exception message interpolates is sent as written. That is
why it is for development only.

| Value | What reaches the browser |
|-------|--------------------------|
| `false` | Nothing. |
| `true` | The crash, but only while the app runs under Mix and `Mix.env()` is `:dev` (`mix phx.server`, `iex -S mix`). In a release, or in any other Mix environment, nothing is sent and each crash logs a warning saying so. |
| `:force` | The crash, everywhere. For a development machine you reach remotely that runs a release or another Mix environment. Never set it where real users connect. |

The server-side `Logger.error` is the same for all three.

## Lower-level Modules

The `Dstar` module delegates to these. Use them directly when you need more control.

| Module | Functions |
|--------|-----------|
| `Dstar.Page` | behaviour + `use` macro: `mount/2`, `authorize/2`, `render/1`, `handle_event/3`, `handle_connect/2`, `handle_info/2`, `stream_key/1`, `handle_disconnect/1` |
| `Dstar.Page.Plug` | request driver: handles page, event, and stream actions |
| `Dstar.Component` | shared UI with colocated event handlers |
| `Dstar.Router` | `dstar/2` (page routes), `dstar_components/2` (dispatch route) |
| `Dstar.Test` | `sse_events/1`, `patched_signals/1`, `assert_patched_signals/2`, `assert_patched_element/2` — each takes a conn or a raw SSE body string |
| `Dstar.Stream` | `open/1,2`, `run/1,2` — long-lived SSE stream with an owned receive loop, optional per-tab `key:` |
| `Dstar.SSE` | `start/1`, `check_connection/1`, `send_event/3,4`, `send_event!/3,4`, `format_event/2,3` |
| `Dstar.Signals` | `fetch/1,2`, `read/1`, `send_error/2`, `patch/2,3`, `patch_raw/2,3`, `nudge/2,3`, `format_patch/1,2` |
| `Dstar.Elements` | `patch/2,3`, `remove/2,3`, `append/3,4`, `upsert/2,3`, `format_patch/1,2`, `format_remove/1,2` |
| `Dstar.Actions` | `post/1,2,3`, `get/1,2,3`, `put/1,2,3`, `patch/1,2,3`, `delete/1,2,3`, `on_nudge/2`, `js_value/1`, `encode_module/1`, `decode_module/1` |
| `Dstar.Scripts` | `execute/2,3`, `redirect/2,3`, `console_log/2,3` |
| `Dstar.Plugs.Dispatch` | Standard Plug for dynamic event routing |
| `Dstar.Plugs.RenameCsrfParam` | Standard Plug for CSRF param compatibility |
| `Dstar.Utility.StreamRegistry` | Opt-in per-tab stream deduplication (see [Stream Deduplication](#stream-deduplication-optional)) |

## Ecosystem

Community-built libraries and resources that work with Dstar. These are maintained outside this package — check each project's own docs and release notes before depending on it.

### UI component libraries

- [shadcn_ui](https://hex.pm/packages/shadcn_ui) — pure functional Phoenix components that render pure CSS controls, built for the Datastar + SSE stack, by [@pcharbon70](https://github.com/pcharbon70). [Demo](https://pcharbon70-shadcn-ui-demo.fly.dev/) · [Docs](https://shadcn-ui.hexdocs.pm/readme.html)

### Datastar's own component layer

- [Rocket](https://data-star.dev/reference/rocket) — Datastar's web-component API (MIT, formerly Datastar Pro), by the [Star Federation](https://github.com/starfederation). Reach for it when a control needs real client-side state; plain Dstar signals and `Dstar.Component` cover the rest.
- [Starbase](https://starbase.zweiundeins.gmbh/) — a community gallery of copy-and-paste Rocket components by [@zweiundeins](https://github.com/zweiundeins), in case one already exists for what you're building.
- [PD rockets](https://derekr.github.io/pd-rockets/documentation/index.html) — vendorable [Rocket](https://data-star.dev/reference/rocket) components for drag-and-drop surfaces (kanban, sortable lists, bento grid, file tree) and contextual menus, by [@derekr](https://github.com/derekr). Backend-neutral; point its semantic events at any backend, Dstar included. Early and evolving (Beerware).

Building something on Dstar? Open an issue and we'll add it here.

## Stability

The current stable release is 0.4.x, where a minor release may still change
behaviour: read the [changelog](CHANGELOG.md) before upgrading.

1.0 is in release candidate. To try it:

```elixir
{:dstar, "~> 1.0.0-rc.2"}
```

[Upgrading to 1.0](docs/upgrading-to-1.0.md) lists what changes for an app
on 0.4, and [Stability and versioning](docs/stability.md) states what 1.0
promises: which modules are public, what a major version protects, and which
Elixir, Phoenix and Datastar versions are supported. Only bug fixes land
between the release candidate and 1.0.0.

## Dependencies

The functional core needs just two:

- [`plug`](https://hex.pm/packages/plug) — Conn manipulation
- [`jason`](https://hex.pm/packages/jason) — JSON encoding/decoding

The page layer (`Dstar.Page`, `Dstar.Component`, `Dstar.Router`) also needs
[`phoenix`](https://hex.pm/packages/phoenix) and
[`phoenix_live_view`](https://hex.pm/packages/phoenix_live_view). Both are
optional dependencies: Dstar does not pull them in, so they must be in your
app's own deps (any Phoenix app already has them).

## License

MIT
