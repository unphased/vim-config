#!/usr/bin/env python3
"""e2e: Alt+Left/Right in the real zshrc move by word and stay in vi insert mode,
both as real Alt+arrows and as rootshell's esc+b / esc+f."""
import os, pty, select, sys, time

def drain(fd, secs):
    out, end = b"", time.time() + secs
    while (left := end - time.time()) > 0:
        if select.select([fd], [], [], left)[0]:
            try: out += os.read(fd, 65536)
            except OSError: break
    return out

pid, fd = pty.fork()
if pid == 0:
    os.environ["TERM"] = "xterm-256color"
    os.execvp("zsh", ["zsh", "-i"])
drain(fd, 5)
bad = 0
for name, left, right in (("alt+arrows", b"\x1b[1;3D", b"\x1b[1;3C"), ("esc+b/f", b"\x1bb", b"\x1bf")):
    # Left twice, right once, then type: normal mode would not insert the X.
    # The leading space keeps it out of history.
    os.write(fd, b" print -r -- got:aa bb cc"); drain(fd, .5)
    for key in (left, left, right, b"X"):
        os.write(fd, key); drain(fd, .6)
    os.write(fd, b"\r"); out = drain(fd, 1.5)
    ok = b"got:aa bb Xcc\r\n" in out
    print(name, "PASS" if ok else "FAIL %r" % out[:300]); bad |= not ok
os.write(fd, b"\x03exit\r"); drain(fd, .5)
sys.exit(bad)
