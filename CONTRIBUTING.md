# Contributing to Dstar

Bug reports, feature discussions, and pull requests are welcome on [GitHub Issues](https://github.com/ricotrevisan/dstar/issues). For security vulnerabilities, please follow [SECURITY.md](SECURITY.md) instead of opening a public issue.

## Development setup

Dstar requires Elixir 1.16 or later.

```bash
mix deps.get
mix test
```

Optional checks that CI also runs:

```bash
# Verify the functional core needs no Phoenix or LiveView
cd .github/core_only && mix deps.get && mix test

# Browser action URL regression suite
npm ci && npx playwright install chromium
mix test --only browser test/browser/action_url_browser_test.exs
```

## Architecture

Keep the two-layer split when adding features:

- **Functional core** (`Dstar`, `Dstar.SSE`, `Dstar.Stream`, `Dstar.Signals`, `Dstar.Elements`, `Dstar.Actions`, `Dstar.Scripts`, and `Dstar.Plugs.*`) — depends only on `plug` and `jason`. No processes, no application callback, no config, no generators.
- **Page layer** (`Dstar.Page`, `Dstar.Component`, `Dstar.Router`, and page helpers) — opt-in; requires Phoenix and LiveView.

`Dstar.Utility.StreamRegistry` is the only process in the package and stays opt-in. Prefer pure functions and keep code compatible with `elixir: "~> 1.16"`.

## Before opening a pull request

Run:

```bash
mix format --check-formatted
mix compile --warnings-as-errors
mix test
mix docs --warnings-as-errors
```

Run `mix dialyzer` as well when changing typespecs or the public API.

Keep documentation in sync with behavior changes: `README.md`, `CHANGELOG.md` (under `## Unreleased`), `usage-rules.md` / `usage-rules/`, `docs/migrating-from-phoenix-datastar.md`, `docs/upgrading-to-1.0.md` (for breaking changes before `1.0.0`), and module `@moduledoc`/`@doc`. `test/dstar/shipped_docs_test.exs` checks the shipped Markdown files against the compiled library.

## Git history

This repository keeps a linear history. Pull requests are merged with **Rebase and merge** or squash — do not open pull requests containing merge commits.
