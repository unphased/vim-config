#!/bin/sh
# e2e for rex-init.lua's loaded nav_back / nav_forward in a throwaway Rex session, killed afterwards.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
sid=$(rex new nav-history-test --json | jq -r .session_id)
trap 'rex kill "$sid" >/dev/null 2>&1 || true' EXIT
out=$(rex do -s "$sid" "$here/test-rex-nav-history.lua" sid="$sid" 2>&1 | jq -r . 2>/dev/null) || true
printf '%s\n' "$out"
printf '%s\n' "$out" | tail -1 | grep -qx PASS
