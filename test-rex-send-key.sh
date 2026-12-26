#!/bin/sh
# e2e for rex-init.lua's send_key helper in a throwaway Rex session, killed afterwards.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
sid=$(rex new send-key-test --json | jq -r .session_id)
trap 'rex kill "$sid" >/dev/null 2>&1 || true' EXIT
out=$("$here/rex-do-with-init.sh" "$here/test-rex-send-key.lua" -s "$sid" sid="$sid" 2>&1) || true
b=$(printf '%s\n' "$out" | sed -n 's/^block //p')
[ -n "$b" ] || { printf '%s\nFAIL\n' "$out"; exit 1; }
got=$(rex capture -s "$sid" -b "$b" | grep ready)
want='ready^[[1;3D|^[[1;3C|^[[H|^[[F|^W|^[.|^[l|^[[21;3~|^[[21;4~|'
[ "$got" = "$want" ] || { printf 'FAIL\n got %s\nwant %s\n' "$got" "$want"; exit 1; }
echo PASS
