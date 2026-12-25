#!/bin/sh
# e2e for rex-init.lua's pane-resize helper in a throwaway Rex session, killed afterwards.
# "-k" also checks the keys the running server has loaded.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
if [ "${1-}" = -k ]; then
  # The app's own pane.resize comes first, the server's version behind it.
  for k in h j k l; do for m in alt cmd; do
    got=$(rex keymap | awk -v k="$m+$k" '$1 == k { printf "%s ", $2 }')
    [ "$got" = "pane.resize pane_resize " ] || { echo "FAIL key: $m+$k: $got"; exit 1; }
  done; done
  echo "ok   keys"
fi
sid=$(rex new pane-resize-test --json | jq -r .session_id)
trap 'rex kill "$sid" >/dev/null 2>&1 || true' EXIT
out=$("$here/rex-do-with-init.sh" "$here/test-rex-pane-resize.lua" -s "$sid" sid="$sid" 2>&1) || true
printf '%s\n' "$out"
printf '%s\n' "$out" | tail -1 | grep -qx PASS
