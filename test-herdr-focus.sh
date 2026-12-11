#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

cat >"$tmp/herdr" <<'MOCK'
#!/bin/sh
printf '%s\n' "$*" >>"$HERDR_TEST_ARGS"
case "$*" in
  'pane current --current')
    printf '{"result":{"pane":{"pane_id":"w-parent:p1","tab_id":"%s","workspace_id":"%s"}}}\n' \
      "${HERDR_TEST_TAB:-w-parent:t2}" "$HERDR_TEST_WORKSPACE"
    ;;
  'pane edges --pane w-parent:p1')
    printf '%s\n' '{"result":{"edges":{"up":true,"down":true,"left":false,"right":false}}}'
    ;;
  'tab list --workspace w-parent')
    printf '%s\n' '{"result":{"tabs":[{"tab_id":"w-parent:t1","number":1},{"tab_id":"w-parent:t2","number":2},{"tab_id":"w-parent:t3","number":3}]}}'
    ;;
  'tab list --workspace w-child-a')
    printf '%s\n' '{"result":{"tabs":[{"tab_id":"w-child-a:t1","number":1},{"tab_id":"w-child-a:t2","number":2}]}}'
    ;;
  'tab list --workspace w-child-b')
    printf '%s\n' '{"result":{"tabs":[{"tab_id":"w-child-b:t1","number":1}]}}'
    ;;
  'tab list --workspace w-other')
    printf '%s\n' '{"result":{"tabs":[{"tab_id":"w-other:t1","number":1}]}}'
    ;;
  'tab list --workspace w-final')
    printf '%s\n' '{"result":{"tabs":[{"tab_id":"w-final:t1","number":1}]}}'
    ;;
  'workspace list')
    printf '%s\n' '{"result":{"workspaces":[
      {"workspace_id":"w-parent","number":2,"worktree":{"repo_key":"/repo/.git","is_linked_worktree":false}},
      {"workspace_id":"w-other","number":3},
      {"workspace_id":"w-child-a","number":7,"worktree":{"repo_key":"/repo/.git","is_linked_worktree":true}},
      {"workspace_id":"w-child-b","number":9,"worktree":{"repo_key":"/repo/.git","is_linked_worktree":true}},
      {"workspace_id":"w-final","number":10}
    ]}}'
    ;;
  'tab focus '*|'pane focus '*|'workspace focus '*)
    printf '%s\n' "$*" >>"$HERDR_TEST_FOCUS"
    ;;
  *)
    printf 'unexpected herdr command: %s\n' "$*" >&2
    exit 1
    ;;
esac
MOCK
chmod +x "$tmp/herdr"

run_focus() {
  : >"$tmp/args"
  : >"$tmp/focus"
  HERDR_TEST_ARGS="$tmp/args" \
  HERDR_TEST_FOCUS="$tmp/focus" \
  HERDR_TEST_WORKSPACE="${2:-w-parent}" \
  HERDR_TEST_TAB="${3:-w-parent:t2}" \
  HERDR_FOCUS_LOCK="$tmp/focus-lock" \
  HERDR_FOCUS_TRACE_FILE="$tmp/disabled-trace.log" \
  PATH="$tmp:$PATH" \
    "$root/herdr-focus.sh" "$1" || return
  cat "$tmp/focus"
}

[ "$(run_focus previous-tab w-parent w-parent:t2)" = 'tab focus w-parent:t1' ] || fail 'previous-tab should focus the adjacent lower-numbered tab'
[ "$(run_focus next-tab w-parent w-parent:t2)" = 'tab focus w-parent:t3' ] || fail 'next-tab should focus the adjacent higher-numbered tab'
[ "$(run_focus previous-tab w-child-a w-child-a:t1)" = 'tab focus w-parent:t3' ] || fail 'previous-tab should cross up to the previous workspace last tab'
[ "$(run_focus next-tab w-parent w-parent:t3)" = 'tab focus w-child-a:t1' ] || fail 'next-tab should cross down to the next workspace first tab'
[ "$(run_focus next-tab w-child-a w-child-a:t2)" = 'tab focus w-child-b:t1' ] || fail 'tab navigation should respect grouped workspace ordering'
result=$(run_focus previous-tab w-parent w-parent:t1) || fail 'the global beginning must be a successful no-op'
[ -z "$result" ] || fail 'previous-tab should not wrap at the global beginning'
result=$(run_focus next-tab w-final w-final:t1) || fail 'the global end must be a successful no-op'
[ -z "$result" ] || fail 'next-tab should not wrap at the global end'
! grep -q 'pane edges' "$tmp/args" || fail 'linear tab navigation must not inspect pane edges'

[ "$(run_focus left)" = 'pane focus --pane w-parent:p1 --direction left' ] || fail 'left inside a tab should focus the adjacent pane'
[ "$(run_focus right)" = 'pane focus --pane w-parent:p1 --direction right' ] || fail 'right inside a tab should focus the adjacent pane'
[ "$(run_focus down)" = 'workspace focus w-child-a' ] || fail 'down from parent should enter its first child'
! grep -q 'workspace report-metadata' "$tmp/args" || fail 'directional navigation must not touch toggle metadata'
[ -z "$(run_focus up)" ] || fail 'up from parent should remain at the boundary'
[ "$(run_focus up w-child-a)" = 'workspace focus w-parent' ] || fail 'up from a child should return to the parent'
[ "$(run_focus down w-child-b)" = 'workspace focus w-other' ] || fail 'down from the last child should leave the project group'

# Ctrl-Tab moved to pane-navigator's recency tracker (see its recency.rs tests).
# The old shell metadata-token toggle must not be resurrected here.
status=0
run_focus toggle >"$tmp/output" 2>"$tmp/error" || status=$?
[ "$status" -eq 2 ] || fail 'the retired toggle command should be rejected as usage error'
[ ! -s "$tmp/args" ] || fail 'a retired command must not call Herdr'
grep -q 'usage:' "$tmp/error" || fail 'invalid navigation should explain supported commands'

printf 'PASS: Herdr workspace/tab navigation\n'
