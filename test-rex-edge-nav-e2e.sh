#!/bin/sh
# e2e for rex-edge-nav.lua in a throwaway Rex session, killed afterwards.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
sid=$(rex new edge-nav-test --json | jq -r .session_id)
trap 'rex kill "$sid" >/dev/null 2>&1 || true' EXIT
out=$(rex do -s "$sid" "$here/test-rex-edge-nav-e2e.lua" sid="$sid" dir="$here" 2>&1 | jq -r . 2>/dev/null) || true
printf '%s\n' "$out"
printf '%s\n' "$out" | tail -1 | grep -qx PASS
