#!/bin/sh
# rex-do-with-init.sh TEST.lua [rex do args]: run TEST with rex-init.lua's
# helpers in H. Joined into one script because rootplex's Lua can't load files.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
t=$1; shift
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
{ echo 'local H = (function()'; cat "$here/rex-init.lua"; echo; echo 'end)()'; cat "$t"; } >"$tmp/t.lua"
rex do "$tmp/t.lua" "$@"
