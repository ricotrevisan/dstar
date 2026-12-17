# Stability and versioning

> #### This applies from 1.0.0 {: .warning}
>
> Dstar 0.x makes no compatibility promise: a minor release may change
> behaviour. Read the [changelog](changelog.html) before upgrading a 0.x
> version. This page is the promise Dstar makes from 1.0.0 onwards.
> [Upgrading to 1.0](upgrading-to-1-0.html) lists what changes on the way.

From 1.0.0, Dstar follows [Semantic Versioning](https://semver.org). Code that
uses the public API as documented keeps working until 2.0.0. This page says
what "public API" means, so you know what you can build on.

## What is public

These modules are public:

| Layer | Modules |
|-------|---------|
| Functional core | `Dstar`, `Dstar.SSE`, `Dstar.Stream`, `Dstar.Signals`, `Dstar.Elements`, `Dstar.Actions`, `Dstar.Scripts` |
| Plugs | `Dstar.Plugs.Dispatch`, `Dstar.Plugs.RenameCsrfParam` |
| Page layer | `Dstar.Page`, `Dstar.Component`, `Dstar.Router`, `Dstar.Page.Plug`, `Dstar.Page.Helpers`, `Dstar.Page.Assigns` |
| Testing | `Dstar.Test` |
| Utilities | `Dstar.Utility.StreamRegistry` |

Within them, a major version protects:

- Every documented function and macro: its name, arity, documented options
  and return value.
- The `Dstar.Page` callbacks, and the options `use Dstar.Page` and
  `use Dstar.Component` accept.
- The routes `Dstar.Router.dstar/2` and `dstar_components/2` register, and
  that the action helpers reach them.
- The documented options of both plugs, and the HTTP status they answer a
  rejected request with.
- The documented `config :dstar` keys, listed in the
  [README](readme.html#configuration).
- What a Datastar client does with the events Dstar sends (see
  [the wire format](#the-wire-format)).

Each function, macro and plug accepts the options its docs list and no
others. An option key it does not document raises `ArgumentError`, so a
misspelt key cannot pass silently.

## What is not public

These can change in any release:

- Modules with `@moduledoc false`, functions with `@doc false`, and anything
  named with a leading `__`.
- The text of log messages, exception messages and plain-text error bodies.
  Match on the exception type or the status code, not the wording.
- The literal JavaScript that action helpers such as `Dstar.post/2` and page
  `event/2` return. The promise is that the expression reaches your handler,
  not that the string stays identical.
- The prompts and output of `mix dstar.https`.
- The wording of the packaged `usage-rules`.
- Performance.

## The wire format

Dstar sends `datastar-patch-elements` and `datastar-patch-signals` events as
the Datastar SDK specification defines them. Within a major version, the same
call produces an event that a supported Datastar client treats the same way.

The exact bytes are not part of the promise. Field order, how a multi-line
value is split across `data:` lines, and whether a default `retry:` is written
may change in a minor release. In tests, assert with `Dstar.Test` instead of
comparing `conn.resp_body` to a literal string.

## What a minor release may do

- Add functions, options, optional callbacks and modules.
- Deprecate something (see below).
- Start raising on input the docs already call invalid. Input the docs accept
  keeps working.
- Raise a minimum supported version (see
  [supported versions](#supported-versions)).

One exception: a fix for a vulnerability may change documented behaviour in a
minor or patch release when there is no compatible way to fix it. The
changelog lists it under **Security** and says what to change.

## Deprecations

A deprecated function is marked `@deprecated`, so the compiler warns, and is
listed in the changelog with its replacement. It keeps working for the rest of
the major version and is removed only in the next one.

## Supported versions

| Dependency | Supported |
|------------|-----------|
| Elixir | `~> 1.16`. CI tests 1.16 to 1.20 |
| OTP | The versions CI tests: currently 26 to 29 |
| Plug | `~> 1.14` |
| Jason | `~> 1.4` |
| Phoenix (optional, page layer) | `~> 1.7` |
| Phoenix LiveView (optional, page layer) | `~> 1.0` |
| Datastar client | 1.x. An option that needs a later 1.0 release says so in its docs: `:view_transition_selector` needs v1.0.2 |

CI runs the tests on the oldest supported Elixir with the oldest versions of
these dependencies that resolve together, and runs the functional core in a
project that has only Plug and Jason installed. The page layer needs Plug
1.15, because Phoenix LiveView 1.0 does.

A minimum version is raised only in a minor release, never a patch, and the
changelog says so. Dstar drops an Elixir version only after the Elixir team
has stopped patching it. Support for Datastar 1.x clients is not dropped
within Dstar 1.x.

## Which versions get fixes

- The latest 1.x minor gets bug and security fixes.
- 0.4.x gets security fixes for three months after 1.0.0 is released.
- Older versions get none. Upgrade.

## Release candidates

A version such as `1.0.0-rc.1` is a preview. Only bug fixes land between a
release candidate and the final release, but the promise on this page starts
with the final release.
