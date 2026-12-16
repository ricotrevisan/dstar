#!/usr/bin/env bash
# Builds the Hex package, checks that it ships what the docs promise and no
# build output, then compiles Dstar from the unpacked package.
set -euo pipefail

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
pkg=$tmp/dstar
mix hex.build --unpack --output "$pkg"

required=(
  mix.exs .formatter.exs README.md CHANGELOG.md LICENSE usage-rules.md
  docs/migrating-from-phoenix-datastar.md docs/stability.md
  docs/upgrading-to-1.0.md
)
mapfile -t tracked < <(git ls-files lib usage-rules)

status=0
for file in "${required[@]}" "${tracked[@]}"; do
  if [ ! -f "$pkg/$file" ]; then
    echo "::error::$file is missing from the Hex package"
    status=1
  fi
done
for dir in deps _build doc; do
  if [ -e "$pkg/$dir" ]; then
    echo "::error::$dir/ must not be in the Hex package"
    status=1
  fi
done
[ "$status" -eq 0 ] || exit 1

# The package has no mix.lock; use the repository's so the versions are the
# audited ones.
cp mix.lock "$pkg/"
cd "$pkg"
export MIX_ENV=prod
mix deps.get --only prod
mix compile --warnings-as-errors
