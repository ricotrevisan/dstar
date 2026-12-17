# Dstar API Patterns

Copy-pasteable code examples for common Dstar use cases.

## Signal input boundary

The controller examples below use `Dstar.read_signals/1` because Phoenix's
`Plug.Parsers` has already produced a body-param map. Configure that parser
with bounded `:length` and `:read_length` values. It must accept JSON objects;
Dstar Page/Dispatch reject malformed or non-object signal documents with 400
and raw inputs over their `:max_signal_bytes` limit with 413.

A plain Plug that still owns the raw body must use the conn-returning API:

```elixir
case Dstar.fetch_signals(conn, max_bytes: 64_000) do
  {:ok, signals, conn} ->
    Dstar.patch_signals(conn, process(signals))

  {:error, reason, conn} ->
    Dstar.Signals.send_error(conn, reason)
end
```

`:max_bytes` is the only option `fetch_signals/2` takes. Like every Dstar
function, plug and `use`, it raises `ArgumentError` on an option it does not
accept, so a misspelt `max_byte:` fails instead of leaving the default limit
in place.

Always pass that returned conn forward. GET/DELETE carry the same JSON in the
`datastar` query parameter and are checked against the same byte limit before
decoding. A DELETE without `datastar` reads its JSON body instead.

## Stateless Counter

**Controller:**
```elixir
defmodule MyAppWeb.CounterController do
  use MyAppWeb, :controller
  
  def increment(conn, _params) do
    signals = Dstar.read_signals(conn)
    count = (signals["count"] || 0) + 1
    
    conn
    |> Dstar.start()
    |> Dstar.patch_signals(%{count: count})
  end
  
  def decrement(conn, _params) do
    signals = Dstar.read_signals(conn)
    count = max((signals["count"] || 0) - 1, 0)
    
    conn
    |> Dstar.start()
    |> Dstar.patch_signals(%{count: count})
  end
end
```

**Template:**
```heex
<div data-signals:count="0">
  <p>Count: <span data-text="$count"></span></p>
  <button data-on:click="@post('/counter/increment')">+</button>
  <button data-on:click="@post('/counter/decrement')">-</button>
</div>
```

## DOM Patching with Server-Rendered HTML

**Controller:**
```elixir
defmodule MyAppWeb.TodoController do
  use MyAppWeb, :controller
  
  def add_todo(conn, _params) do
    signals = Dstar.read_signals(conn)
    
    todo = %{
      id: UUID.uuid4(),
      text: signals["new_todo"],
      done: false
    }
    
    # Persist
    {:ok, _} = Todos.create_todo(todo)
    
    # Render partial
    html = Phoenix.Template.render_to_string(
      MyAppWeb.TodoView,
      "todo_item.html",
      todo: todo
    )
    
    conn
    |> Dstar.start()
    |> Dstar.patch_elements(html, selector: "#todo-list", mode: :append)
    |> Dstar.patch_signals(%{new_todo: ""})
  end
  
  def delete_todo(conn, _params) do
    signals = Dstar.read_signals(conn)
    todo_id = signals["deleting_id"]
    
    # Authorize ownership before mutating or starting SSE, and build the DOM
    # selector from the verified record id rather than raw signal input.
    case Todos.delete_for_user(conn.assigns.current_user, todo_id) do
      {:ok, todo} ->
        conn
        |> Dstar.start()
        |> Dstar.remove_elements("#todo-#{todo.id}")

      :error ->
        conn
        |> Plug.Conn.send_resp(403, "Forbidden")
        |> Plug.Conn.halt()
    end
  end
end
```

**Partial (todo_item.html.heex):**
```heex
<li id={"todo-#{@todo.id}"} class="todo-item">
  <span><%= @todo.text %></span>
  <button data-signals:deleting_id={Dstar.js_value(@todo.id)}
          data-on:click="@delete('/todos/delete')">
    Delete
  </button>
</li>
```

## Real-time Streaming

**Controller:**
```elixir
defmodule MyAppWeb.FeedController do
  use MyAppWeb, :controller
  
  def live_feed(conn, _params) do
    user_id = conn.assigns.current_user.id
    
    # Subscribe BEFORE start
    Phoenix.PubSub.subscribe(MyApp.PubSub, "feed:#{user_id}")
    
    # Open SSE connection
    conn = Dstar.start(conn)
    
    # Enter receive loop
    stream_loop(conn)
  end
  
  defp stream_loop(conn) do
    receive do
      {:new_message, message} ->
        conn = Dstar.patch_signals(conn, %{
          latest_message: message.text,
          message_count: message.total_count
        })
        stream_loop(conn)
      
      {:notification, notification} ->
        html = Phoenix.Template.render_to_string(
          MyAppWeb.NotificationView,
          "notification.html",
          notification: notification
        )
        
        conn = Dstar.patch_elements(
          conn,
          html,
          selector: "#notifications",
          mode: :prepend
        )
        stream_loop(conn)
    after
      # The loop learns that the client left only when a write fails, so
      # write an SSE comment on a timer and stop when it does.
      30_000 ->
        case Dstar.check_connection(conn) do
          {:ok, conn} -> stream_loop(conn)
          {:error, conn} -> conn
        end
    end
  end
end
```

**Template:**
```heex
<div data-init="@post('/feed/live', {retryMaxCount: Infinity})"
     data-on:online__window="@post('/feed/live', {retryMaxCount: Infinity})"
     data-signals:latest_message="''"
     data-signals:message_count="0">
  
  <div id="notifications" class="notifications"></div>
  
  <div class="status">
    <p data-text="$latest_message"></p>
    <span data-text="`${$message_count} messages`"></span>
  </div>
</div>
```

### Add atomic per-tab deduplication

Add `Dstar.Utility.StreamRegistry` to the supervision tree and a
sessionStorage-backed `data-signals:tab-id`. In a plain controller, open the
stream with a `key:` and let `Dstar.Stream.run/2` own the loop:

```elixir
case Dstar.Stream.open(conn, key: user_id) do
  {:ok, conn} ->
    Dstar.Stream.run(conn,
      connect: fn conn ->
        Phoenix.PubSub.subscribe(MyApp.PubSub, "feed:#{user_id}")
        conn
      end,
      info: fn {:new_message, message}, conn ->
        Dstar.patch_signals(conn, %{latest_message: message.text})
      end
    )

  {:error, conn} ->
    conn # 400/413, or keyed claim failed closed with a non-SSE 503
end
```

A missing/invalid `tabId` is the intentional unkeyed fallback. A valid keyed
request starts SSE only after its linearizable claim succeeds. `run/2` releases
the exact generation before `:disconnect`, also when a callback raises (the
error is re-raised after `:disconnect`), and ignores stale
takeover signals. A write that fails because the client has gone ends the
stream at that write, runs `:disconnect` once and raises nothing. Page modules need only define `stream_key/1`; Page runs on
`Dstar.Stream`, skipping `handle_connect/2` on claim failure.

A loop that must own its `receive` can use the lower-level
`Dstar.start_stream/2`, return early when `conn.halted`, and call
`Dstar.Utility.StreamRegistry.release(conn)` in an `after` block; takeover and
adapter messages are then its own responsibility.

## Dispatch Handler Module

**Router:**
```elixir
post "/ds/:module/:event", Dstar.Plugs.Dispatch,
  modules: [MyApp.Handlers.SearchHandler]
```

**Handler:**
```elixir
defmodule MyApp.Handlers.SearchHandler do
  @moduledoc """
  Handles search events via Dstar.Plugs.Dispatch
  """
  
  def handle_event(conn, "search", signals) do
    query = signals["query"] || ""
    
    results = if String.length(query) >= 2 do
      MyApp.Search.search(query, limit: 10)
    else
      []
    end
    
    conn
    |> Dstar.start()
    |> Dstar.patch_signals(%{loading: false})
    |> Dstar.upsert_elements(MyAppWeb.SearchComponents.results(%{results: results}))
  end
  
  def handle_event(conn, "clear", _signals) do
    conn
    |> Dstar.start()
    |> Dstar.patch_signals(%{query: "", loading: false})
    |> Dstar.upsert_elements(MyAppWeb.SearchComponents.results(%{results: []}))
  end
end
```

**Component** (the list is rendered on the server; `datastar.js` has no loop
attribute):
```elixir
defmodule MyAppWeb.SearchComponents do
  use Phoenix.Component

  def results(assigns) do
    ~H"""
    <ul id="search-results">
      <li :for={result <- @results}>{result.title}</li>
    </ul>
    """
  end
end
```

**Template:**
```heex
<div data-signals:query="''"
     data-signals:loading="false">
  
  <input type="search"
         data-bind:query
         data-on:input={Dstar.post(SearchHandler, "search")}
         placeholder="Search...">
  
  <button data-on:click={Dstar.post(SearchHandler, "clear")}>
    Clear
  </button>
  
  <div data-show="$loading">Searching...</div>
  
  <ul id="search-results"></ul>
</div>
```

Use the action helpers whenever an event or module value contains data. Core,
Page, and Component actions percent-encode each value as one route segment;
the handler receives the decoded original. Empty, `.` and `..` values are
rejected because browser URL parsing normalizes them. `prefix:` and
`data-ds-base` are trusted local absolute app paths beginning with one `/`, not
external URLs or paths containing dot segments; percent escapes must be valid UTF-8. A dynamic helper encodes `$_dstar_module` at runtime, while
`module:` is a literal override.

Raw `event(..., opts: "...")` and `connect(opts: "...")` values are executable
JavaScript for trusted developer configuration only. Never interpolate request,
stored, or user data into `:opts`.

An option a helper does not list raises `ArgumentError`. The module form
accepts only `prefix:`, the dynamic form only `module:`, `event/2` only `opts:`
(and `verb: :post`), and `connect/1` only `opts:` and `include_search:`.

Page and component events are POST-only. `event/2` always emits `@post` and
raises `ArgumentError` for any other `:verb`, because `dstar/2` and
`dstar_components/2` register only POST routes. For GET, PUT, PATCH or DELETE,
define the route yourself and use `Dstar.get/2`, `Dstar.put/2`,
`Dstar.patch/2` or `Dstar.delete/2`.

An event that no `handle_event/3` clause matches does not raise, on a page, a
component or a `Dstar.Plugs.Dispatch` handler: one warning is logged. A page
has already answered 200, so its response ends empty. A component or Dispatch
handler has sent nothing, so it answers a plain-text 404. Add a catch-all
clause to answer unknown events. A module without `handle_event/3` answers
its event route with a plain-text 404 before SSE, as a page without
`handle_connect/2` answers its stream route.

## Page authorization

Session-wide authentication belongs on the router pipeline so it covers
GET, event POST, stream POST, and component dispatch. `mount/2` authorizes
only the GET. Use `authorize/2` for page/resource checks before SSE starts.

**Router:**
```elixir
scope "/", MyAppWeb do
  pipe_through [:browser, :require_authenticated_user]

  dstar "/items", ItemPage
  dstar_components "/ds", [DetailDrawer]
end
```

**Page:**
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

**Component handler** (authorize before the first patch starts SSE):
```elixir
def handle_event(conn, "change_title:" <> id, signals) do
  case Items.fetch_for_user(conn.assigns.current_user, id) do
    {:ok, item} ->
      {:ok, _} = Items.update_title(item, signals["title"])
      Dstar.patch_signals(conn, %{saved: true})

    :error ->
      conn
      |> Plug.Conn.send_resp(403, "Forbidden")
      |> Plug.Conn.halt()
  end
end
```

The route and the component-module list select code. They do not prove
the current user may touch the record id in the event name.

## CSRF Setup

Phoenix expects the CSRF token in the `_csrf_token` body param — and Datastar can't deliver that: its `_`-prefixed signal keys are front-end-only and never sent to the backend. So the token travels as a non-prefixed signal, and one plug copies it into place.

**Router (plug goes before `:protect_from_forgery`):**
```elixir
pipeline :browser do
  plug :accepts, ["html"]
  plug :fetch_session
  plug :fetch_flash
  plug Dstar.Plugs.RenameCsrfParam  # safely no-ops when param isn't present
  plug :protect_from_forgery
  plug :put_secure_browser_headers
end
```

**Root Layout (root.html.heex):**
```heex
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <script src="/assets/datastar.js"></script>
</head>
<body data-signals:csrf={Dstar.js_value(get_csrf_token())}>
  <%= @inner_content %>
</body>
</html>
```

Because `csrf` is not `_`-prefixed, Datastar includes it in every request — as a body param for POST/PUT/PATCH, and in the `datastar` query parameter for GET/DELETE (those methods carry no body). `Dstar.Plugs.RenameCsrfParam` copies that value into `_csrf_token` for `Plug.CSRFProtection` from either channel. This one setup covers page events, stream connects, component events, and state-changing verb helpers (`post`, `put`, `patch`, `delete`). `Plug.CSRFProtection` skips `GET`, `HEAD`, and `OPTIONS`, so keep `GET` handlers safe and idempotent. Ensure your app resolves `plug_crypto >= 2.2.1` (CVE-2026-105963).

The plug writes `body_params["_csrf_token"]` only when that key is missing, in this order: existing body `_csrf_token`, body `csrf`, `csrf` inside `datastar`, then a last-resort top-level `csrf` param. A query `_csrf_token` is not a source and does not hide a valid body or `datastar` token. `Plug.CSRFProtection` then checks the body token first, then `x-csrf-token`. The plug skips GET/HEAD/OPTIONS (never CSRF-checked) and decodes `datastar` only when the body has no token, up to `:max_bytes`. Only binary values are treated as tokens; anything else (nil, list, number) is ignored so wrong-typed request data never reaches the crypto paths (see CVE-2026-105963).

Cookie-authenticated state-changing routes need a real CSRF defense — normally this plug plus `:protect_from_forgery`, or an `x-csrf-token` header (strongest hygiene: the token never lands in a URL), or a deliberately implemented Origin / Fetch-Metadata policy. Session/auth checks and SameSite cookies identify the victim; they do not prove who initiated the request.

On GET/DELETE the token rides in the URL, so it lands in access logs and same-origin `Referer` headers. Validation is unaffected, but redact the entire `datastar` query value from logs/APM and set `Referrer-Policy` to `no-referrer` or `origin` (`same-origin` still sends path/query on same-origin requests).

## Multiple Patches in One Response

```elixir
def complex_update(conn, _params) do
  signals = Dstar.read_signals(conn)
  
  # Process data
  result = process_data(signals["input"])
  
  # Render HTML fragment
  html = Phoenix.Template.render_to_string(
    MyAppWeb.ResultView,
    "result.html",
    result: result
  )
  
  # Chain multiple updates
  conn
  |> Dstar.start()
  |> Dstar.patch_signals(%{
    processing: false,
    last_update: DateTime.utc_now() |> to_string(),
    result_count: length(result.items)
  })
  |> Dstar.patch_elements(html, selector: "#results", mode: :inner)
  |> Dstar.console_log("Update complete", level: :info)
end
```

## Form with Validation

**Controller:**
```elixir
# List every field the form can show an error for. Datastar merges a signal
# patch into what the browser has, so `errors: %{}` would clear nothing.
@no_errors %{name: "", email: ""}

def submit_form(conn, _params) do
  signals = Dstar.read_signals(conn)
  
  changeset = User.changeset(%User{}, %{
    name: signals["name"],
    email: signals["email"]
  })
  
  case Repo.insert(changeset) do
    {:ok, user} ->
      conn
      |> Dstar.start()
      |> Dstar.patch_signals(%{
        success: "User created!",
        errors: @no_errors,
        name: "",
        email: ""
      })
    
    {:error, %Ecto.Changeset{} = changeset} ->
      errors = changeset
      |> Ecto.Changeset.traverse_errors(fn {msg, _opts} -> msg end)
      
      conn
      |> Dstar.start()
      |> Dstar.patch_signals(%{
        errors: Map.merge(@no_errors, errors),
        success: ""
      })
  end
end
```

**Template:**
```heex
<div data-signals:name="''"
     data-signals:email="''"
     data-signals:errors="{}"
     data-signals:success="''">
  
  <div data-show="$success" data-text="$success" class="success"></div>
  
  <input type="text" data-bind:name placeholder="Name">
  <div data-show="$errors.name" data-text="$errors.name" class="error"></div>
  
  <input type="email" data-bind:email placeholder="Email">
  <div data-show="$errors.email" data-text="$errors.email" class="error"></div>
  
  <button data-on:click="@post('/users/create')">
    Submit
  </button>
</div>
```

## Streaming with Disconnect Detection

**Controller:**
```elixir
defmodule MyAppWeb.MetricsController do
  use MyAppWeb, :controller
  
  def live_metrics(conn, _params) do
    Phoenix.PubSub.subscribe(MyApp.PubSub, "metrics:live")
    
    conn = Dstar.start(conn)
    stream_loop(conn)
  end
  
  defp stream_loop(conn) do
    receive do
      {:metric_update, metrics} ->
        # Check connection before sending
        case Dstar.check_connection(conn) do
          {:ok, conn} ->
            conn = Dstar.patch_signals(conn, %{
              cpu: metrics.cpu,
              memory: metrics.memory,
              requests: metrics.requests
            })
            stream_loop(conn)
          
          {:error, _conn} ->
            # Client disconnected, clean up and exit
            Phoenix.PubSub.unsubscribe(MyApp.PubSub, "metrics:live")
            :ok
        end
    after
      30_000 ->
        # Not optional: with no metrics to send, this write is the only
        # way the loop learns that the client left.
        case Dstar.check_connection(conn) do
          {:ok, conn} ->
            stream_loop(conn)
          
          {:error, _conn} ->
            Phoenix.PubSub.unsubscribe(MyApp.PubSub, "metrics:live")
            :ok
        end
    end
  end
end
```

**Template:**
```heex
<div data-init="@post('/metrics/live', {retryMaxCount: Infinity})"
     data-on:online__window="@post('/metrics/live', {retryMaxCount: Infinity})"
     data-signals:cpu="0"
     data-signals:memory="0"
     data-signals:requests="0">
  
  <div class="metric">
    CPU: <span data-text="`${$cpu}%`"></span>
  </div>
  <div class="metric">
    Memory: <span data-text="`${$memory}MB`"></span>
  </div>
  <div class="metric">
    Requests/sec: <span data-text="$requests"></span>
  </div>
</div>
```

## Signal Removal

Patching a signal to `nil` with `Dstar.patch_signals/3` takes it out of the
browser's store, so it is no longer sent with requests. There is no separate
function for it. It does not change the page: an element bound to a removed
signal (`data-show`, `data-text`, `data-class`, `data-attr`, `data-bind`)
keeps what it showed and stops updating, even when the signal is patched
again later. Remove a signal only when no element has to react, as in
`logout` below, where a redirect replaces the page. To hide or clear
something on screen, patch an empty value, as `delete_profile_section` does.

Removing a signal removes everything nested under it: `%{user: nil}` removes
`user.id`, `user.profile.theme` and the rest.

**Controller:**
```elixir
defmodule MyAppWeb.AuthController do
  use MyAppWeb, :controller
  
  def logout(conn, _params) do
    # Clear session server-side
    conn = clear_session(conn)
    
    # The elements that show the user's signals do not change, which is
    # fine: the redirect replaces the page.
    conn
    |> Dstar.start()
    # Removes the signals from the browser's store.
    |> Dstar.patch_signals(%{
      user: %{
        id: nil,
        email: nil,
        name: nil,
        profile: %{avatar: nil, theme: nil},
        preferences: nil
      }
    })
    # same-origin path-absolute; off-origin http(s) needs external: true or allow:
    |> Dstar.redirect("/login")
  end
  
  @allowed_profile_sections ~w(avatar theme)

  def delete_profile_section(conn, _params) do
    signals = Dstar.read_signals(conn)
    section = signals["deleting_section"]
    
    if section in @allowed_profile_sections do
      {:ok, _} = Users.delete_profile_section(conn.assigns.current_user, section)
      
      # Patch "" so the elements bound to the signal update. Removing it
      # would leave the avatar on screen. Only allowlisted segments.
      conn
      |> Dstar.start()
      |> Dstar.patch_signals(%{user: %{profile: %{section => ""}}})
      |> Dstar.console_log("Profile section '#{section}' deleted")
    else
      conn
      |> Plug.Conn.send_resp(400, "Invalid section")
      |> Plug.Conn.halt()
    end
  end
end
```

**Template:**
```heex
<div data-signals:user="{id: 123, email: 'user@example.com', profile: {avatar: '/img/avatar.jpg', theme: 'dark'}}">
  <div class="user-info">
    <img data-show="$user.profile.avatar" data-attr:src="$user.profile.avatar">
    <span data-text="$user.email"></span>
  </div>
  
  <button data-on:click="@post('/auth/logout')">
    Logout
  </button>
  
  <button data-signals:deleting_section="'avatar'"
          data-on:click={Dstar.post(AuthController, "delete_profile_section")}>
    Remove Avatar
  </button>
</div>
```

## SVG / MathML Patching

**Controller:**
```elixir
defmodule MyAppWeb.ChartController do
  use MyAppWeb, :controller
  
  def update_chart(conn, _params) do
    signals = Dstar.read_signals(conn)
    dataset = signals["selected_dataset"] || "sales"
    
    # Fetch data
    data = Analytics.get_chart_data(dataset)
    
    # Render SVG chart
    svg = render_svg_chart(data)
    
    conn
    |> Dstar.start()
    |> Dstar.patch_elements(
      svg,
      selector: "#chart-container",
      mode: :inner,
      namespace: :svg
    )
    |> Dstar.patch_signals(%{last_updated: DateTime.utc_now()})
  end
  
  def update_formula(conn, _params) do
    signals = Dstar.read_signals(conn)

    # Validate the id before interpolating it into a CSS selector.
    formula_id =
      case signals["formula_id"] do
        id when is_integer(id) and id > 0 ->
          {:ok, id}

        id when is_binary(id) ->
          case Integer.parse(id) do
            {parsed, ""} when parsed > 0 -> {:ok, parsed}
            _ -> :error
          end

        _ ->
          :error
      end

    case formula_id do
      {:ok, formula_id} ->
        mathml = """
        <math xmlns="http://www.w3.org/1998/Math/MathML">
          <mrow>
            <msup>
              <mi>x</mi>
              <mn>2</mn>
            </msup>
            <mo>+</mo>
            <msup>
              <mi>y</mi>
              <mn>2</mn>
            </msup>
            <mo>=</mo>
            <msup>
              <mi>z</mi>
              <mn>2</mn>
            </msup>
          </mrow>
        </math>
        """

        conn
        |> Dstar.start()
        |> Dstar.patch_elements(
          mathml,
          selector: "#formula-#{formula_id}",
          namespace: :mathml
        )

      _ ->
        conn
        |> Plug.Conn.send_resp(400, "Invalid formula id")
        |> Plug.Conn.halt()
    end
  end
  
  defp render_svg_chart(data) do
    # Escape dynamic text (or render with ~H) — binary strings passed to
    # patch_elements/3 are sent as raw HTML/SVG.
    label = data.label |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

    """
    <svg viewBox="0 0 400 300" xmlns="http://www.w3.org/2000/svg">
      <rect x="50" y="#{250 - data.value * 2}" width="40" height="#{data.value * 2}" fill="#4CAF50"/>
      <text x="70" y="280" text-anchor="middle">#{label}</text>
    </svg>
    """
  end
end
```

**Template:**
```heex
<div data-signals:selected_dataset="'sales'"
     data-signals:last_updated="null">
  
  <select data-bind:selected_dataset
          data-on:change={Dstar.post(ChartController, "update_chart")}>
    <option value="sales">Sales</option>
    <option value="revenue">Revenue</option>
    <option value="users">Users</option>
  </select>
  
  <div id="chart-container">
    <!-- SVG chart injected here -->
  </div>
  
  <div id="formula-1">
    <!-- MathML formula injected here -->
  </div>
  
  <button data-signals:formula_id="'1'"
          data-on:click={Dstar.post(ChartController, "update_formula")}>
    Show Formula
  </button>
</div>
```
