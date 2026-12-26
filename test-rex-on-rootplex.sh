#!/bin/bash
# test-rex-on-rootplex.sh ROOTPLEX_BIN: load rex-init.lua in a throwaway rootplex
# server (own home, socket and state) and run the Rex e2e tests against it.
set -eu
bin=$1
here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d /tmp/rpt.XXXXXX) # short: a Unix socket path is at most ~100 bytes
unset "${!REX_@}" "${!ROOTPLEX_@}" XDG_STATE_HOME XDG_CONFIG_HOME
mkdir "$t/home"
export HOME="$t/home" REX_SERVER="unix://$t/s"
"$bin" server run --listen "$t/s" --state-dir "$t/state" --config "$here/rex-init.lua" >"$t/log" 2>&1 &
pid=$!
trap 'kill $pid 2>/dev/null || true; wait $pid 2>/dev/null || true; rm -rf "$t"' EXIT
for _ in $(seq 50); do [ -S "$t/s" ] && break; sleep .1; done
[ -S "$t/s" ] || { cat "$t/log"; exit 1; }
[ "$(rex whoami --json | jq .pid)" = "$pid" ] || { echo "not talking to the test server"; exit 1; }
for e in edge-nav-e2e pane-yank pane-resize nav-history split-cwd send-key; do "$here/test-rex-$e.sh"; done
