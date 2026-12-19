#!/bin/sh
# e2e for rex-pane-yank.lua in a throwaway Rex session, killed afterwards.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
sid=$(rex new pane-yank-test --json | jq -r .session_id)
trap 'rex kill "$sid" >/dev/null 2>&1 || true' EXIT
out=$(rex do -s "$sid" "$here/test-rex-pane-yank.lua" sid="$sid" 2>&1) || true
printf '%s\n' "$out"
printf '%s\n' "$out" | tail -1 | grep -qx PASS
