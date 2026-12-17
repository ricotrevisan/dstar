# Upgrading to 1.0

This guide takes an app from Dstar 0.4.x to 1.0. If you are on 0.3 or
older, read the "Upgrading from 0.2" notes under 0.3.0 in the
[changelog](changelog.html) first, then come back.

Most apps need a version bump and nothing else. 1.0 removes two deprecated
functions and the `remove_signals` helpers, and turns several mistakes that
used to pass silently into errors.
[Stability and versioning](stability.html) says what is promised from here on.

> #### 1.0 is a release candidate {: .info}
>
> `1.0.0-rc.2` has every change planned for 1.0.0, and this guide covers all
> of them. To try it, set `{:dstar, "~> 1.0.0-rc.2"}` in `mix.exs`. Mix does
> not pick a release candidate unless you ask for one. Only bug fixes land
> between now and 1.0.0; please
> [report anything this guide missed](https://github.com/ricotrevisan/dstar/issues).

## Check your app first

Run these from your project root. A search that prints nothing means its
section does not apply to you.

```bash
# The old event action builders are gone
grep -rnE 'Dstar\.event\(|Actions\.event\(' lib test
grep -rlE 'import Dstar(\.Actions)?( *,|\s*$)' lib test

# The remove_signals helpers are gone
grep -rnE 'remove_signals|Signals\.format_remove' lib test

# Page and component events are POST-only
grep -rnE 'event\(.*verb:' lib test

# Action helpers reject unknown options
grep -rnoE '((Dstar|Actions)\.(post|get|put|patch|delete)|(^|[^_a-z])event|(^|[^_a-z.])connect|Helpers\.connect)\([^)]*[a-z_]+: [^)]*\)' lib test |
  grep -vE '(post|get|put|patch|delete)\(([A-Za-z_.@]+, [^,]+, prefix|"[^"]*", module): [^,(]*\)$|event\([^,]+, (opts: "[^"]*"|verb: :[a-z]+)\)$|connect\((opts: "[^"]*"|include_search: [a-z]+)\)$'

# Element helpers reject :selector and :mode
grep -rnE '(remove|append|upsert)(_elements)?\(.*(selector|mode):' lib test

# Events a handler does not handle
grep -rnE 'Dstar\.Plugs\.Dispatch|dstar_components|use Dstar\.Page' lib

# debug_errors relays only in development
grep -rn -A3 'config :dstar' config | grep debug_errors

# Cleanup runs after a callback raises
grep -rnE 'handle_disconnect|disconnect:' lib
```

Each comment is the heading of the section to read. The searches work line by
line, so a call split over several lines can slip past them; each section
says what the mistake looks like at run time. They can also print lines that
are not Dstar calls, such as your own `event` or `connect` function or
`:gen_tcp.connect`; skip those.

No search finds a misspelt option outside the action helpers: it would have
to list every call that passes options.
[Every function rejects options it does not know](#every-function-rejects-options-it-does-not-know)
says where that mistake shows up instead.

## Elixir 1.16 or later

Dstar declared `~> 1.14` but was only ever tested on 1.16 and newer. It now
declares `~> 1.16`.

On Elixir 1.14 or 1.15, Mix prints a warning on every compile that `:dstar`
requires `~> 1.16`. The app still compiles, but nothing checks that Dstar
works there. Upgrade Elixir before you upgrade Dstar, or stay on 0.4.x.

## The old `event` action builders are gone

`Dstar.event/2,3` and `Dstar.Actions.event/1,2,3` were deprecated in 0.0.4.
They only ever called `post`. The deprecation never produced a compiler
warning, so you may still be calling them.

Before:

```elixir
Dstar.event(MyApp.Handler, "save")
Dstar.event("save", module: "my_app-handler")
Dstar.Actions.event(MyApp.Handler, "save", prefix: "/admin")
```

After:

```elixir
Dstar.post(MyApp.Handler, "save")
Dstar.post("save", module: "my_app-handler")
Dstar.Actions.post(MyApp.Handler, "save", prefix: "/admin")
```

The arguments are the same. Use `get`, `put`, `patch` or `delete` for another
HTTP method.

A call left behind compiles with an "undefined or private" warning and raises
`UndefinedFunctionError` when it runs.

A module that imports `Dstar.Actions` or `Dstar` may call the removed function
as a bare `event(...)`, which the first search cannot tell apart from other
`event` functions. The second search lists those modules. In them, a bare
`event(...)` that is not a page's or component's own `event/2` no longer
compiles, so `mix compile` lists every one: replace each with `post(...)`.

`event/2` inside a `Dstar.Page` or a `Dstar.Component` is a different function
and stays.

## The `remove_signals` helpers are gone

`Dstar.remove_signals/2,3`, `Dstar.Signals.remove_signals/2,3` and
`Dstar.Signals.format_remove/1,2` are removed. Dstar follows the Datastar SDK
specification and the Go and Clojure SDKs here, which have no such function:
a signal is removed by patching it to `nil`. That is what the helpers sent,
so the browser receives the same event as before.

Write the path as a nested map with `nil` where the path ends. A dot becomes
a level of nesting, and a list of paths becomes one map.

Before:

```elixir
Dstar.remove_signals(conn, "count")
Dstar.remove_signals(conn, "user.profile.theme")
Dstar.remove_signals(conn, ["user.name", "user.email"])
Dstar.remove_signals(conn, "draft", event_id: "e1")
Dstar.Signals.remove_signals(conn, "count")
Dstar.Signals.format_remove(["user.name", "user.email"])

# in a Dstar.Page or a Dstar.Component
remove_signals(conn, "draft")
```

After:

```elixir
Dstar.patch_signals(conn, %{count: nil})
Dstar.patch_signals(conn, %{user: %{profile: %{theme: nil}}})
Dstar.patch_signals(conn, %{user: %{name: nil, email: nil}})
Dstar.patch_signals(conn, %{draft: nil}, event_id: "e1")
Dstar.Signals.patch(conn, %{count: nil})
Dstar.Signals.format_patch(%{user: %{name: nil, email: nil}})

# in a Dstar.Page or a Dstar.Component
patch_signals(conn, %{draft: nil})
```

The options are the same: `:only_if_missing`, `:event_id` and `:retry`.

A `nil` removes the signal and everything nested under it, so
`%{user: nil}` removes all of `user`. In 0.4 a list that named a signal and
then one of its descendants, `["user", "user.name"]`, removed only
`user.name`: write `%{user: %{name: nil}}` if that is what you want.

What the user sees does not change with this rewrite, and it may not be what
the name `remove_signals` suggested:

- The signal leaves the browser's signal store and is no longer sent with
  requests.
- The page does not change. An element bound to the signal with `data-show`,
  `data-text`, `data-class`, `data-attr` or `data-bind` keeps what it showed
  and stops updating, even when the signal is patched again later. An alert
  stays visible and an input keeps its content.

If a call was there to hide or clear something on screen, it never did.
Patch an empty value instead, such as `Dstar.patch_signals(conn, %{error: ""})`:
`""` for text, `false` for a flag, `0` for a count.
`Dstar.Signals.patch/3` has the details under "Removing a signal".

A call left behind as `Dstar.remove_signals(...)` compiles with an "undefined
or private" warning and raises `UndefinedFunctionError` when it runs. A bare
`remove_signals(...)` in a page or component does not compile. The search
does not find a bare `format_remove(...)` after `import Dstar.Signals`; that
call does not compile either. `Dstar.Elements.format_remove/2` is a different
function and stays.

## Page and component events are POST-only

`event/2` in a page or component accepted `verb:`, but `Dstar.Router` has only
ever registered POST routes for events. `event("remove", verb: :delete)` built
a request those routes answered with a 404.

Any verb other than `:post` now raises `ArgumentError` when the page renders.

Before:

```elixir
event("remove", verb: :delete)
```

After:

```elixir
event("remove")
```

If you route another method to a handler yourself, build the expression with
`Dstar.get/2`, `Dstar.put/2`, `Dstar.patch/2` or `Dstar.delete/2`. Those are
unchanged.

## Every function rejects options it does not know

Dstar used to ignore an option it did not know. A misspelt key did nothing,
and nothing said so:

- `Dstar.patch_elements(conn, html, selectr: "#feed")` sent no selector, so
  the patch went to the element whose `id` matched, or nowhere.
- `Dstar.fetch_signals(conn, max_byte: 64_000)` and
  `plug Dstar.Plugs.Dispatch, modules: [...], max_signal_byte: 64_000` kept
  the default limit of 1,000,000 bytes.
- `Dstar.console_log(conn, message, levl: :warn)` logged at `:log`.

Every public function, macro and plug now raises `ArgumentError` on an option
its docs do not list. The message names the function, the keys it rejected
and the keys it accepts:

```text
Dstar.Signals.fetch/2 does not accept :max_byte. Accepted options: :max_bytes.
```

The functions of `Dstar` pass their options to the module that does the work,
so the message names that module's function: a call to `Dstar.fetch_signals/2`
reports as `Dstar.Signals.fetch/2`.

| Call | Accepts |
|------|---------|
| `patch_elements`, `Dstar.Elements.patch` and `format_patch`, and `patch/4` in a page or component | `:selector`, `:mode`, `:namespace`, `:use_view_transitions`, `:view_transition_selector`, `:event_id`, `:retry` |
| `append_elements`, `upsert_elements`, `Dstar.Elements.append` and `upsert` | `:namespace`, `:use_view_transitions`, `:view_transition_selector`, `:event_id`, `:retry` |
| `remove_elements`, `Dstar.Elements.remove` and `format_remove` | `:namespace`, `:use_view_transitions`, `:view_transition_selector`, `:event_id`, `:retry` |
| `patch_signals`, `nudge`, and `Dstar.Signals.patch`, `patch_raw`, `format_patch` and `nudge` | `:only_if_missing`, `:event_id`, `:retry` |
| `fetch_signals`, `Dstar.Signals.fetch` | `:max_bytes` |
| `execute_script`, `Dstar.Scripts.execute` | `:auto_remove`, `:attributes`, `:event_id`, `:retry` |
| `redirect`, `Dstar.Scripts.redirect` | `:external`, `:allow`, and the options of `execute_script` |
| `console_log`, `Dstar.Scripts.console_log` | `:level`, and the options of `execute_script` |
| `Dstar.SSE.send_event`, `send_event!` and `format_event` | `:event_id`, `:retry` |
| `Dstar.Stream.open` | `:key`, `:max_bytes`, `:claim_timeout` |
| `Dstar.Stream.run` | `:connect`, `:info`, `:replaced`, `:disconnect`, `:idle_check` |
| `start_stream`, `Dstar.Utility.StreamRegistry.start_stream` | `:max_bytes`, `:claim_timeout` |
| `use Dstar.Page` | `:idle_check`, `:max_signal_bytes` |
| `use Dstar.Component` | No options |
| `Dstar.Plugs.Dispatch` | `:modules` (required), `:max_signal_bytes` |
| `Dstar.Plugs.RenameCsrfParam` | `:from`, `:datastar_param`, `:max_bytes` |
| `Dstar.Utility.StreamRegistry` as a supervised child | `:grace_ms` |

Before:

```elixir
Dstar.patch_elements(conn, html, selectr: "#feed")
Dstar.fetch_signals(conn, max_byte: 64_000)
```

After:

```elixir
Dstar.patch_elements(conn, html, selector: "#feed")
Dstar.fetch_signals(conn, max_bytes: 64_000)
```

Two calls that are not misspellings raise as well:

- `Dstar.Plugs.Dispatch` without `:modules`. It raised `KeyError` and now
  raises `ArgumentError` naming the option.
- Options that are not a keyword list. A map raised `FunctionClauseError`
  from inside Dstar, and a list such as `[:retry]` was ignored. Both now
  raise `ArgumentError`.

Where the mistake shows up depends on where the options are written:

- `use Dstar.Page` and `use Dstar.Component` fail when the module compiles.
- The plugs fail in `init/1`: when the router or pipeline compiles, or on the
  first request where plugs are initialised at run time, as Phoenix does in
  development.
- `Dstar.Utility.StreamRegistry` fails when its supervisor starts it, so the
  app does not boot.
- Every other call fails when it runs. The handler raises, so the request
  ends with an error instead of a patch. Run your test suite after upgrading,
  and exercise the handlers it does not cover.

Dialyzer can report such a call without running it, see
[If you run Dialyzer](#if-you-run-dialyzer).

## Action helpers reject unknown options

The action helpers follow the same rule, and a search can find their calls.
`Dstar.post`, `get`, `put`, `patch` and `delete`, and `event/2` and
`connect/1` in a page or component, used to ignore an option they did not
know. A misspelt key built a different expression and nothing said so:
`Dstar.post(MyApp.Handler, "save", prefx: "/admin")` returned
`@post("/ds/my_app-handler/save")`, without the prefix.

An option a helper does not accept now raises `ArgumentError` when the
template that calls it renders:

```text
Dstar.Actions.post/3 does not accept :prefx. Accepted options: :prefix.
```

| Call | Accepts |
|------|---------|
| `Dstar.post(module, event, opts)` and the other verbs | `:prefix` |
| `Dstar.post(event, opts)` and the other verbs | `:module` |
| `event(name, opts)` in a page or component | `:opts`, and `verb: :post` |
| `connect(opts)` in a page | `:opts`, `:include_search` |

Before:

```elixir
Dstar.post(MyApp.Handler, "save", prefx: "/admin")
Dstar.post("save", prefix: "/admin")
Dstar.post(MyApp.Handler, "save", indicator: "saving")
```

After:

```elixir
Dstar.post(MyApp.Handler, "save", prefix: "/admin")
Dstar.post(MyApp.Handler, "save", prefix: "/admin")
Dstar.post(MyApp.Handler, "save")
```

`prefix:` has only ever worked when the first argument is a module. The form
without a module ignored it, so the request went to `/ds/...` with no prefix.
Datastar's actions have no `indicator` option; the `data-indicator` attribute
on the element names the loading signal.

Options that are not a keyword list, such as `Dstar.post("save", [:module])`,
raise too.

The search above prints every call whose options it cannot confirm, so it can
list one that is fine, such as a call that passes both `connect/1` options or
a variable.

## Element helpers reject `:selector` and `:mode`

`remove`, `format_remove`, `append` and `upsert` in `Dstar.Elements` each do
the one operation in their name. They used to let your options override it, so
`remove(conn, "#old", selector: "body")` removed the body.

Passing `:selector` or `:mode` to any of them now raises `ArgumentError`. So
do `Dstar.remove_elements`, `Dstar.append_elements` and
`Dstar.upsert_elements`. Passing the value the helper would have used anyway,
such as `append(conn, html, "#feed", mode: :append)`, raises too.

Before:

```elixir
Dstar.append_elements(conn, html, "#feed", mode: :prepend)
```

After:

```elixir
Dstar.patch_elements(conn, html, selector: "#feed", mode: :prepend)
```

`:event_id`, `:retry` and `:use_view_transitions` still pass through, as does
`:namespace` on `append` and `upsert`.

## Events a handler does not handle

A request for an event the handler has no code for used to crash. It now gets
a controlled answer, whether the handler is a page, a component or a module
behind `Dstar.Plugs.Dispatch`.

| Request | 0.4 | 1.0 |
|---------|-----|-----|
| Page with no `handle_event/3` | 200, then `UndefinedFunctionError` | Plain-text 404, before SSE |
| Page event that no `handle_event/3` clause matches | 200, then `FunctionClauseError` logged and re-raised | Empty 200 and one warning in the log |
| Component or Dispatch module with no `handle_event/3` | `UndefinedFunctionError` logged and re-raised | Plain-text 404 |
| Component or Dispatch event that no `handle_event/3` clause matches | `FunctionClauseError` logged and re-raised | Plain-text 404 and one warning in the log |

The two answers to an unmatched event differ only because of what has been
sent. A page starts SSE before it calls `handle_event/3`, so the 200 is
already out and the response ends empty. A component or Dispatch handler
starts SSE itself, so nothing is out and the status can still be 404.

A `FunctionClauseError` raised inside a clause that did match is still logged
and re-raised.

A clause that pattern-matches the signals in its head misses the same way
when they do not match. With the handler under "Before" below, a `save`
request without a `title` signal used to raise. It now answers 404, and the
log has a warning instead of an error:

```text
[warning] Dstar.Plugs.Dispatch: no MyApp.TodoHandler.handle_event/3 clause matched event "save"
```

If an error tracker told you about requests for unknown events, it no longer
will. Watch for the warning, or add a last clause that raises.

Before:

```elixir
def handle_event(conn, "save", %{"title" => title}) do
  # ...
end
```

After:

```elixir
def handle_event(conn, "save", %{"title" => title}) do
  # ...
end

def handle_event(_conn, event, _signals) do
  raise ArgumentError, "unknown event: " <> inspect(event)
end
```

A test that expected the raise from a call to `Dstar.Plugs.Dispatch` now gets
a conn back. Assert on `conn.status == 404` instead.

## Cleanup runs after a callback raises

`handle_disconnect/1` used to be skipped when `handle_connect/2` or
`handle_info/2` raised. It now runs once, after the stream's claim is released
and before the error is re-raised. `Dstar.Stream.run/2` does the same with
`:disconnect` when `:connect`, `:info` or `:replaced` fails.

After a failure it receives the conn the failing callback was given. If
`handle_connect/2` raised, the assigns it would have set are missing.

Before:

```elixir
def handle_disconnect(conn) do
  MyApp.Rooms.leave(conn.assigns.room_id)
end
```

After:

```elixir
def handle_disconnect(conn) do
  if room_id = conn.assigns[:room_id], do: MyApp.Rooms.leave(room_id)
end
```

A raise inside the cleanup on this path is logged and does not replace the
original error.

## `debug_errors` relays only in development

`config :dstar, debug_errors: true` used to send the exception and stack
trace of a crashing page callback to the browser console wherever it was set.

`true` now relays only while the app runs under Mix with `Mix.env()` equal to
`:dev`. In a release, or in any other Mix environment including `:test`,
nothing is sent and each crash logs a warning saying so.

This is Dstar's setting, not the `debug_errors: true` that Phoenix's generator
puts on your endpoint in `config/dev.exs`; that one is unaffected.

If you set it in `config/dev.exs`, change nothing. If you relied on the relay
somewhere else, such as a remote development machine that runs a release:

```elixir
config :dstar, debug_errors: :force
```

`:force` relays everywhere. Never set it where real users connect.

## `console_log` messages

`Dstar.console_log/3` now encodes every message with `Dstar.js_value/1`.

- A binary that is not valid UTF-8 used to be sent as is and now raises
  `Jason.EncodeError`. Pass `inspect(value)` for bytes you do not control.
- Strings are emitted double-quoted, `console.log("hi")` instead of
  `console.log('hi')`. Only a test that compares the emitted text needs
  updating. Use `Dstar.Test` helpers instead of matching `conn.resp_body`.

## If you run Dialyzer

Every public function now has a `@spec`, and specs that said `keyword()` name
the options the docs list. Dialyzer on your app can now report a call that
passes an option or a value the docs do not mention. An option the docs do not
list also raises at run time, as
[Every function rejects options it does not know](#every-function-rejects-options-it-does-not-know)
describes. A value they do not mention behaves as it did. If the call is one
Dstar should accept, please open an issue.
