# Datastar Attributes Cheat Sheet

> **Version:** Datastar 1.x, checked against the client source at v1.0.0 and v1.0.5  
> **Audience:** Intermediate Elixir Phoenix developers using Dstar library  
> **Purpose:** Quick reference for client-side Datastar attributes with practical HEEx/Dstar examples

Sections 1 to 16 use only what the free `datastar.js` bundle provides. Section
17 lists Datastar Pro attributes, which that bundle ignores.
[Forms Datastar 1.x ignores](#forms-datastar-1x-ignores) lists syntax that
does not work, with what to write instead.

An attribute is `data-<name>`, then an optional `:key`, then optional
`__modifier` parts, each with optional `.tag` arguments:
`data-on:input__debounce.300ms`. Datastar ignores an attribute whose name it
does not know and logs nothing, so check spelling here or in the
[attribute reference](https://data-star.dev/reference/attributes).

---

## 1. Signals

Declare reactive state that syncs between client and server.

### Basic Signals
```heex
<!-- Server-synced signal -->
<div data-signals:count="0">
  <!-- Value is a JS expression -->
</div>

<!-- Client-only signal (underscore prefix, not sent to server) -->
<div data-signals:_loading="false">
  <!-- Common for UI state: loading flags, open/closed toggles -->
</div>
```

### Multi-Word Signal Names: Always Kebab-Case

HTML lowercases attribute names, and Datastar camelizes the result on
hyphens. So a camelCase attribute silently produces an all-lowercase
signal, and the server never sees the name it expects:

```heex
<!-- WRONG: parsed as data-signals:tabid → signal is `tabid` -->
<body data-signals:tabId="crypto.randomUUID()">

<!-- RIGHT: `tab-id` camelizes to `tabId` -->
<body data-signals:tab-id="crypto.randomUUID()">
```

Nothing errors — you get a signal under a name nobody reads. The same
rule applies to `data-bind:*` and every other keyed attribute.

### Value Quoting Rules
```heex
<!-- Numbers: unquoted -->
<div data-signals:count="42">

<!-- Strings: need JS quotes -->
<div data-signals:name="'John Doe'">

<!-- Booleans: unquoted -->
<div data-signals:active="true">

<!-- Arrays: JS array literal -->
<div data-signals:items="[1, 2, 3]">

<!-- Objects: JS object literal -->
<div data-signals:user="{id: 1, name: 'Alice'}">
```

### Dynamic Values with HEEx
```heex
<!-- Inject Elixir values into JS expressions with Dstar.js_value/1 -->
<div data-signals:user_id={Dstar.js_value(@user.id)}>
<div data-signals:count={Dstar.js_value(@initial_count)}>
<div data-signals:config={Dstar.js_value(@config)}>
```

Never wrap interpolated data in hand-written JS quotes
(`{"'#{@id}'"}`): a `'` in the value ends the string and the rest runs as
code. HEEx escaping protects the HTML attribute, not the JavaScript
expression Datastar evaluates.

### Nested Signals
```heex
<div data-signals:user="{name: 'John', age: 30, settings: {theme: 'dark'}}">
  <!-- Access with: $user.name, $user.settings.theme -->
</div>
```

---

## 2. Text & Content

Bind text content to signals reactively.

```heex
<!-- Simple binding -->
<span data-text="$count"></span>

<!-- Template literals -->
<span data-text="`Count: ${$count}`"></span>
<span data-text="`Hello, ${$user.name}!`"></span>

<!-- Ternary expressions -->
<span data-text="$active ? 'Active' : 'Inactive'"></span>
<span data-text="$count > 0 ? `${$count} items` : 'No items'"></span>
```

---

## 3. Visibility

Toggle element visibility based on conditions.

```heex
<!-- Show/hide with display: none -->
<div data-show="$isVisible">
  Content shown when $isVisible is truthy
</div>

<div data-show="$count > 0">
  Only visible when count is positive
</div>

<div data-show="!$loading">
  Hidden during loading
</div>
```

---

## 4. CSS Classes

Toggle CSS classes based on conditions.

```heex
<!-- Single class toggle -->
<button data-class:active="$isActive">
  Click me
</button>

<!-- Multiple classes (use multiple attributes) -->
<div 
  data-class:bg-blue-500="$type === 'primary'"
  data-class:bg-gray-500="$type === 'secondary'"
  data-class:opacity-50="$loading">
  Button with dynamic classes
</div>

<!-- Common pattern: loading states -->
<button data-class:cursor-not-allowed="$_loading">
  Submit
</button>
```

---

## 5. Attributes

Bind any HTML attribute dynamically.

```heex
<!-- Dynamic href -->
<a data-attr:href="$profileUrl">Profile</a>

<!-- Disable button while loading -->
<button data-attr:disabled="$_loading">
  Submit
</button>

<!-- Dynamic image source -->
<img data-attr:src="$imageUrl" alt="Dynamic image">

<!-- Dynamic class string (different from data-class:) -->
<div data-attr:class="$loading ? 'opacity-50 cursor-wait' : ''">
  Content
</div>

<!-- Dynamic inline style -->
<div data-attr:style="`width: ${$percentage}%`">
  Progress bar
</div>

<!-- Dynamic aria attributes -->
<button data-attr:aria-expanded="$isOpen">
  Toggle
</button>
```

---

## 6. Two-Way Binding

Automatic synchronization between form inputs and signals. `data-bind`
creates the signal if it does not exist yet.

```heex
<!-- The key names the signal: $name -->
<input type="text" data-bind:name placeholder="Enter name">

<!-- Number input -->
<input type="number" data-bind:quantity>

<!-- Email input -->
<input type="email" data-bind:email>

<!-- Textarea -->
<textarea data-bind:message></textarea>

<!-- Checkbox -->
<input type="checkbox" data-bind:agree>

<!-- Radio buttons (same signal name) -->
<input type="radio" name="color" value="red" data-bind:color>
<input type="radio" name="color" value="blue" data-bind:color>

<!-- Select dropdown: declare the signal first, so its value stays a string -->
<select data-signals:country="'us'" data-bind:country>
  <option value="us">United States</option>
  <option value="ca">Canada</option>
</select>

<!-- The signal name can be the value instead; it is used as written -->
<input type="text" data-bind="user.firstName">

<!-- A key is camelized on hyphens: this binds $firstName -->
<input type="text" data-bind:first-name>
```

A bound value is converted to the type of the signal it is bound to, so
declare the signal with `data-signals` when the type matters. Datastar
v1.0.0 reads a `<select>` bound to an undeclared signal as a number, which
gives `NaN` for a text option; v1.0.1 fixed that.

---

## 7. Event Handling

Respond to DOM events. Prefer Dstar's action helpers when route event/module
values contain data: they serialize JavaScript literals and percent-encode each
value as one URL segment. Empty, `.` and `..` segments are rejected because
browsers normalize them.

```heex
<!-- Click handler -->
<button data-on:click="$count++">
  Increment
</button>

<!-- Submit handler with Dstar helper -->
<form data-on:submit={Dstar.post(MyApp.SearchHandler, "search")}>
  <input type="text" data-bind:query>
  <button type="submit">Search</button>
</form>

<!-- Input event: `el` is the element, `evt` the event -->
<input data-on:input="$query = el.value">

<!-- Keydown event -->
<input data-on:keydown="console.log('Key pressed')">

<!-- Change event -->
<select data-on:change={Dstar.post(MyApp.FilterHandler, "update")}>
  <option>Option 1</option>
</select>

<!-- Window events -->
<div data-on:resize__window="$width = window.innerWidth">

<!-- Network events -->
<div data-on:online__window="console.log('Back online!')">
```

To run an expression when the element loads, use `data-init` (section 9),
not a `load` event. `data-on:submit` on a form already prevents the browser's
own submission.

---

## 8. Event Modifiers

**CRITICAL:** Modifiers append with double underscore `__`. A modifier's
arguments (tags) follow it with a dot, never an underscore:
`__debounce.500ms`.

### Debounce
```heex
<!-- Debounce: wait 500ms after last event -->
<input 
  data-bind:search
  data-on:input__debounce.500ms={Dstar.post(MyApp.SearchHandler, "search")}>
```

### Throttle
```heex
<!-- Throttle: max once per second (`.1s` or `.1000ms`) -->
<input 
  data-on:input__throttle.1s="console.log('Throttled:', el.value)">
```

### Common Modifiers
```heex
<!-- Fire once only -->
<button data-on:click__once="alert('First click only')">

<!-- Prevent default (e.g., form submission) -->
<form data-on:submit__prevent={Dstar.post(MyApp.FormHandler, "submit")}>

<!-- Stop propagation -->
<div data-on:click__stop="console.log('Stopped')">

<!-- Capture phase -->
<div data-on:click__capture="console.log('Captured')">

<!-- Passive listener (better scroll performance) -->
<div data-on:scroll__passive="console.log('Scrolling')">

<!-- Outside click (dropdowns, modals) -->
<div data-on:click__outside="$dropdownOpen = false">
  Dropdown content
</div>

<!-- Listen on window -->
<div data-on:keydown__window="console.log('Global keypress')">

<!-- Listen on document -->
<div data-on:click__document="console.log('Document clicked')">
```

### Chaining Modifiers
```heex
<!-- Multiple modifiers -->
<form data-on:submit__prevent__debounce.300ms={Dstar.post(MyApp.FormHandler, "submit")}>
  <input data-bind:email>
  <button type="submit">Submit</button>
</form>
```

### Practical Example: Search-as-you-type
```heex
<!-- HEEx template -->
<div data-signals:search="''">
  <input 
    type="search" 
    data-bind:search
    data-on:input__debounce.300ms={Dstar.post(MyApp.SearchHandler, "search")}
    placeholder="Search...">
  
  <div id="results">
    <!-- Results rendered here -->
  </div>
</div>
```

```elixir
# Elixir handler (plain module — registered with Dstar.Plugs.Dispatch)
defmodule MyApp.SearchHandler do
  def handle_event(conn, "search", %{"search" => query}) do
    results = MyApp.Search.query(query)
    html = Phoenix.Template.render_to_string(MyAppWeb.SearchHTML, "results", results: results)

    conn
    |> Dstar.start()
    |> Dstar.patch_elements(html, selector: "#results")
  end
end
```

---

## 9. Initialization

Run code when element mounts.

```heex
<!-- Establish persistent SSE stream -->
<!-- CSRF travels as a non-prefixed `csrf` signal (see CSRF setup in usage-rules.md) -->
<div 
  data-signals:csrf={Dstar.js_value(Plug.CSRFProtection.get_csrf_token())}
  data-init={~s|@post('#{~p"/stream"}', {retryMaxCount: Infinity})|}>
  App content
</div>

<!-- Initialize client-side library -->
<div data-init="initChart($chartData)">
  <canvas id="chart"></canvas>
</div>

<!-- Focus input on mount -->
<input data-init="el.focus()" type="text">

<!-- Run later: remove a notice after five seconds -->
<p data-init__delay.5s="el.remove()">Saved.</p>
```

---

## 10. Lists

`datastar.js` has no loop attribute. Render the list on the server and patch
it as elements. Give every row an `id` so a patch can target one row.

```heex
<ul id="todos">
  <li :for={todo <- @todos} id={"todo-#{todo.id}"}>
    <input
      type="checkbox"
      checked={todo.done}
      data-on:change={Dstar.post(MyApp.TodoHandler, "toggle:#{todo.id}")}>
    <span>{todo.title}</span>
  </li>
</ul>
```

```elixir
# Morph one row by its id, append a new row, remove a row
conn
|> Dstar.upsert_elements(todo_row(%{todo: todo}))
|> Dstar.append_elements(todo_row(%{todo: new_todo}), "#todos")
|> Dstar.remove_elements("#todo-#{old_id}")
```

For a list that every open tab must keep current, see
`usage-rules/live-collections.md`.

An array signal is still fine for a value an expression reads:

```heex
<div data-signals:items="['Apple', 'Banana', 'Cherry']">
  <span data-text="`${$items.length} items`"></span>
  <span data-text="$items.join(', ')"></span>
</div>
```

---

## 11. Refs

`data-ref` creates a signal that holds the element.

```heex
<!-- Creates the signal $emailInput -->
<input data-ref:email-input type="email">

<button data-on:click="$emailInput.focus()">
  Focus Email Input
</button>
```

---

## 12. Intersection Observer

Trigger actions when element enters viewport.

```heex
<!-- Basic intersection -->
<div data-on-intersect={Dstar.get(MyApp.ContentHandler, "load_more")}>
  Load more when visible
</div>

<!-- Fire once (lazy loading) -->
<img 
  data-on-intersect__once="$imageSrc = 'https://example.com/image.jpg'"
  data-attr:src="$imageSrc">

<!-- Modifiers -->
<div data-on-intersect__half="console.log('50% visible')">
<div data-on-intersect__full="console.log('100% visible')">
<div data-on-intersect__once="console.log('First time only')">
```

### Practical Example: Infinite Scroll
```heex
<!-- HEEx template -->
<div data-signals:page="1">
  <div id="items">
    <!-- Items rendered here -->
  </div>
  
  <!-- Sentinel element -->
  <div 
    data-on-intersect={Dstar.post(MyApp.ItemsHandler, "load_more")}
    class="h-1">
  </div>
</div>
```

```elixir
# Elixir handler
def handle_event(conn, "load_more", signals) do
  page = (signals["page"] || 0) + 1
  items = MyApp.Items.get_page(page)
  html = Phoenix.Template.render_to_string(MyAppWeb.ItemHTML, "items", items: items)

  conn
  |> Dstar.start()
  |> Dstar.patch_signals(%{page: page})
  |> Dstar.patch_elements(html, selector: "#items", mode: :append)
end
```

---

## 13. View Transitions

Ask for a view transition on a patch, and name the elements that should
morph into each other with the CSS `view-transition-name` property.

```heex
<div id="hero" style="view-transition-name: hero-image">
  <img src="hero.jpg">
</div>
```

```elixir
# Elixir: enable view transitions on patch
conn
|> Dstar.patch_elements(
  """
  <div id="hero" style="view-transition-name: hero-image">
    <img src="new-hero.jpg">
  </div>
  """,
  selector: "#hero",
  use_view_transitions: true
)
```

That transitions the whole document. To scope the transition to one element,
add `view_transition_selector:`. It is sent only with
`use_view_transitions: true`, and needs Datastar v1.0.2 or later: an older
client ignores it and transitions the whole document.

```elixir
conn
|> Dstar.patch_elements(html,
  selector: "#results",
  use_view_transitions: true,
  view_transition_selector: "#main"
)
```

The `__viewtransition` modifier does the same for an expression:
`data-on:click__viewtransition="$tab = 'settings'"`.

**Use case:** Smooth morphing between states (image galleries, page transitions).

---

## 14. Computed Signals

Derive signals from other signals.

```heex
<!-- Calculate derived values -->
<div 
  data-signals:price="10"
  data-signals:quantity="2"
  data-computed:total="$price * $quantity">
  
  <span data-text="`Total: $${$total}`"></span>
</div>

<!-- Complex computations -->
<div 
  data-signals:items="[{price: 10}, {price: 20}]"
  data-computed:sum="$items.reduce((acc, item) => acc + item.price, 0)">
  
  <span data-text="`Sum: $${$sum}`"></span>
</div>
```

**Updates reactively** when any dependency ($price, $quantity, $items) changes.

---

## 15. Indicator

Track request in-flight status.

```heex
<!-- Datastar sets the indicator signal to true while a request from this element is in flight -->
<div data-signals:_loading="false">
  <form 
    data-on:submit={Dstar.post(MyApp.FormHandler, "submit")}
    data-indicator="_loading">
    
    <input type="email" data-bind:email>
    
    <!-- Disable button during request -->
    <button 
      type="submit"
      data-attr:disabled="$_loading">
      <span data-show="!$_loading">Submit</span>
      <span data-show="$_loading">Submitting...</span>
    </button>
  </form>
</div>
```

**Best practice:** Use underscore prefix (`_loading`) for client-only indicator signals.

The attribute alone names the signal: the action takes no `indicator`
option. An element that starts its request from `data-init` needs
`data-indicator` written before `data-init`.

### Practical Pattern: Button Loading State
```heex
<div data-signals:_submitting="false">
  <button 
    data-on:click={Dstar.post(MyApp.Handler, "save")}
    data-indicator="_submitting"
    data-attr:disabled="$_submitting"
    data-class:opacity-50="$_submitting">
    
    <span data-show="!$_submitting">Save</span>
    <span data-show="$_submitting">
      <svg class="animate-spin"><!-- spinner --></svg>
      Saving...
    </span>
  </button>
</div>
```

---

## 16. Custom Headers & Options

Configure SSE requests in `@post`/`@get`/`@put`/`@delete`.

Raw option objects—including Page/Component `event(..., opts: "...")` and
`connect(opts: "...")`—are executable JavaScript. They are a trusted-code
escape hatch for developer-authored configuration, not a place for request,
stored, slug, or user data. Keep data in signals or encoded action values.

### Persistent SSE Stream
```heex
<!-- Retry forever for server-sent events stream -->
<div data-init={~s|@post('#{~p"/stream"}', {retryMaxCount: Infinity})|}>
</div>
```

### Custom Headers
```heex
<button 
  data-on:click={~s|@post('/api/action', {
    headers: {
      'X-Custom-Header': 'value',
      'X-API-Key': $apiKey
    }
  })|}>
  Send with custom headers
</button>
```

**Note:** Datastar never sets an `x-csrf-token` header. For routes behind `Plug.CSRFProtection`, expose the token as a non-prefixed `csrf` signal and add `Dstar.Plugs.RenameCsrfParam` to your pipeline (see CSRF setup in usage-rules.md).

### Common Options
- `retryMaxCount: Infinity` — For persistent streams
- `headers: {...}` — Custom request headers
- `openWhenHidden: true` — Keep a `@get` stream open while the tab is hidden

**`retryMaxCount` counts consecutive *connection failures*, not reconnect
cycles.** The client resets it — and the backoff interval — on every 200,
so it cannot cap a loop that reconnects successfully each pass; only
`retryMaxCount: 0` stops one. This applies to streams ending as a
transport error, or with `retry: "always"`. A cleanly ended stream does
not reconnect at all under the default `retry: "auto"`.

---

## 17. Datastar Pro Attributes

These need a [Datastar Pro](https://data-star.dev/pro) bundle. The free
`datastar.js` ignores them. The forms below are from the
[attribute reference](https://data-star.dev/reference/attributes#pro-attributes);
check it before you use one.

```heex
<!-- Scroll the element into view when it is patched in -->
<div data-scroll-into-view__smooth__vstart></div>

<!-- Persist signals in localStorage; the value filters which ones -->
<div data-persist="{include: /^(theme|sidebarOpen)$/}"></div>

<!-- Replace the URL without a page load; the value is an expression -->
<div data-replace-url="`?filter=${$filter}`"></div>

<!-- Set view-transition-name from an expression -->
<div data-view-transition="$transitionName"></div>
```

The others are `data-animate`, `data-custom-validity`, `data-match-media`,
`data-on-raf`, `data-on-resize` and `data-query-string`.

Without Pro, an expression does the first and third:

```heex
<div data-init="el.scrollIntoView({behavior: 'smooth'})"></div>
<div data-effect="history.replaceState(null, '', `?filter=${$filter}`)"></div>
```

---

## Quick Reference: Common Patterns

### Form with Loading State
```heex
<form 
  data-signals:_loading="false"
  data-on:submit={Dstar.post(MyApp.FormHandler, "submit")}
  data-indicator="_loading">
  
  <input type="text" data-bind:name data-attr:disabled="$_loading">
  <button type="submit" data-attr:disabled="$_loading">
    <span data-show="!$_loading">Submit</span>
    <span data-show="$_loading">Submitting...</span>
  </button>
</form>
```

### Search with Debounce
```heex
<div data-signals:query="''">
  <input 
    type="search" 
    data-bind:query
    data-on:input__debounce.300ms={Dstar.post(MyApp.SearchHandler, "search")}>
</div>
```

### Modal with Outside Click
```heex
<div data-signals:modal-open="false">
  <!-- __stop: without it, this click also counts as a click outside the modal -->
  <button data-on:click__stop="$modalOpen = true">Open Modal</button>
  
  <div data-show="$modalOpen" class="modal-backdrop">
    <div 
      data-on:click__outside="$modalOpen = false"
      class="modal-content">
      Modal body
      <button data-on:click="$modalOpen = false">Close</button>
    </div>
  </div>
</div>
```

### Persistent SSE Connection
```heex
<%!-- CSRF travels as a non-prefixed `csrf` signal (see CSRF setup in usage-rules.md) --%>
<div 
  data-signals:csrf={Dstar.js_value(Plug.CSRFProtection.get_csrf_token())}
  data-init={~s|@post('#{~p"/stream"}', {retryMaxCount: Infinity})|}>
  
  <div id="live-updates">
    <!-- Server pushes updates here -->
  </div>
</div>
```

---

## Tips for Elixir/Phoenix Developers

1. **Signal Naming:** Use underscore prefix (`_loading`, `_open`) for client-only signals
2. **CSRF:** Datastar has no built-in CSRF handling — expose the token as a **non-prefixed** `csrf` signal and add `Dstar.Plugs.RenameCsrfParam` before `:protect_from_forgery`
3. **Dynamic values:** Use `data-signals:id={Dstar.js_value(@id)}`. Never wrap data in hand-written JS quotes (`{"'#{@id}'"}`) — HEEx escaping does not stop a `'` from ending the string
4. **Indicators:** Always use client-only signals for loading states
5. **Debounce:** Default to 300ms for search, 500ms for expensive operations
6. **SSE Streams:** Use `retryMaxCount: Infinity` for persistent connections
7. **View Transitions:** Enable with `use_view_transitions: true` in `patch_elements`; add `view_transition_selector:` to scope the transition to one element

---

## Forms Datastar 1.x ignores

Datastar 1.x does not understand these, and most fail silently: the
attribute is skipped, or the handler runs without its modifier.

| Not Datastar 1.x | Write instead |
|------------------|---------------|
| `data-model="name"` | `data-bind:name` or `data-bind="name"` |
| `data-on-click`, `data-on-submit` | `data-on:click`, `data-on:submit`: the event is a key, after a colon |
| `data-on-load` | `data-init` |
| `data-bind-disabled`, `data-bind-class-error` | `data-attr:disabled`, `data-class:error` |
| `data-intersect` | `data-on-intersect` |
| `__debounce_300ms`, `__throttle_1s` | `__debounce.300ms`, `__throttle.1s`. With an underscore the handler runs on every event |
| `$el`, `$refs.name` | `el` for the element; `data-ref:name` creates `$name`. `$el` reads a signal named `el` |
| `@action@save` | `Dstar.post(Handler, "save")` or a page's `event("save")`, which build `@post(...)`. `@action@save` is a syntax error, logged when the event fires |
| `<template data-for="...">` | Render the list on the server (section 10). `data-for` and `data-if` exist only in the template of a [Rocket](https://data-star.dev/reference/rocket) component, which needs the `datastar-rocket.js` bundle |
| `data-teleport` | No equivalent. Render the element where it belongs, or patch it there with `selector:` |
| `window.dsDatastar` | No global. Patch signals from the server, or set them in an expression |
| `data-signals:tabId` | `data-signals:tab-id`: HTML lowercases attribute names (section 1) |

---

## Resources

- **Datastar Docs:** https://data-star.dev
- **Attribute reference:** https://data-star.dev/reference/attributes
- **Dstar Library:** https://github.com/ricotrevisan/dstar
- **Version:** Datastar 1.x, checked against the client source at v1.0.0 and v1.0.5
