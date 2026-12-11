#!/bin/sh
# Keep existing Quickdash launch commands working; the reader keeps state in memory.
exec python3 "$(dirname "$0")/ghostty-quickdash-ssh-active.py" "$@"
