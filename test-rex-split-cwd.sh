#!/bin/sh
# e2e for rex-init.lua's split helper in a throwaway Rex session, killed afterwards.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
sid=$(rex new split-cwd-test --json | jq -r .session_id)
trap 'rex kill "$sid" >/dev/null 2>&1 || true' EXIT
out=$("$here/rex-do-with-init.sh" "$here/test-rex-split-cwd.lua" -s "$sid" sid="$sid" 2>&1) || true
printf '%s\n' "$out"
printf '%s\n' "$out" | tail -1 | grep -qx PASS
