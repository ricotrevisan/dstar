# AGENTS.md

Guidance for AI agents working in this repository.

## What this is

`dstar` is the batteries-included Datastar toolkit for Elixir — SSE helpers,
event dispatch, CSRF handling, stream deduplication. Successor to
[PhoenixDatastar](https://hex.pm/packages/phoenix_datastar). It works on any
Plug-based app (Phoenix controllers, plain Plug, Bandit); Phoenix and
LiveView are **optional** dependencies used only by the page layer.

## Architecture rules

Respect the two-layer split when adding features:

- **Functional core** — `Dstar.SSE`, `Dstar.Signals`, `Dstar.Elements`,
  `Dstar.Actions`, `Dstar.Scripts`, the `Dstar.Plugs.*`. Depends only on
  `plug` and `jason`. No processes, no application callback, no config, no
  generators.
- **Page layer** — `Dstar.Page`, `Dstar.Component`, `Dstar.Router`, page
  helpers. Opt-in; requires Phoenix/LiveView.

The only process in the package is `Dstar.Utility.StreamRegistry`, and it is
**opt-in** — keep it that way. Prefer pure functions. When the same wire
format is built in two places (e.g. patch vs. `format_patch`), share one
builder instead of inlining a copy.

Keep code compatible with `elixir: "~> 1.16"` (see `mix.exs`). CI tests
Elixir 1.16 on OTP 26, with `mix.lock` and with the oldest dependencies
`mix.exs` allows (`.github/min-deps.lock`). If you raise a dependency floor
in `mix.exs`, regenerate that lock and update the table in
`docs/stability.md`.

`.github/core_only/` is a Mix project with only Dstar, Plug and Jason
installed. CI runs it to prove the core needs no Phoenix:
`cd .github/core_only && mix deps.get && mix test`.

## CSRF — how the token travels

Phoenix expects the CSRF token in `_csrf_token`, but Datastar treats
`_`-prefixed signal keys as front-end-only and never sends them to the
backend — so the token rides as a **non-prefixed** signal (`csrf`).
Transport depends on the HTTP method:

- **POST / PUT / PATCH** — signals are the JSON request body; the token
  arrives as a top-level body param.
- **GET / DELETE** — signals go in the `datastar` **URL query parameter**
  (those methods carry no body). **Do not write "the token travels in every
  request body"** — on GET/DELETE it is in the query string.

`Dstar.Plugs.RenameCsrfParam` extracts the token from either channel into
`body_params["_csrf_token"]` for `Plug.CSRFProtection`. It decides whether
that key is already present by inspecting `body_params`, not merged
`params` — a query `_csrf_token` must not suppress a valid body or
`datastar` source. Validation is cryptographic against the session-derived
token, so renaming an attacker-chosen value is not a bypass — but the URL
placement on GET/DELETE means the token lands in access logs and
same-origin `Referer` headers; the README's CSRF section documents the
hardening options (`no-referrer`/`origin`, redact the whole `datastar`
query value, or `x-csrf-token`). Session/auth checks are not a CSRF
substitute.

## Docs must stay in sync

Behavior changes need matching updates in all of these, or CI/docs drift:

- `README.md`
- `usage-rules.md` and `usage-rules/` (including
  `usage-rules/skills/use-dstar/SKILL.md` and
  `references/api-patterns.md`) — these ship in the Hex package
- `docs/migrating-from-phoenix-datastar.md`
- `docs/upgrading-to-1.0.md` (every breaking change before 1.0.0, with a
  before and after)
- `CHANGELOG.md` (one entry per user-visible change, under `## Unreleased`)
- Module `@moduledoc`/`@doc` — ExDoc is the main reference

`test/dstar/shipped_docs_test.exs` checks every Markdown file in the package
except the changelog and `docs/upgrading-to-1.0.md`: each `Dstar` function, arity and module it names must
exist, each `elixir` block must parse, and a block that is only modules must
compile.

## Testing

- `mix test`; write tests mirroring the lib layout under `test/dstar/`.
- Unit tests run `async: true` where possible.
- Plug tests use `Plug.Test` conns; SSE assertions use the `Dstar.Test`
  helpers.
- Run `mix format --check-formatted` and `mix compile --warnings-as-errors`
  before committing.

## Git workflow

- **Merge PRs with "Rebase and merge"** (or squash) — Rico prefers a linear
  history where every commit and tag sits on a single line. Do not create
  merge commits.
- Rebase-merging **replays branch commits onto `main` with new SHAs**. The
  original pre-rebase commits remain on the feature branch. This is expected,
  not a problem.
- After a PR merges, GitHub auto-deletes the head branch. If you ever see
  "splinters" hanging off the graph in a Git GUI, they are almost always
  **stale local remote-tracking refs**, not real branches — clean them up with
  `git fetch --prune`. Confirm a branch is truly merged before deleting it with
  `git cherry main origin/<branch>` (patch-id comparison catches rebased
  commits that `git branch --merged` misses).

## Housekeeping

- CI builds the docs and the Hex package on every PR.
  `.github/scripts/check-package.sh` lists the files the package must ship;
  add a new shipped doc there and to `package` in `mix.exs`.
- **Never commit `deps/`** — it was tracked once by mistake and untracked in
  `287ea40`. `doc/` is ExDoc build output; regenerate it with `mix docs`, don't
  edit it by hand. Both are gitignored.
- Releases: bump `@version` in `mix.exs` and add a dated `## X.Y.Z — YYYY-MM-DD`
  CHANGELOG section in a PR. After it merges, tag `vX.Y.Z` on `main` and push
  the tag. `.github/workflows/release.yml` waits for approval in the `release`
  environment, then publishes the package and docs with Hex Workload Identity
  (no `HEX_API_KEY`) and creates the GitHub Release from the CHANGELOG
  section. Don't publish by hand, and don't rename the workflow file or the
  environment: hex.pm trusts those exact names.
  The "Immutable release tags" ruleset blocks moving or deleting `v*` tags;
  fix a bad release with a new patch version. Keep workflow actions pinned
  to commit SHAs.
