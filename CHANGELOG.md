# Changelog

## Unreleased

## 1.0.0-rc.3 — 2027-01-02

The third release candidate for 1.0: fixes Bandit HTTP/1.1 stream shutdown
and Thousand Island `:read_timeout` handling found during the soak, improves
the upgrade guide's search for imported `event` calls, and updates demo
source links and repository docs (`SECURITY.md`, `CONTRIBUTING.md`). None of
these changes the API, so the soak continues and 1.0.0 still will not come
before 14 January 2027.

Apps on `~> 1.0.0-rc.1` or `~> 1.0.0-rc.2` already accept this version:
update the lock with `mix deps.unlock dstar && mix deps.get`. To try 1.0
from 0.4, set `{:dstar, "~> 1.0.0-rc.3"}` and follow
[Upgrading to 1.0](https://hexdocs.pm/dstar/1.0.0-rc.3/upgrading-to-1-0.html).

### Fixed

- **A stream ends cleanly when the server shuts down under Bandit over
  HTTP/1.1.** The connection process traps exits, so the shutdown signal
  arrived as `{:EXIT, pid, :shutdown}`, and `Dstar.Stream.run/2` passed it to
  `:info` and `handle_info/2`, which logged `received unhandled message`.
  The stream kept running until it was killed, by default 15 seconds per
  connection, so `:disconnect` and `handle_disconnect/1` never ran and a
  deploy waited for every open stream. Now the stream ends at once, the claim
  is released, `:disconnect` runs once and nothing is logged. An exit from a
  process the application linked to still reaches `:info`. Thousand Island's
  `:read_timeout` is now left for the server like `{:bandit, _}`: it was
  logged as unhandled on a stream open longer than the read timeout, and
  taking it stopped the keep-alive connection from ever timing out after the
  stream ended. Under Bandit over HTTP/2 and Cowboy the stream's process
  does not trap exits, so shutdown still stops it outright, as before.

### Documentation

- **The upgrade guide finds calls to the removed `event` action builder made
  through an import.** A module that imports `Dstar.Actions` could call it as
  a bare `event(...)`, which the guide's search missed: in one app, most of
  the calls were of that kind. The guide now lists the modules
  that import it, and says that `mix compile` reports every call left.
- **Added `SECURITY.md` and `CONTRIBUTING.md`, and updated the demo source
  links** in the README to point to the public Pushin repositories for
  `dstar-demo` and `one-billion-beats` (the GitHub copies are archived).

## 1.0.0-rc.2 — 2026-12-17

The second release candidate for 1.0: two bug fixes, found by apps that
moved to `1.0.0-rc.1`, and corrections to the upgrade guide. Neither fix
changes the API, so the soak continues and 1.0.0 still will not come before
14 January 2027.

An app on `~> 1.0.0-rc.1` already accepts this version: update the lock with
`mix deps.unlock dstar && mix deps.get`. To try 1.0 from 0.4, set
`{:dstar, "~> 1.0.0-rc.2"}` and follow
[Upgrading to 1.0](https://hexdocs.pm/dstar/1.0.0-rc.2/upgrading-to-1-0.html).

### Fixed

- **A page's `render/1` can call `assign/3`, `assign_new/3` and `update/3`
  on its assigns on the first page load.** On the GET the page answered 500
  with `ArgumentError: assign/3 expects a socket ... or an assigns map from
  Phoenix.Component`, while the same `render/1` worked when `patch/4`
  rendered it. Both now give `render/1` the same assigns. Pages that do not
  call these functions render as before.
- **A request the browser cancelled is no longer logged as a crash.**
  Datastar cancels a request when a newer one from the same element replaces
  it, as in a debounced search field. The handler's next write then failed
  with `:closed`, and Dstar logged `Failed to send SSE event: :closed` at
  error level with a stack trace and re-raised it, so the adapter logged it
  again. Now that write ends the request quietly in a `Dstar.Page`, a
  `Dstar.Component`, a `Dstar.Plugs.Dispatch` handler and
  `Dstar.Stream.run/2`: the code after it does not run, as before, nothing
  is logged above debug level, and a stream runs `handle_disconnect/1` or
  `:disconnect` once. Every other failure to send still raises
  `RuntimeError`. Code that rescued `RuntimeError` around a write no longer
  catches the client-gone case. Elsewhere, such as a plain controller, the
  exception still ends the request, but adapters no longer log it as an
  error.

### Documentation

- **The upgrade guide's search for unknown action options no longer lists
  other libraries' `connect` calls**, such as `Mint.HTTP.connect(...)`. It
  matched any `connect(` that followed a dot.
- **The upgrade guide's `debug_errors` search no longer lists Phoenix's
  endpoint setting.** It matched the `debug_errors: true` that the Phoenix
  generator writes into every app's `config/dev.exs`, so it printed a line in
  nearly every Phoenix app. It now looks only under `config :dstar`.
- **The upgrade guide says which matches a search may print that are not
  Dstar calls**, such as an app's own `event` function.

## 1.0.0-rc.1 — 2026-12-17

The first release candidate for 1.0. It has every change planned for 1.0.0,
and from here only bug fixes land until the final release, which will not
come before 14 January 2027. An API change in that time means a new release
candidate.

To try it, set `{:dstar, "~> 1.0.0-rc.1"}` in `mix.exs`. Mix does not pick a
release candidate unless you ask for one, so apps on `~> 0.4.0` are not
affected.

- [Upgrading to 1.0](https://hexdocs.pm/dstar/1.0.0-rc.1/upgrading-to-1-0.html) lists every breaking change
  since 0.4.1 with a before and after, and a search for each that tells you
  whether your app is affected.
- [Stability and versioning](https://hexdocs.pm/dstar/1.0.0-rc.1/stability.html) says what 1.0 promises.
- Found a problem? [Open an issue](https://github.com/ricotrevisan/dstar/issues).

### Added

- **`:view_transition_selector` on element patches.** The Datastar SDK
  specification has a `viewTransitionSelector` option, and Dstar had no way
  to send it. `Dstar.patch_elements/3`, `remove_elements/3`,
  `append_elements/4` and `upsert_elements/3`, the same functions in
  `Dstar.Elements` with `format_patch/2` and `format_remove/2`, and `patch/4`
  in a page or component now accept `view_transition_selector: "#main"`: a
  CSS selector for the one element the view transition is scoped to, in place
  of the whole document.
  - As the specification says and the Go and Clojure SDKs do, the selector is
    sent only with `use_view_transitions: true`, as
    `data: viewTransitionSelector #main` after `data: useViewTransition true`.
    Without that option, or as an empty string, it is not sent.
  - A value that is not a string raises `ArgumentError`. Line breaks are
    stripped, as they are from `:selector`.
  - It needs Datastar v1.0.2 or later in the browser. Datastar v1.0.0 and
    v1.0.1 ignore the selector and transition the whole document.

### Changed

- **Breaking:** **an event that a component or a `Dstar.Plugs.Dispatch`
  handler does not handle no longer raises.** Dispatch now follows the rule
  this release gives `Dstar.Page`, so an unknown event means the same thing
  on every kind of handler.
  - An event that no clause of the handler's own `handle_event/3` matches
    answers a plain-text 404 and logs one warning with the module and the
    truncated event name. It used to log an error and re-raise
    `FunctionClauseError`. A clause that pattern-matches the signals in its
    head misses the same way when they do not match. A `FunctionClauseError`
    raised inside a clause that matched is still logged and re-raised.
  - A module in `:modules`, or given to `Dstar.Router.dstar_components/2`,
    that does not define `handle_event/3` answers a plain-text 404 before
    signals are read. It used to raise `UndefinedFunctionError`.
  - Only the response to an unmatched event differs from a page. A page has
    started SSE by then, so its response ends as an empty 200. Dispatch has
    sent nothing, so it answers 404 and does not start SSE.

  **To upgrade:** if an error tracker told you about requests for events a
  handler does not handle, watch for the warning instead, or add a last
  `handle_event/3` clause that raises:

  ```elixir
  def handle_event(_conn, event, _signals) do
    raise ArgumentError, "unknown event: " <> inspect(event)
  end
  ```

  A test that expected `FunctionClauseError` or `UndefinedFunctionError` from
  a call to `Dstar.Plugs.Dispatch` must expect a 404 response.

- **Breaking:** **the action helpers raise on an option they do not accept.**
  `Dstar.post`, `get`, `put`, `patch` and `delete` (and the same functions in
  `Dstar.Actions`), `Dstar.Page.Helpers.event/2` and `connect/1`, and
  `Dstar.Component` `event/2` used to ignore a key they did not know, so
  `Dstar.post(MyApp.Handler, "save", prefx: "/admin")` built
  `@post("/ds/my_app-handler/save")` with no prefix and no error. They now
  raise `ArgumentError` naming the function, the keys it rejected and the
  keys it accepts. Each accepts what its docs and spec list:
  `post(module, event_name, opts)` takes `:prefix`, `post(event_name, opts)`
  takes `:module`, `event/2` takes `:opts` (and `verb: :post`), and
  `connect/1` takes `:opts` and `:include_search`. `prefix:` on the form
  without a module and `module:` on the form with one were ignored as well
  and now raise, and so do options that are not a keyword list.
  **To upgrade:** fix the spelling or remove the option. If you passed
  `prefix:` to `Dstar.post("save", ...)`, it never reached the URL: pass the
  handler module, as in `Dstar.post(MyApp.Handler, "save", prefix: "/admin")`.
- **Breaking:** **every public function, macro and plug raises on an option
  it does not document.** Outside the action helpers, Dstar ignored a key it
  did not know, so a misspelt option did nothing and nothing said so:
  `patch_elements(conn, html, selectr: "#feed")` sent no selector,
  `fetch_signals(conn, max_byte: 64_000)` and
  `plug Dstar.Plugs.Dispatch, modules: [...], max_signal_byte: 64_000` kept
  the default 1,000,000-byte limit, and `console_log(conn, msg, levl: :warn)`
  logged at `:log`. These now raise `ArgumentError` naming the function, the
  keys it rejected and the keys it accepts, as the action helpers do.
  - It covers `Dstar`, `Dstar.Elements`, `Dstar.Signals`, `Dstar.Scripts`,
    `Dstar.SSE`, `Dstar.Stream`, `Dstar.Utility.StreamRegistry`, `patch/4` in
    a page or component, `use Dstar.Page`, `use Dstar.Component` (which takes
    no options) and both plugs. Each accepts the options its docs and `@spec`
    list. The upgrade guide (`docs/upgrading-to-1.0.md`) has the table.
  - `use Dstar.Page` and `use Dstar.Component` check when the module
    compiles, and the plugs check in `init/1`, so a misspelt
    `max_signal_bytes` stops the router from compiling instead of leaving
    the default limit in place on every request.
  - `Dstar.Plugs.Dispatch` without `:modules` raises `ArgumentError` naming
    the option. It used to raise `KeyError`.
  - `remove_elements/3`, `Dstar.Elements.remove/3` and `format_remove/2`
    accept `:namespace`, as the Go and Clojure SDKs do, so a removal takes
    the options of a patch. It is sent and changes nothing.
  - Options that are not a keyword list raise `ArgumentError`. A map used to
    raise `FunctionClauseError`, and a list such as `[:retry]` was ignored.
  - `Dstar.Utility.StreamRegistry` documents the `:grace_ms` option it
    already took as a supervised child, and rejects any other.

  **To upgrade:** fix the spelling or remove the option. A mistake in
  `use Dstar.Page` or a plug shows up when the app compiles or boots; one in
  a call shows up when the call runs, so run your tests.
- **Breaking:** **`remove`, `format_remove`, `append` and `upsert` in
  `Dstar.Elements` reject `:selector` and `:mode`.** These helpers used to let
  the caller's options override their fixed selector and mode, so
  `remove(conn, "#old", selector: "body")` removed the body and
  `append(conn, html, "#feed", mode: :remove)` did not append. `upsert/3`
  accepted any selector or mode although it is documented as "target by id,
  outer morph". They now raise `ArgumentError` naming the function, and so do
  `Dstar.remove_elements`, `Dstar.append_elements` and
  `Dstar.upsert_elements`. `:use_view_transitions`, `:event_id` and `:retry`
  still pass through, as does `:namespace` on `append` and `upsert`; the specs
  and option docs now list them. `patch/3` and `format_patch/2` are unchanged.
  **To upgrade:** if you passed `selector:` or `mode:` to one of these
  helpers, call `Dstar.patch_elements/3` (`Dstar.Elements.patch/3`) with the
  selector and mode you want.
- **Breaking:** page and component events are POST-only.
  `Dstar.Page.Helpers.event/2` and `Dstar.Component` `event/2` no longer
  accept `:verb`, and any verb other than `:post` raises `ArgumentError` when
  the expression is built. `Dstar.Router.dstar/2` and `dstar_components/2`
  have only ever registered POST routes for events, so
  `event("remove", verb: :delete)` built a request those routes answer with
  a 404. Remove `:verb` from `event/2` calls. If you route another method to
  a handler yourself, build the expression with `Dstar.get/2`, `Dstar.put/2`,
  `Dstar.patch/2` or `Dstar.delete/2`, which are unchanged.
- **Breaking: Dstar now needs Elixir 1.16 or later.** `mix.exs` declared
  `~> 1.14`, but Dstar was only ever tested on 1.16 and newer. On Elixir
  1.14 or 1.15, Mix now warns on every compile that `:dstar` requires
  `~> 1.16`, and nothing checks that Dstar works there. Upgrade Elixir
  before you upgrade Dstar, or stay on 0.4.x. CI now also runs the tests on
  Elixir 1.16 with the oldest Plug, Jason, Phoenix and LiveView that
  `mix.exs` allows, runs the functional core in a project with only Plug and
  Jason installed, and builds the docs and the Hex package.
- **Breaking:** **a `Dstar.Page` event the page does not handle no longer
  crashes the request, and a stream whose callback raises is cleaned up
  before the error is re-raised.**
  - A page without `handle_event/3` answers its event route with a plain-text
    404 before SSE starts, as a page without `handle_connect/2` already
    answered its stream route. It used to start SSE and then raise
    `UndefinedFunctionError`.
  - An event that no `handle_event/3` clause matches ends as an empty 200 SSE
    response and logs one warning with the page and the truncated event
    name. It used to log an error and re-raise `FunctionClauseError`, which
    cut off a response that had already started as a 200. Nothing is relayed
    under `debug_errors`. A `FunctionClauseError` raised inside a clause that
    matched is still logged and re-raised.
  - `handle_disconnect/1` now also runs once after `handle_connect/2` or
    `handle_info/2` raises, after the `stream_key/1` claim is released (which
    already happened) and before the exception is re-raised.
    `Dstar.Stream.run/2` does the same with `:disconnect` when `:connect`,
    `:info` or `:replaced` raises, throws or exits; it used to skip
    `:disconnect` on those paths. It gets the conn the failing callback was
    given. A raise inside it there is logged, so the first error is the one
    re-raised. A process that is killed outright still runs nothing.

  **To upgrade:** if an error tracker told you about requests for events a
  page does not handle, watch for the warning instead, or add a last
  `handle_event/3` clause that raises:

  ```elixir
  def handle_event(_conn, event, _signals) do
    raise ArgumentError, "unknown event: " <> inspect(event)
  end
  ```

  Make `handle_disconnect/1` and `:disconnect` safe to run after a connect
  that failed halfway: read assigns with `conn.assigns[:key]` and release
  only what was acquired.
- **Every public function has a typespec, and CI runs Dialyzer on them.**
  The `Dstar` facade, the page and assign helpers, `Dstar.Page.Plug`, both
  plugs, `Dstar.Test` and the `event/2` that `use Dstar.Component` defines
  had no `@spec`. They have one now, so your editor and Dialyzer see their
  types. Specs that said `keyword()` now name the options the docs list, as
  `Dstar.Elements.remove/3` already did. No function behaves differently.
  - If you run Dialyzer on your app, it can now report a call that passes an
    option or a value the docs do not list.
  - The HTML argument of `patch/3`, `append/4`, `upsert/3` and
    `format_patch/2` in `Dstar.Elements` is now typed as anything
    `Phoenix.HTML.Safe` renders. The old spec left out what a function
    component returns, so Dialyzer rejected the documented
    `Dstar.Elements.append(conn, post_row(%{post: post}), "#posts")`.
  - Dialyzer's first run found one bug: `mix dstar.https` crashed with a
    `FunctionClauseError` when its confirmation prompt reached the end of
    standard input, for example under `< /dev/null`. It now skips the setup,
    as answering `n` does.
- **`Dstar.patch_elements/2` is new, and three calls that already worked
  are now documented and typed.** Dialyzer accepts all four, and from 1.0
  they are part of the public API:
  - `Dstar.patch_elements(conn, html)` targets each top-level element by its
    id. It used to need an empty list as a third argument, which still works.
  - `Dstar.Stream.open/2` takes `:claim_timeout`, as `Dstar.start_stream/3`
    does: how long a keyed stream waits for the registry to answer its claim,
    in ms (default 5000).
  - The `:replaced` callback of `Dstar.Stream.run/2` may return
    `{:halt, conn}` as well as the conn. The stream is ending either way, so
    both mean the same.
  - `patched_signals/1`, `assert_patched_signals/2` and
    `assert_patched_element/2` in `Dstar.Test` take a raw SSE body string in
    place of the conn, as `sse_events/1` does. The two assertions return what
    they were given.

### Security

- **Breaking:** **`Dstar.console_log/3` (`Dstar.Scripts.console_log/3`)
  encodes every message with `Dstar.js_value/1`.** A string message went
  through a hand-written escaper that left U+2028 and U+2029 raw, and maps
  and lists went through plain `Jason.encode!/1`, which leaves them raw too.
  JavaScript treats both characters as line terminators, and engines older
  than ES2019 reject them inside a string literal, so a logged
  user-controlled value could carry them into the generated script. Every
  message now takes the one encoder that escapes `<`, `/`, U+2028 and
  U+2029, so it cannot end the `console.*(...)` call or the script element.
  - What to change: a binary that is not valid UTF-8 used to be sent as is
    and now raises `Jason.EncodeError`, like any other value `Jason` cannot
    encode. Pass `inspect(value)` for bytes you do not control.
  - Not breaking: strings are now emitted double-quoted
    (`console.log("hi")`, not `console.log('hi')`). The literal JavaScript
    is not part of the stability promise; only a test that compares the
    emitted text needs updating.
- **Breaking:** **`debug_errors: true` no longer relays crashes to the
  browser outside development.** It used to send the exception and stack
  trace of a crashing `Dstar.Page` callback to the browser console wherever
  the flag was set, so a flag left on in production leaked file paths, module
  names and whatever the exception message interpolated. `true` now relays
  only while the app runs under Mix with `Mix.env()` equal to `:dev`
  (`mix phx.server`, `iex -S mix`). In a release, or in any other Mix
  environment, nothing is sent to the client and each crash logs a warning
  saying so. If you set `debug_errors: true` outside development and relied
  on the relay, for example on a remote development machine that runs a
  release, change it to `config :dstar, debug_errors: :force`, which relays
  everywhere. The default stays `false`, and the server-side `Logger.error`
  is unchanged. `debug_errors` is now listed in the README's Configuration
  section as the one documented `config :dstar` key.

### Removed

- **Breaking:** **`Dstar.remove_signals/2,3`,
  `Dstar.Signals.remove_signals/2,3` and `Dstar.Signals.format_remove/1,2`
  are gone.** Dstar follows the Datastar SDK specification and the Go and
  Clojure SDKs, which have no such function: a signal is removed by patching
  it to `nil`, which is what these helpers sent. Write each path as a nested
  map with `nil` where the path ends, and pass it to `patch_signals`
  (`Dstar.Signals.patch`, or `format_patch` for `format_remove`). The
  options are the same.

  | Removed | Use |
  |---------|-----|
  | `Dstar.remove_signals(conn, "count")` | `Dstar.patch_signals(conn, %{count: nil})` |
  | `Dstar.remove_signals(conn, "user.profile.theme")` | `Dstar.patch_signals(conn, %{user: %{profile: %{theme: nil}}})` |
  | `Dstar.remove_signals(conn, ["user.name", "user.email"])` | `Dstar.patch_signals(conn, %{user: %{name: nil, email: nil}})` |
  | `Dstar.Signals.remove_signals(conn, "count", opts)` | `Dstar.Signals.patch(conn, %{count: nil}, opts)` |
  | `Dstar.Signals.format_remove("count")` | `Dstar.Signals.format_patch(%{count: nil})` |
  | `remove_signals(conn, "draft")` in a page or component | `patch_signals(conn, %{draft: nil})` |

  What the browser receives is the same, so what the user sees is too: the
  signal leaves the browser's signal store and is no longer sent with
  requests, and the page does not change (see Documentation below). If a
  call was there to hide or clear something on screen, patch an empty value
  such as `""` instead.

  Search your code for `remove_signals` and `Signals.format_remove`. A
  `Dstar.remove_signals(...)` call left behind compiles with an "undefined
  or private" warning and raises `UndefinedFunctionError` when it runs; a
  bare `remove_signals(...)` in a page or component does not compile.
  `Dstar.Elements.format_remove/2` is a different function and stays. A
  `nil` removes everything nested under the signal. A list that named a
  signal and then one of its descendants, `["user", "user.name"]`, removed
  only the descendant in 0.4: write `%{user: %{name: nil}}` if you want
  that.
- **Breaking:** `Dstar.event/2,3` and `Dstar.Actions.event/1,2,3` are gone.
  They were deprecated in 0.0.4 and only ever called `post`. Replace each
  call with `post` and the same arguments (or `get`, `put`, `patch`,
  `delete` for another verb):

  | Removed | Use |
  |---------|-----|
  | `Dstar.event(MyHandler, "save")` | `Dstar.post(MyHandler, "save")` |
  | `Dstar.event("save", opts)` | `Dstar.post("save", opts)` |
  | `Dstar.event(MyHandler, "save", opts)` | `Dstar.post(MyHandler, "save", opts)` |
  | `Dstar.Actions.event("save")` | `Dstar.Actions.post("save")` |
  | `Dstar.Actions.event(MyHandler, "save")` | `Dstar.Actions.post(MyHandler, "save")` |
  | `Dstar.Actions.event("save", opts)` | `Dstar.Actions.post("save", opts)` |
  | `Dstar.Actions.event(MyHandler, "save", opts)` | `Dstar.Actions.post(MyHandler, "save", opts)` |

  The deprecation never produced a compiler warning, so search your code
  for `Dstar.event(` and `Actions.event(`. A call left behind compiles with
  an "undefined or private" warning and raises `UndefinedFunctionError`
  when it runs. `event/2` inside a `Dstar.Page` or `Dstar.Component` is a
  different function and is not affected.

### Documentation

- **Added an "Upgrading to 1.0" guide** (`docs/upgrading-to-1.0.md`, in the
  Hex docs). It lists every breaking change since 0.4.1 with a before and
  after, and a search that tells you whether your app is affected wherever a
  search can find the affected code.
- **Linked the running examples.** The README and the Hex package page now
  link the demo site and One Billion Beats, a shared drum machine with a
  Dstar and a LiveView interface, along with their source.
- **Added a stability and versioning page** (`docs/stability.md`, in the Hex
  docs). It states what Dstar will promise from 1.0.0: which modules are
  public, what a major version protects, what a minor release may change,
  how deprecations work, and which versions are supported. Nothing changes
  for 0.x.

- **Corrected packaged examples that no longer matched the library**, in
  the README, `usage-rules.md`, the `usage-rules/` tree and the migration
  guide. These files ship in the Hex package and coding agents follow them,
  so check anything you copied from them:
  - `usage-rules/error-handling.md` showed an "error plug" that returned the
    conn and so could not rescue a handler, a `dispatch` router macro and a
    `patch_fragments` function that do not exist, and an error view that
    started SSE. It now shows a plug that wraps `Dstar.Plugs.Dispatch`. Its
    rescue pattern checks `conn.state` instead of always calling
    `Dstar.start/1`, which raises `Plug.Conn.AlreadySentError` in a
    `Dstar.Page` handler.
  - "No keepalive needed" was true of reconnecting, which Datastar does by
    itself. But a hand-written `receive` loop learns that the client left
    only when a write fails. The streaming docs now say so, and their
    hand-written loops call `Dstar.check_connection/1` in an `after` clause.
    `Dstar.Stream.run/2` and `Dstar.Page` streams already probed the
    connection.
  - `:selector` is optional for `Dstar.patch_elements/3`, not required, and
    `loading-states.md` no longer passes it a list of maps. The `use-dstar`
    skill and the dependency lists now describe the optional page layer,
    which needs Phoenix and Phoenix LiveView, and the opt-in
    `Dstar.Utility.StreamRegistry` process.
  - A test now checks every shipped Markdown file against the compiled
    library. CI fails when one names a `Dstar` function, arity or module
    that does not exist, or shows Elixir that does not parse or a module
    that does not compile. Every `iex>` example in `Dstar.Actions` now runs
    as a doctest, not only `js_value/1`.
- **Corrected the Datastar attributes and actions in the packaged docs to
  Datastar 1.x syntax**, in `usage-rules.md` and the `usage-rules/` tree.
  Coding agents follow these files, and several forms they showed do
  nothing in Datastar 1.x, so check anything you copied from them:
  - `data-model="name"` is `data-bind:name`. `data-on-submit`,
    `data-on-focus` and `data-on-load` are `data-on:submit`, `data-on:focus`
    and `data-init`. `data-bind-disabled` and `data-bind-class-error` are
    `data-attr:disabled` and `data-class:error`. `data-intersect` is
    `data-on-intersect`.
  - A modifier's argument follows a dot: `__debounce.300ms`. With
    `__debounce_300ms` the handler ran on every event.
  - In an expression the element is `el`, not `$el`, and `data-ref:name`
    creates `$name`, not `$refs.name`. `@action@save` is not an action;
    those examples now call `Dstar.post/2`.
  - `datastar.js` has no `data-for`, no `data-teleport` and no
    `window.dsDatastar`. Lists are now rendered on the server and patched as
    elements, and a message dismisses itself with `data-effect` or
    `data-init__delay`.
  - `data-scroll-into-view`, `data-persist`, `data-replace-url` and
    `data-view-transition` are Datastar Pro attributes, and are now labelled
    as such. `data-persist` takes a filter object, not a list of names.
  - `Dstar.post/3` and Datastar's actions have no `indicator` option. The
    `data-indicator` attribute alone names the loading signal.
  - A `<select>` example now declares its signal first: Datastar v1.0.0
    reads an undeclared one as a number. The modal example opened and
    closed on the same click.
  - `usage-rules/datastar-attributes.md` states the versions it was checked
    against (v1.0.0 and v1.0.5) and lists the forms Datastar 1.x ignores
    with their replacements. The README said Datastar clients after v1.0
    send DELETE signals in the body; v1.0.0 to v1.0.5 send them in the
    query, and it was the release candidates that sent a body.
  - A test now fails when a shipped Markdown file uses one of these forms.
- **Corrected four more Datastar claims in the docs.** Check anything you
  copied from them:
  - The form examples patched `errors: %{}` to clear validation errors.
    Datastar merges a signal patch into the signals the browser already has,
    so that changes nothing and the old messages stay on screen. The
    examples in `usage-rules/error-handling.md` and the `use-dstar` skill's
    `api-patterns.md` now send every field, with `""` where there is no
    error, on success and on failure.
  - The `Dstar.Signals.fetch/2` documentation said Datastar clients after
    v1.0 send DELETE signals as a JSON body. Datastar v1.0.0 to v1.0.5 send
    them in the `datastar` query parameter, and it was the release
    candidates that sent a body. What `fetch/2` does is unchanged.
  - `Dstar.Page.Helpers.event/2` gave `"{indicator: 'saving'}"` as an
    example `:opts` value. Datastar's actions have no `indicator` option;
    the example is now `"{requestCancellation: 'disabled'}"`.
  - The README's script tag loads Datastar v1.0.5, the latest release.
    v1.0.0, which it loaded before, reads a `<select>` bound to an
    undeclared signal as a number, so a text option becomes `NaN`.
- **The docs now say what removing a signal does on screen: nothing.**
  A `nil` value in `patch_signals/2,3` deletes the signal from the browser's
  store, which is the one way to remove a signal. On Datastar v1.0.0 and
  v1.0.5 an element bound to that signal with `data-show`, `data-text`,
  `data-class`, `data-attr` or `data-bind` keeps what it showed and stops
  updating, even when the signal is patched again later, and a `data-bind`
  input stops sending what is typed. `Dstar.patch_signals/3` and
  `Dstar.Signals.patch/3` now say so under "Removing a signal". What
  `patch_signals` sends is unchanged. Check anything you copied from the
  docs:
  - Examples in `usage-rules/error-handling.md` cleared a message with
    `error: nil`, `success: nil` or `result: nil`. The alert stayed on
    screen and ignored later errors, or never appeared at all. They now
    patch `""`. To hide or clear something, patch the empty value of the
    signal's type: `""`, `false` or `0`.
  - The `use-dstar` skill's `api-patterns.md` removed the
    `user.profile.avatar` signal to take an avatar off the page, which left
    it there. It now patches `""`, and the image has a `data-show`.
  - The optimistic-update example in `usage-rules/loading-states.md` resets
    `_updating_id` to `""` instead of `nil`. It worked before, because its
    expression also reads `$_toggling`.
  - A test now fails when an Elixir example in a shipped Markdown file
    patches a signal to `nil`, unless a comment above the call says that it
    removes the signal.

## 0.4.1 — 2026-12-16

### Fixed

- **`Dstar.Test.assert_patched_signals/2` no longer passes when a signal is
  absent.** Comparison now uses `Map.fetch/2`, so expecting `nil` fails when
  the signal was never patched and passes only when the emitted JSON
  explicitly contains the key with null (as `remove_signals/2` produces).
  Failure messages distinguish "signal was not patched" from "signal had the
  wrong value" and include the full patched signal map. Atom/string key
  normalization remains top-level-only; nested JSON object keys must be
  strings.

## 0.4.0 — 2026-12-15

### Added

- Datastar patches now start SSE on the first write to an unhalted, unset
  conn with no status or status 200. Explicit `Dstar.start/1` still works.
  Raw SSE events and stream ownership are unchanged.

### Security

- **Crash reports now redact sensitive exception terms, not only stacktrace
  argument lists.** The crash formatter redacts `%Plug.Conn{}` and
  sensitive keys (`csrf`, `password`, `token`, `secret`, `cookie`,
  `authorization`, plus Phoenix's `:filter_parameters`) inside `MatchError`,
  `KeyError`, `CaseClauseError`, `WithClauseError`, `BadMapError`,
  `BadStructError`, `BadBooleanError`, `TryClauseError`, and
  `Protocol.UndefinedError` before logging in `Dstar.Plugs.Dispatch` and
  `Dstar.Page.Plug` or relaying to the browser console under `debug_errors`.
- **Validated `:idle_check`, `:max_bytes`, and `:max_signal_bytes` options.**
  `Dstar.Stream.run/2` and `use Dstar.Page` reject non-positive `:idle_check`
  values (preventing an infinite liveness-probe loop on `<= 0`).
  `Dstar.Plugs.RenameCsrfParam` and `Dstar.Plugs.Dispatch` now
  validate `:max_bytes` / `:max_signal_bytes` as positive integers at init time
  (previously `max_bytes: nil` silently bypassed the size guard).
- **Bounded `Dstar.Utility.StreamRegistry` calls.** Claims and releases use a
  finite timeout (default 5s, configurable via `:claim_timeout` on
  `start_stream/3` and `Dstar.Stream.open/2`) instead of `:infinity`, so a
  stalled coordinator fails closed with 503 rather than hanging callers.
- **Hardened `mix dstar.https`.** `validate_host!/1` now uses `\A…\z` anchors
  (rejecting trailing newlines), the confirmation prompt displays the actual
  `ip` and `hosts_file`, unreadable hosts files fail closed instead of
  appending blindly, and Windows exits with native guidance before running
  `mkcert -install`.
- **Cleaned up insecure patterns in shipped docs and `usage-rules/`.** Removed
  client-chosen PubSub topic subscription and raw `inspect(signals)` /
  unscrubbed stacktrace logging from `usage-rules/error-handling.md`; added
  ownership checks, allowlists, and HTML escaping in `api-patterns.md` and
  `SKILL.md`; added sanitization guidance to `javascript-islands.md`; fixed
  broken template syntax in `loading-states.md`; clarified GET CSRF exemption,
  user-scoped `stream_key/1`, dev-only `debug_errors`, raw `patch_elements`
  binaries, `decode_module/1` allowlist requirement, `plug_crypto >= 2.2.1`,
  and CDN vendoring/SRI guidance.
- **Updated the development and test lockfile** to `phoenix` 1.8.19 and
  `phoenix_live_view` 1.2.17 for EEF-CVE-2026-121807, EEF-CVE-2026-144442,
  and EEF-CVE-2026-147458. Applications must update their own lockfiles.
- **Updated lockfile dependencies** (`phoenix` 1.8.17, `phoenix_live_view`
  1.2.15, `plug` 1.20.4) to address EEF-CVE-2026-128361, EEF-CVE-2026-129344,
  EEF-CVE-2026-126334, and EEF-CVE-2026-120287, and unlocked unused
  `cowboy_telemetry` and `ranch`.

## 0.3.3 — 2026-11-11

### Security

- **Crash logs no longer contain request data.** When a handler raised,
  `Dstar.Plugs.Dispatch` and `Dstar.Page.Plug` logged the stacktrace as
  is. For a `FunctionClauseError` (any unexpected event name or signal
  shape) its top frame holds the call's arguments, so the log got the
  whole conn and every signal: cookies, the `authorization` header, the
  CSRF token, passwords. Both plugs now replace argument lists with
  arities before logging, before the `debug_errors` console relay, and in
  the re-raised stacktrace that error trackers see. The event name in the
  Dispatch log line is truncated to 100 characters.
- **The usage rules no longer teach an injectable pattern.** They showed
  `data-signals:id={"'#{@id}'"}` as the way to pass a dynamic string and
  called it escaping. Datastar evaluates the attribute as JavaScript, so a
  `'` in the value ends the string and the rest runs. Every example now
  uses the new `Dstar.js_value/1`. If you copied the old pattern for
  anything other than an integer or the CSRF token, switch to it.
- Bumped `phoenix_html` to 4.4.0 in the lockfile
  (EEF-CVE-2026-117645, transitive via `phoenix_live_view`; dstar never
  passes request-derived attribute names to it). CI now runs
  `mix hex.audit`.

- **`Dstar.Plugs.RenameCsrfParam` no longer does unbounded or needless
  work before CSRF validation.** It skips GET/HEAD/OPTIONS (which
  `Plug.CSRFProtection` never checks), stops at the first valid source so
  the `datastar` JSON is only decoded when the body has no token, reads
  `datastar` from the query string only (a `datastar` key in a POST body
  is not a token channel), and skips values over the new `:max_bytes`
  option (default: the `Dstar.Signals.fetch/2` limit). A POST whose body
  no parser fetched (e.g. `text/plain`) now passes through instead of
  raising a 500.
- **`Dstar.Signals` rejects a non-object JSON body even after
  `RenameCsrfParam` ran.** Plug.Parsers wraps `[]`/`42`/`null` as
  `%{"_json" => ...}`; the plug's added `_csrf_token` made that a two-key
  map that was accepted as signals.

- **A stream whose client is gone no longer lives on while messages keep
  arriving.** `Dstar.Stream.run/2` (and so every `Dstar.Page` stream)
  restarted its `:idle_check` timer on every message, so a steady flow of
  messages the app ignores (filtered PubSub traffic) postponed the
  liveness probe forever. The probe now runs on a fixed deadline: at
  least every `:idle_check` ms, however busy the mailbox.
- **`Dstar.Utility.StreamRegistry` survives a stray message** instead of
  crashing and dropping every claim, and `unregister_self/0` looks up the
  caller's claims in an index instead of scanning all of them inside the
  coordinator.

### Added

- **`Dstar.js_value/1`** (and `Dstar.Actions.js_value/1`) encodes any
  value as a JavaScript literal for `data-signals:*` and other Datastar
  expression attributes: JSON with `<`, `/`, U+2028/2029 and `$` escaped.

### Changed

- **Faster SSE encoding.** Element and signal patches are built as iodata
  in one pass (each value split once, no per-line string or join), and
  `patch/3` hands the iodata straight to the adapter. Multiline HEEx
  patches encode 3–7x faster (1.1 MB: 74 ms → 16 ms). Output bytes are
  unchanged.
- **DELETE signals fall back to the JSON body.** `Dstar.Signals.fetch/2`
  and `read/1` use the `datastar` query parameter when present (Datastar
  v1.0) and otherwise the body, which newer Datastar clients send.
- **Releases are published from CI with
  [Hex Workload Identity](https://hex.pm/docs/workload-identity).** A tag
  push runs `.github/workflows/release.yml`, which publishes with a
  short-lived, package-scoped token instead of a stored API key. Each
  release's Provenance card on hex.pm links to the commit and workflow run
  that built it.

## 0.3.2 — 2026-10-24

### Security

- **Bumped `plug_crypto` to 2.2.1** in the lockfile for
  [CVE-2026-105963](https://github.com/elixir-plug/plug/security/advisories/GHSA-ffw9-w85g-f2vh)
  (secret key base exposed in stack-trace arguments when a wrong-typed
  token reaches `Plug.Crypto`). `plug` 1.20.3 is already outside the
  affected 1.6.3–1.6.4 range. Also bumped `phoenix` to 1.8.16,
  `phoenix_live_view` to 1.2.13 and `phoenix_pubsub` to 2.4.1 (routine
  patch releases, no known advisories).
- **`Dstar.Plugs.RenameCsrfParam` only copies binary token values.** A
  `csrf` signal of any other type — `nil`, a list (`?csrf[]=x`), a number
  or object from a JSON body — is ignored instead of written into
  `body_params["_csrf_token"]`, so request-controlled wrong-typed
  arguments never reach `Plug.Crypto` call paths under
  `Plug.CSRFProtection`. A non-binary token now behaves like a missing
  token and fails validation with the ordinary invalid-CSRF-token error.
  Previously a `nil` signal was copied through. No valid-token request
  changes behavior.

## 0.3.1 — 2026-10-04

### Changed

- **Page callbacks share one crash policy.** A raise in `handle_event/3`,
  `handle_connect/2` or `handle_info/2` is logged and re-raised, and with
  `config :dstar, debug_errors: true` it is also relayed to the browser
  console. Previously `handle_event/3` crashes were not logged by Dstar, and
  stream crashes were never relayed to the console. Event and stream POSTs
  now share one path for reading signals and running `authorize/2`.

## 0.3.0 — 2026-09-29

### Upgrading from 0.2

Most apps need no code changes. Check these:

- **Action URL expressions changed shape (#25).** Page `event/2`, `connect/1`,
  component and `Dstar.Actions` expressions are now built by one structured
  builder: literals are JSON-encoded and segments are percent-encoded. Tests
  that assert the literal old strings (for example
  `"@post(location.pathname, {retryMaxCount: Infinity})"`) must be updated.
  `phoenix_test_datastar` needs 0.0.3 or later to resolve the new URLs.
- **`prefix:` is validated.** Values that aren't a local absolute path raise
  `ArgumentError`. `""` and `"/"` still mean no prefix.
- **`Dstar.Scripts.redirect/3` rejects off-origin destinations** unless you
  pass `external: true` or `allow: [host]`.
- **Hand-rolled stream loops** should not match `{:EXIT, _, :replaced}`: the
  registry's replacement signal is now generation-tagged. Move the loop to
  `Dstar.Stream.run/2`, or use `start_stream/2,3` plus `release/1`.
- **Malformed, non-object or oversized signals** now get a 400/413 before
  Page, Dispatch or keyed-stream handlers run.


### Added

- **`Dstar.Stream` — the stream loop for plain controllers.** `open/2`
  starts SSE, optionally claiming a per-tab `key:` first, and returns
  `{:ok, conn}` or `{:error, conn}` with an ordinary 400/413/503 response
  (never SSE). `run/2` owns the receive loop through `:connect`, `:info`,
  `:replaced`, `:disconnect`, and `:idle_check` options. It recognizes only
  its own generation-tagged takeover signal, releases the claim before
  `:replaced`/`:disconnect` and on any raise, skips `{:plug_conn, :sent}`,
  and leaves Bandit's HTTP/2 flow-control messages for Bandit, which a
  catch-all `receive` would swallow. `Dstar.Page` streams now run on it with
  unchanged behaviour. `Dstar.start_stream/2,3` and
  `StreamRegistry.release/1` remain supported for loops that own their
  `receive`.

### Security

- **StreamRegistry claims and takeovers are now linearizable and fail closed
  (#32).** The opt-in registry is one coordinator process that serializes claim
  generations. Concurrent contenders have defined ordered outcomes, every
  successful generation remains tracked through handover, and the final
  claimant is the sole active owner.

  `start_stream/2,3` now calls `Dstar.start/1` only after a keyed claim
  succeeds. Coordinator failure returns a halted, non-SSE 503 conn instead of
  silently starting an undeduplicated stream; missing/invalid `tabId` remains
  the intentional unkeyed rollout fallback. `Dstar.Page` skips
  `handle_connect/2` and its loop on that failure.

  Replacements carry an opaque generation capability. Their internal exit
  reason is now tagged; Page preserves the legacy `:replaced` shape for
  application callbacks. Hand-rolled loops should use `start_stream/2,3` and
  `release/1` instead of consuming that internal message. Page ignores stale
  replacement messages on reused keep-alive processes and synchronously
  releases the exact claim before disconnect cleanup. Release and escalation
  are serialized, so escalation cannot kill a process after its release has
  returned; uncooperative trapping holders still face bounded kill escalation.

- **Signal fetching is now bounded, object-only, and conn-safe (#29).**
  `Dstar.Signals.fetch/2` (also `Dstar.fetch_signals/2`) returns the parsed
  signal map together with Plug's updated conn, accepts JSON objects only,
  distinguishes malformed/non-object input from missing signals, and bounds
  both raw-body read sizes plus GET/DELETE `datastar` JSON before decoding.
  The default limit is 1,000,000 bytes and is configurable per call; Page and
  Dispatch expose `:max_signal_bytes`.

  Page events/streams, component Dispatch, and `StreamRegistry.start_stream/2`
  use the safe path. Malformed/non-object input receives 400 and oversized
  input receives 413 before SSE, handlers, or registry claims start. The
  map-only `read_signals/1` convenience remains for already-fetched
  Phoenix/Plug params; plain Plug consumers must use `fetch_signals/2` and
  thread its conn. Applications whose `Plug.Parsers` runs first must bound
  that parser's `:length` and `:read_length` too.

- **Pages can reject event and stream POSTs with a normal 401/403
  before SSE starts (#28).** Optional `authorize/2` runs
  after signals are read and before `Dstar.SSE.start/1` /
  `start_stream/2`. A halted or already-staged response is returned as
  ordinary HTTP — no chunked 200, no `handle_event/3` /
  `handle_connect/2`, no `stream_key/1` registration. Assigns set in
  `authorize/2` are visible to later callbacks.

  `mount/2` still authorizes only the GET. Router and component-module
  allowlists select *code*, not whether the current user may perform
  the event or touch a record id interpolated into the event name.
  Session-wide authentication stays in the surrounding `pipe_through`;
  `authorize/2` is the page-local / resource-specific seam. Component
  handlers (which call `start/1` themselves) must authorize before
  that call if they need a normal 401/403.

- **CSRF guidance is fail-safe, and `RenameCsrfParam` no longer lets a
  query `_csrf_token` hide a valid source token (#27).** The plug decides
  whether `_csrf_token` is already present by inspecting `body_params` —
  the map `Plug.CSRFProtection` reads — not merged `params`. Precedence
  when writing: existing body `_csrf_token`, body `csrf` signal, `csrf`
  inside the `datastar` query param, then a last-resort top-level `csrf`
  param. The `x-csrf-token` header is left to Plug (body token first, then
  header). Docs no longer treat session/auth checks as a CSRF substitute;
  SameSite and login are defense-in-depth. GET/DELETE leakage advice now
  redacts the entire `datastar` query value and recommends
  `Referrer-Policy: no-referrer` or `origin` (`same-origin` still sends
  path/query on same-origin requests). Header transport is the strongest
  hygiene option.

- **Action builders no longer interpolate caller values into executable
  Datastar/JavaScript or URL structure (#25).** Core Actions, Page, Component,
  and stream-connect expressions now share one structured builder. Literal
  event/module values are percent-encoded as one path segment and JavaScript
  string chunks are JSON-serialized; the default dynamic module signal is
  encoded under equivalent rules at runtime. Exact empty/`.`/`..` segments are
  rejected because browser URL parsing normalizes them.
- `prefix:` now accepts only local absolute application paths beginning with
  one `/`; protocol-relative/cross-origin, dot-segment, backslash, query,
  fragment, control-containing, malformed-percent, and non-UTF-8 values raise
  `ArgumentError`. Component `data-ds-base` is checked against the same runtime
  safety boundary, and page pathnames cannot become protocol-relative targets.
- Page/Component event `:opts` and Page connect `:opts` remain raw JavaScript
  for trusted developer-authored configuration only. They are not a data API
  and must never contain request, stored, slug, or user values.

- **`Dstar.Scripts.redirect/3` destination policy.** JSON-encoding the URL
  prevented JavaScript string breakout but not a dangerous destination:
  `javascript:` assigned to `window.location.href` is DOM XSS, and unrestricted
  absolute / protocol-relative URLs are an open redirect. Destinations are now
  validated against parsed URL components (not a prefix check) and rejected
  with `ArgumentError` before any SSE patch is emitted.

  Default: same-origin path-absolute URLs, plus query/fragment on the current
  path (`/workspaces`, `?x=1`, `#frag`). Rejected: `javascript:`/`data:`/
  `vbscript:` (including mixed-case and whitespace/control-obfuscated forms),
  protocol-relative URLs (`//evil.example`, including tab/LF/CR smuggled
  into a path so browsers parse `/\n/evil` as `//evil`), URLs with userinfo
  (`https://trusted.example@evil.example/`), and off-origin `http`/`https`.
  Off-origin `http`/`https` requires `external: true` or `allow: ["host"]`.
  `execute_script/3` is unchanged (trusted-code API).

### Fixed

- **`prefix: ""` is accepted again as "no prefix".** The #25 validation
  rejected it, although it renders exactly the default `/ds` URL.
- **`format_event`/`format_patch` now produce exactly what `send_event`/`patch`
  send.** `Dstar.SSE` builds every frame in one encoder. Before,
  `Dstar.Signals.format_patch/2` and `Dstar.Elements.format_patch/2` silently
  dropped `:event_id` and `:retry`, `format_event(nil, …)` emitted an empty
  `event:` line, and `format_event(type, [])` emitted a stray blank line.
  `Dstar.SSE.format_event/3` now accepts the same options as `send_event/4`.
- **`Dstar.Signals.patch_raw/3` sends multi-line JSON correctly.** Each line
  now goes out as its own `data: signals <line>`, which the client reassembles.
  Before, continuation lines went out without the `signals` key, and the
  client dropped them.

### Internal

- Line-terminator handling for Datastar data fields lives in `Dstar.SSE`:
  `elements` and `signals` are split per line, and every other field
  (`selector`, `mode`, …) has its terminators stripped. Elements, Signals and
  Scripts now only declare their fields.

## 0.2.0 — 2026-08-05

### Changed

- **`Dstar.Scripts.console_log/3` raises on an unknown `:level`.** It previously
  fell back to `:log` silently, which hid the typo instead of the message —
  notably `level: :warning`, Elixir's own `Logger` spelling, which is not a
  `console` method. Valid levels are unchanged (`:log`, `:warn`, `:error`,
  `:info`, `:debug`); anything else now raises `ArgumentError`, matching how
  `:mode`, `:namespace` and `:verb` are already validated elsewhere.

  This is a runtime-breaking change for callers passing an invalid level. If
  you have such a call inside a stream, the raise will end that stream.

- **`Dstar.Elements.format_patch/2` validates `:mode`.** It shared no code with
  `Dstar.Elements.patch/3` and had drifted: an invalid mode that `patch/3`
  rejects was accepted and written to the wire as `data: mode <junk>`. Both now
  build their data lines from one function, so `format_patch/2` raises on the
  same input `patch/3` does. This also means a mode passed as a **string**
  (`mode: "outer"`) is now rejected — previously it produced valid output.

### Fixed

- **`Dstar.Plugs.RenameCsrfParam` now extracts the token from the `datastar`
  query parameter.** Datastar v1.0 sends signals in the JSON request body
  for POST/PUT/PATCH but in the `datastar` URL query parameter for
  GET/DELETE (those methods carry no body). The plug previously only looked
  for a top-level `csrf` param, so DELETE requests — which
  `Plug.CSRFProtection` *does* check — could not be validated and were
  rejected under `:protect_from_forgery`. The plug now decodes the
  `datastar` param and copies the token into `body_params["_csrf_token"]`
  from either channel. New option: `:datastar_param` (default
  `"datastar"`).

- **CSRF docs corrected.** README, usage rules, and the migration guide
  claimed Datastar includes the token in *every request body*; it is a body
  param on POST/PUT/PATCH and a `datastar` query parameter on GET/DELETE.
  Docs now describe both channels, note that the token rides in the URL on
  GET/DELETE (access logs, same-origin `Referer` headers), and list
  hardening options (log scrubbing, `Referrer-Policy`, `x-csrf-token`
  header transport).

- **`Dstar` docs.** The moduledoc advertised `@post(...)` output carrying a
  `{headers: ...}` option, removed back when CSRF moved to the signal-based
  approach, and `patch_elements/3` was documented as requiring a `:selector`
  when it also targets by element `id`. The README's module tables were missing
  `nudge/2,3`, `append/3,4`, `upsert/2,3`, `format_remove/1,2`, `on_nudge/2`
  and the arity-1 dynamic verb forms.

### Internal

- `Dstar.Elements` and `Dstar.Signals` each built their SSE data lines from two
  inlined copies (`patch` and `format_patch`); both pairs now share one builder.
- `Dstar.Page.Helpers.event/2` and `Dstar.Component`'s `event/2` were the same
  function twice; both now call one shared builder in `Dstar.Actions`, and the
  verb allowlist has one definition instead of three.
- Vendored `deps/` (429 files) were tracked in git despite being gitignored;
  removed from the index.

## 0.1.6 — 2026-07-25

### Documentation

- **Retracted: the `connect()` placement warning.** 0.1.4 and 0.1.5 documented
  that a `data-init={connect()}` on the same element as the `data-signals:*` it
  needs fires before those signals are applied, so the stream POST omits them.
  That is false and the mechanism given for it does not exist.

  Isolated against the Datastar v1 bundle with a static page and an echo
  endpoint — no Elixir, no dstar in the loop. Signals and `data-init` sharing an
  element send correctly, including the exact multi-signal kebab-case shape the
  warning called broken. There is no signals-first pass in the client to support
  the claim: every plugin name is added to the restricted set as it registers,
  so that gate batches late-registered plugins rather than ordering them, and
  attributes apply in document order.

  The original report came from a measurement taken against stale tabs from a
  previous server instance with reconnect churn in flight.

  Placing `connect()` on a child element remains perfectly fine — it is simply
  not necessary.

## 0.1.5 — 2026-07-25

### Security

- **SSE field injection via a line break in `:selector`.** `Dstar.SSE` splits
  every `data:` value on line terminators so multi-line `elements` HTML frames
  correctly (the 0.1.1 fix). `selector` went through the same path, so a line
  break in it opened a *second* field inside the same event — and the Datastar
  client **accumulates** repeated fields rather than overwriting them, joining
  them with newlines. An injected `elements` line was therefore prepended to
  the real HTML and morphed into the DOM of every subscribed client:

      conn |> Dstar.patch_elements(html, selector: "#row-" <> untrusted)

  With `untrusted` carrying `"1\nelements <img src=x onerror=…>"`, that is
  stored XSS; a plainer payload silently redirects the patch at an attacker's
  chosen selector (`selector body > *` on a `remove` deletes the page). Any
  selector built from a record id, slug, or other user-supplied value was a
  vector. 0.1.1 closed frame injection — escaping into a *new event* — but not
  field injection *within* an event.

  Line terminators are now stripped from `:selector`, where they are
  meaningless anyway. `mode` and `namespace` were never reachable (validated
  against fixed atom lists), and `signals` is JSON-escaped.

  Found while adversarially reviewing the `ash_dstar` Stream bridge, which
  derives a DOM id from a record's primary key — a string primary key
  containing a newline reaches `remove_elements/2` as a selector.

## 0.1.4 — 2026-07-25

### Fixed

- **Stream takeover did nothing on the default stack** (#17). Bandit
  connection processes trap exits, so `StreamRegistry`'s
  `Process.exit(pid, :replaced)` arrived as a message instead of killing
  the old stream: dedup silently did not happen, every navigation stalled
  5 seconds, and the registry key stayed owned by a zombie. The library
  loop now halts on `{:EXIT, _, :replaced}`, `replace_and_register/1`
  waits for the key to be *released* (killing only a holder that ignores
  the signal), the `Registry.register/3` result is no longer discarded,
  and the handover is bounded at 1s instead of 5s.
- **Stream state outlived the stream** (#18). The `Dstar.Page.Plug` receive
  loop did no teardown, so on HTTP/1.1 keep-alive — where the connection process
  survives the stream — registry entries and subscriptions leaked onto a
  process serving unrelated requests. Every exit path now unregisters from
  `StreamRegistry` and calls the new optional `handle_disconnect/1`.
- **`tabId` was registered unvalidated** (#19). Any JSON value the client
  sent became a Registry key; `""` collided every such tab onto one key.
  Now required to be a 1..64-byte non-blank binary, exposed as
  `StreamRegistry.tab_id/1`.

### Documentation

- **`data-signals:tabId` never produced a `tabId` signal** (#20). HTML
  lowercases attribute names and Datastar camelizes on hyphens, so the
  documented setup silently disabled dedup. Corrected to `tab-id`, with
  the general kebab-case rule documented for all keyed attributes.
- **`retryMaxCount` cannot bound a reconnect loop** (#21). It counts
  consecutive *connection failures* and resets on every 200, so only
  `retryMaxCount: 0` stops a cycle that reconnects successfully each pass.
  Scoped to streams ending as a transport error (HTTP/2 takeover, kill,
  crash) or with `retry: "always"` — a cleanly ended stream does not
  reconnect at all under the default `retry: "auto"`.
- The installation snippet pinned `0.1.0-alpha.2`, four releases stale.

### Added

- **`handle_disconnect/1`** — optional `Dstar.Page` callback, run on every
  exit from the receive loop, for releasing what `handle_connect/2`
  acquired. A page's own `{:EXIT, _, :replaced}` clause still runs on a
  takeover, so existing cleanup code is unaffected.
- **`Dstar.Utility.StreamRegistry.tab_id/1`** — the validated `tabId`, so
  apps driving a hand-rolled loop can rebuild the registry key.
- **`Dstar.Utility.StreamRegistry.unregister_self/0`** — releases every key
  the calling process holds; a no-op when the opt-in registry is not running.

- **Live collections.** Helpers for keeping a list current in every open tab,
  plus a [usage-rules topic](usage-rules/live-collections.md) documenting the
  blind-stream trap.
  - `Dstar.Signals.nudge/3` (facade `Dstar.nudge/3`) — patch `nudges.<key>`
    with a fresh integer so each tab re-runs its own load action with its own
    filter/sort/page signals. The default for any non-plain view.
  - `Dstar.Actions.on_nudge/2` (also in `Dstar.Page.Helpers`) — the client
    half, an attribute map for HEEx spread that fires only on that nudge.
  - `Dstar.Elements.append/4` (facade `Dstar.append_elements/4`) and
    `Dstar.Elements.upsert/3` (facade `Dstar.upsert_elements/3`) — the row
    mutation fast path for plain feeds.

## 0.1.3 — 2026-06-28

### Security

- **`<script>` attribute injection in `Dstar.execute_script/3`.**
  The `:attributes` option interpolated attribute *names* verbatim and emitted
  non-binary attribute *values* unescaped, so a developer routing untrusted
  data into a script-tag attribute name (or a non-string value) could break
  out of the `<script …>` tag and inject live markup. Attribute names are now
  validated against `[A-Za-z0-9_:.-]` (rejected otherwise), and all attribute
  values — including charlists, atoms, and other non-binaries — are
  HTML-escaped. Found via adversarial review of the 0.1.2 fix.

## 0.1.2 — 2026-06-28

### Security

- **Incomplete `<script>` end-tag escaping in `Dstar.Scripts`.**
  `execute_script/2`, `console_log/2`, and `redirect/2` neutralized only an
  exact, lowercase `</script>` in the script body, so attacker-controlled
  content containing `</SCRIPT>`, `</script >`, `</script/>`, or `</script`
  followed by any terminator broke out of the appended `<script>` element
  (HTML closes script data case-insensitively), enabling stored XSS — e.g.
  logging a user-controlled value with `console_log/2`. Escaping now
  neutralizes every `</script` case-insensitively, while leaving developer
  JavaScript — including regex literals like `/<script/` — byte-identical.
  Found via internal security audit.

## 0.1.1 — 2026-06-28

### Security

- **SSE frame injection via carriage returns.** `Dstar.Elements` framed
  element HTML and selectors into SSE `data:` lines by splitting only on
  `\n`, so a lone carriage return (`\r`) in attacker-controlled content
  survived into the wire stream. The browser's `EventSource` parser treats
  CR, LF, and CRLF as line terminators, so this let an attacker forge
  additional SSE events — e.g. a `datastar-patch-signals` event spoofing
  client signals, or a `<script>` DOM injection — affecting every viewer of
  the patched fragment. `Dstar.SSE` now splits every `data:` value on all
  line terminators, and strips line breaks from the single-valued `event:`,
  `id:`, and `retry:` fields (the latter reachable through the `:event_id`
  and `:retry` options on `patch_elements`, `patch_signals`, and the script
  helpers). Found via internal security audit.

## 0.1.0 — 2026-06-14

### Fixed

- `Dstar.Page.Helpers.patch/4` injects `:__changed__` so rendered
  components may call `assign/3` (direct calls bypass the HEEx engine,
  which normally adds it).
- `Dstar.Plugs.Dispatch` and `Dstar.Page.Plug` now log crashes from
  `handle_event`/`handle_connect`/`handle_info` before reraising —
  previously a stream callback crash was a silent dead stream.

### Added

- `connect(include_search: true)` appends `location.search` to the
  stream-connect URL for pages whose render depends on query params.

### Documentation

- Corrected the CSRF guidance across the usage rules, the `use-dstar`
  skill, and the Phoenix-Datastar migration guide to match the README and
  `RenameCsrfParam` correction: Datastar has no built-in CSRF support, so
  the token must travel as a non-prefixed `csrf` signal rather than the
  previously-documented (and nonexistent) `x-csrf-token` meta-tag path.
- Modernized the `datastar-attributes` handler examples to the conn-based
  API (`handle_event(conn, event, signals)`, `Dstar.start/1`,
  `patch_signals`, `patch_elements(html, selector:, mode:)`).

## 0.1.0-alpha.2 — 2026-06-11

### Added

- **`mix dstar.https`** — one-command trusted HTTPS for dev. Adds a
  `my-app.test` entry to `/etc/hosts` and generates a browser-trusted
  certificate via mkcert, enabling HTTP/2 so SSE streams don't exhaust the
  browser's 6-connection HTTP/1.1 limit. Tries cached `sudo -n` first,
  falls back to a GUI prompt on macOS (`osascript`) and interactive sudo
  on Linux; detects conflicting hosts entries before touching anything.
  Supports `--host`, `--cert`, `--key`, `--ip`, `--dry-run`, and `--yes`.

### Fixed

- **`Dstar.Page.Plug`'s stream loop no longer consumes Bandit's HTTP/2
  flow-control messages.** Over HTTP/2, Bandit runs each stream in its own
  process and delivers `{:bandit, {:send_window_update, _}}` (and friends)
  to that process's mailbox, consuming them by selective receive inside
  its send path. The library loop's catch-all `receive` stole those
  messages, logging them as unhandled page messages and — worse —
  discarding the window credit, which would stall the stream with a
  flow-control timeout once the send window drained. The loop now skips
  `{:bandit, _}` messages so Bandit finds them where it expects them.

- **`Dstar.Page.Plug` now loads the page module before probing its
  callbacks.** `function_exported?/3` returns `false` for modules the code
  server has not loaded yet, so under lazy code loading (dev and test on a
  fresh VM) the first GET to a page silently skipped `mount/2` — typically
  crashing `render/1` with a `KeyError` — and the first stream POST
  returned 404 despite a defined `handle_connect/2`. The plug now calls
  `Code.ensure_loaded?/1` before `function_exported?/3`.

## 0.1.0-alpha.1

The unified page module release. A Datastar page is now one module and
one router line. Alpha until the page layer has survived its proving
ground (a full production-app migration); the functional core is the
same battle-tested code as 0.0.x.

### Added

- `Dstar.Page` — `use` it for one-module pages: `mount/2`, `render/1`,
  `handle_event/3`, `handle_connect/2`, `handle_info/2`, `stream_key/1`.
- `Dstar.Page.Plug` — drives all page requests; owns the SSE receive
  loop with idle checks and stray-message tolerance.
- `Dstar.Component` — shared UI with colocated event handlers; `event/2`
  targets the dispatch URL with a client-side `data-ds-prefix` base.
- `Dstar.Router` — `dstar/2` (page routes) and `dstar_components/2`
  (dispatch route) macros.
- `Dstar.Page.Helpers` — `event/1,2`, `connect/0,1`, `patch/3,4`.
- `Dstar.Page.Assigns` — `assign`/`assign_new`/`update` working on both
  conns and component assigns.
- `Dstar.Test` — `sse_events/1`, `patched_signals/1`,
  `assert_patched_signals/2`, `assert_patched_element/2`.
- Optional deps: `phoenix ~> 1.7`, `phoenix_live_view ~> 1.0`. The
  functional core still needs only `plug` + `jason`.

### Changed

- Docs restructured around pages; the original API is now "the
  functional core". Nothing breaks: all 0.0.x code works unchanged.

## 0.0.10 — 2026-04-24

### Fixed

- **Removed `Connection: keep-alive` header from SSE responses.** The header
  is forbidden in HTTP/2 (RFC 9113 §8.2.2) and caused browsers and curl to
  reject the entire response body over HTTP/2 connections. It was also
  redundant in HTTP/1.1, where keep-alive is already the default.

## 0.0.9 — 2026-04-16

### Fixed

- **README copy fixes.** The install snippet now references `~> 0.0.9`
  (was stuck on `~> 0.0.7` in the v0.0.8 release). Removed two stale
  mentions of "CSRF headers" in the URL-generation feature list and the
  Quick Start — verb helpers stopped injecting CSRF headers in 0.0.8
  when CSRF moved to the Phoenix meta tag. Removed a stray `T` after the
  License section.

## 0.0.8 — 2026-04-16

Consolidates the unreleased 0.0.7 work (CSRF rewrite, expanded usage rules)
with Datastar v1.0 compatibility fixes. Users on 0.0.6 upgrading to 0.0.8
should read the **Changed** section — CSRF handling has been rewritten.

### Changed

- **CSRF is no longer transported through a Datastar signal.** Verb helpers
  (`Dstar.post/2,3`, `get`, `put`, `patch`, `delete`) no longer inject an
  `{headers: {'x-csrf-token': $_csrfToken}}` options object into generated
  expressions. Datastar reads the token from Phoenix's standard
  `<meta name="csrf-token">` tag and sends it as an `x-csrf-token` header
  automatically. This decouples CSRF from Datastar's signal round-tripping
  and shortens every generated expression.

  **Migration from 0.0.6:** remove any `data-signals:_csrf-token` /
  `$_csrfToken` signal from your root layout. Keep the standard Phoenix
  `<meta name="csrf-token" content={get_csrf_token()}>` tag in `<head>`.
  If you use Datastar-driven form POSTs that go through `Plug.CSRFProtection`,
  expose the token as a **non-prefixed** `csrf` signal and keep
  `Dstar.Plugs.RenameCsrfParam` in your pipeline — that plug's role is now
  scoped to bridging form posts, not SSE.

- **Datastar version references bumped from `1.0.0-RC.8` to `v1.0.0`** in
  the README, `doc/readme.md`, and the `datastar-attributes` usage rule.
  v1.0's other changes (new `data-bind` `__prop`/`__event` modifiers,
  `data-on` `__document` modifier, morphing improvements,
  `retryMaxWaitMs` → `retryMaxWait` rename, Rocket JS API rewrite) are all
  client-side and need no Dstar changes.

### Fixed

- **`Dstar.Signals.read/1` now reads signals from query params for DELETE
  requests.** Datastar v1.0 stopped sending a body on DELETE requests
  ([#1144](https://github.com/starfederation/datastar/issues/1144)), so
  signals from `Dstar.delete/2,3` actions arrived empty under the previous
  code path. `read/1` now treats GET and DELETE the same — both read from
  the `datastar` query param.

### Added

- **New usage-rules reference files** ship with the package: `error-handling.md`,
  `heex-rendering.md`, `loading-states.md`, and a full `datastar-attributes.md`
  cheat sheet. Consumers of the `usage_rules` package will pick these up
  automatically.

- **HTTP/2 SSE connection limit docs** added to the README, covering why the
  browser 6-connection-per-origin cap on HTTP/1.1 matters for long-lived
  Datastar streams and how HTTP/2 multiplexing removes it.

## 0.0.6 — 2026-03-21

### Added

- **`Dstar.Utility.StreamRegistry`** — Opt-in per-tab SSE stream
  deduplication. Tracks one stream process per user+tab using Elixir's
  `Registry`. When a new stream opens from the same tab, the previous process
  is killed instantly — no waiting for keepalive timeouts or PubSub broadcasts.
  Fixes zombie processes that hold subscriptions, run wasted DB queries, and
  exhaust the browser's 6-connection-per-origin limit on HTTP/1.1. Add it to
  your supervision tree, set a `tabId` signal in your root layout, and replace
  `Dstar.start/1` with `Dstar.start_stream/2`. Falls back to `Dstar.start/1`
  when no `tabId` is present. See the README's "Stream Deduplication" section
  for full setup.

- **`Dstar.start_stream/2`** — Convenience delegate to
  `Dstar.Utility.StreamRegistry.start_stream/2`.

## 0.0.5 — 2026-03-18

### Added

- **`Dstar.SSE.check_connection/1`** — Checks if an SSE connection is still
  open by sending an SSE comment line. Returns `{:ok, conn}` if the connection
  is active, `{:error, conn}` if closed or not yet started. Useful for
  detecting disconnections in streaming loops. Also available via
  `Dstar.check_connection/1`.

- **`Dstar.Signals.remove_signals/3`** — Removes signals from the client by
  setting them to `nil`. Accepts a single dot-notated path string (e.g.
  `"user.profile.theme"`) or a list of paths (e.g. `["user.name",
  "user.email"]`). Paths with shared prefixes are deep-merged correctly:
  `["user.a", "user.b"]` becomes `%{"user" => %{"a" => nil, "b" => nil}}`.
  Validates paths and raises on empty strings, leading/trailing/consecutive
  dots. Also available via `Dstar.remove_signals/3` and
  `Dstar.Signals.format_remove/2` for string formatting.

- **`:namespace` option for `Dstar.Elements.patch/3` and
  `Dstar.Elements.format_patch/2`** — Specify element namespace: `:html`
  (default), `:svg`, or `:mathml`. When set to `:svg` or `:mathml`, emits a
  `namespace` data line in the SSE event. Default `:html` omits the line
  (backward compatible).

### Changed

- **`Dstar.Elements.patch/3` and `Dstar.Elements.format_patch/2` now accept
  `Phoenix.HTML.safe()` tuples** in addition to plain binary strings. Pass
  HEEx template output and `Phoenix.HTML` helpers directly without manual
  conversion.

- **`Dstar.Scripts.redirect/3` now uses `Jason.encode!/1`** for URL encoding
  instead of manual JavaScript string escaping. Prevents injection via special
  characters, `</script>` sequences, and Unicode. Generated JS changed from
  `window.location='url'` to `window.location.href="url"`.

## 0.0.4 — 2026-03-15

### Added

- **HTTP verb helpers** — `Dstar.post/2,3`, `Dstar.get/2,3`, `Dstar.put/2,3`,
  `Dstar.patch/2,3`, `Dstar.delete/2,3` generate `@verb(...)` expressions for
  Datastar attributes. Same API across all verbs.

### Deprecated

- `Dstar.event/2,3` — use `Dstar.post/2,3` (or the appropriate verb) instead.
  Still works, will be removed in a future version.

## 0.0.3 — 2026-03-15

### Added

- **UsageRules integration** — ships `usage-rules.md`, streaming sub-rule, and
  a pre-built `use-dstar` skill with API patterns reference. Consumers using
  the `usage_rules` package can pull these in automatically.

### Changed

- **README rewrite** — new Quick Start walks through routes → controller →
  event handler → template, showing `patch_signals`, `patch_elements`,
  `execute_script`, and `console_log` in one cohesive counter example.
  Dispatch is now the primary routing pattern; plain controller routes shown
  as an alternative in "Without Dispatch" section.

## 0.0.2 — 2026-03-15

### Added

- Migration guide from PhoenixDatastar to Dstar (`docs/migrating-from-phoenix-datastar.md`)

## 0.0.1 — 2025-03-12

Initial release after the grug-brain simplification. The library was gutted from
1,742 lines / 15 files down to ~735 lines / 6 files. Everything that
reimplemented LiveView was deleted.

### What's in the box

- **`Dstar.SSE`** — Open SSE connections (`start/1`), send events
  (`send_event/4`, `send_event!/4`), format events as strings
  (`format_event/2`).

- **`Dstar.Signals`** — Read Datastar signals from requests (`read/1`). Patch
  signals on the client via SSE (`patch/3`). Format signal patches as strings
  (`format_patch/2`).

- **`Dstar.Elements`** — Patch DOM elements via SSE (`patch/3`) with selector,
  mode, and view transition support. Remove elements (`remove/3`). Format
  patches as strings (`format_patch/2`).

- **`Dstar.Actions`** — Generate `@post(...)` expressions for Datastar
  attributes (`event/1,2`). Encode/decode Elixir module names to/from
  URL-safe strings (`encode_module/1`, `decode_module/1`).

- **`Dstar.Plugs.Dispatch`** — Optional dynamic dispatch plug. Routes
  `POST /ds/:module/:event` to handler modules from an allowlist.

- **`Dstar`** — Thin convenience module that delegates to the above.

### What was removed

The following modules were deleted because they reimplemented LiveView's
process-per-session model, which contradicts Datastar's client-holds-state
architecture:

- `Dstar.Server` — GenServer per session (284 lines)
- `Dstar.Socket` — LiveView-style socket struct with event queues (315 lines)
- `Dstar.Plugs.Page` — Custom HTML page renderer (147 lines)
- `Dstar.Plugs.Stream` — Token-verified SSE streaming endpoint (80 lines)
- `Dstar.Scripts` — Script execution via DOM patching (106 lines)
- `Dstar.Registry` — Process registry for GenServers (28 lines)
- `Dstar.Token` — Plug.Crypto token signing (48 lines)
- `Dstar.Application` — OTP application that started the registry (15 lines)
- `Dstar.Helpers.JS` — JS string escaping helper (13 lines)
- `Dstar` behaviour and `__using__` macro — mount/handle_event/render callback
  system (rewritten to thin delegation module)

### Design

- No processes. No supervision tree. No OTP application callback.
- No behaviours. No macros. No `use Dstar`.
- Two dependencies: `plug` and `jason`.
- Designed to sit on top of deadview Phoenix. Use your controllers, templates,
  and layouts. The library just formats and sends SSE events.
