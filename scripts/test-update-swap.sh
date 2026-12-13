#!/bin/bash
set -euo pipefail
helper="${1:?Pass the path to StatJackSwap}"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
target="$scratch/StatJack.app"
stage="$(mktemp -d "$scratch/.StatJack.update.XXXXXXXX")/StatJack.app"
stale="$scratch/.StatJack.previous.\$.app"
mkdir "$target" "$stage" "$stale"
echo old > "$target/version"
echo new > "$stage/version"
echo untouched > "$stale/version"
"$helper" "$target" "$stage"
test "$(cat "$target/version")" = new
test "$(cat "$stage/version")" = old
"$helper" "$target" "$stage"
test "$(cat "$target/version")" = old
test "$(cat "$stage/version")" = new
if "$helper" "$target" "$scratch/.StatJack.update.missing/StatJack.app"; then exit 1; fi
test "$(cat "$target/version")" = old
test "$(cat "$stale/version")" = untouched
echo "Swap, rollback and missing-stage checks passed."
