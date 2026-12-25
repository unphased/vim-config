#!/bin/sh
# e2e for rex-init.lua's loaded nav_back / nav_forward in a throwaway Rex session, killed afterwards.
set -eu
# The keys, as the server loaded them.
for want in 'cmd+[ nav_back_any' 'cmd+] nav_forward_any' 'ctrl+tab nav_back_any' 'ctrl+shift+tab nav_forward_any'; do
  rex keymap | awk -v k="${want% *}" -v a="${want#* }" '$1 == k { got = $2; exit } END { exit got != a }' ||
    { echo "FAIL key: $want"; exit 1; }
done
here=$(cd "$(dirname "$0")" && pwd)
sid=$(rex new nav-history-test --json | jq -r .session_id)
trap 'rex kill "$sid" >/dev/null 2>&1 || true' EXIT
out=$(rex do -s "$sid" "$here/test-rex-nav-history.lua" sid="$sid" 2>&1 | jq -r . 2>/dev/null) || true
printf '%s\n' "$out"
printf '%s\n' "$out" | tail -1 | grep -qx PASS

# As an app presses the key: rootshell keeps its own tab, so it is told which to show.
view() { rex api call -s "$sid" session.view; }
press() { # ACTION: run it from the focused pane (origin api: each call is a new client); prints "session window" of the queued session.select
  view | jq -c --arg s "$sid" --arg a "$1" '. as $v | {action: $a, origin: "api", session_id: $s,
    block_id: (.windows[] | select(.window_id == $v.active_window_id).focused_block_id)}' |
    rex api call client.action - | jq -r '.client_actions[] | select(.action == "session.select").args | "\(.session_id) \(.window_id)"'
}
for w in 2 3; do rex api call session.focus_window "$(view | jq -c --arg s "$sid" --argjson w "$w" '{session_id: $s, window_id: .windows[$w - 1].window_id}')" >/dev/null; done
want2=$(view | jq -r .windows[1].window_id) want3=$(view | jq -r .windows[2].window_id)
got=$(press nav_back_any); [ "$got" = "$sid $want2" ] || { echo "FAIL back selects tab 2: got '$got'"; exit 1; }
got=$(press nav_forward_any); [ "$got" = "$sid $want3" ] || { echo "FAIL forward selects tab 3: got '$got'"; exit 1; }
echo "ok   the app is told which tab to show"
