#!/usr/bin/env python3
"""Quickdash SSH attempts: incremental log reads, idle while tmux is detached.

log append -> in-memory lifecycle state -> newest three rows
                            ^
                only poll while attached
"""

import argparse
from datetime import datetime
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time

MAX_AGE = 900


class SSHLog:
    def __init__(self, path):
        self.path = Path(path)
        self.offset = 0
        self.signature = None
        self.anchor = b""
        self.prefix = b""
        self.live = {}

    def poll(self, now):
        self.live = {pid: row for pid, row in self.live.items() if now - row["started"] <= MAX_AGE}
        try:
            info = self.path.stat()
            signature = (info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns)
            if signature == self.signature:
                return  # No open/read or reparse for an unchanged log.
            with self.path.open("rb") as stream:
                info = os.fstat(stream.fileno())
                signature = (info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns)
                reset = (self.signature is None or signature[:2] != self.signature[:2]
                         or info.st_size < self.offset
                         or (info.st_size == self.offset and signature != self.signature))
                if self.offset and not reset:
                    # Best-effort copy-truncate detection if the file regrows.
                    # Matching samples can hide a rewrite; use rename-based rotation
                    # for reliable detection without rereading the whole log.
                    stream.seek(0)
                    reset = stream.read(len(self.prefix)) != self.prefix
                    stream.seek(self.offset - len(self.anchor))
                    reset = reset or stream.read(len(self.anchor)) != self.anchor
                if reset:
                    self.offset = 0
                    self.live.clear()
                stream.seek(self.offset)
                remaining = info.st_size - self.offset
                while remaining > 0:
                    raw = stream.readline(remaining)
                    if not raw or not raw.endswith(b"\n"):
                        break  # Retry a partial final record after the next append.
                    remaining -= len(raw)
                    self.offset += len(raw)
                    self.consume(raw.decode("utf-8", errors="replace"), now)
                stream.seek(0)
                self.prefix = stream.read(min(64, self.offset))
                stream.seek(max(0, self.offset - 64))
                self.anchor = stream.read(min(64, self.offset))
                self.signature = signature
        except FileNotFoundError:
            pass  # Rotation can briefly remove the path; keep state until it returns.

    def consume(self, line, now):
        # One historical producer emitted literal backslash-t separators.
        stamp, *parts = line.rstrip("\n").replace(r"\t", "\t").split("\t")
        fields = dict(part.split("=", 1) for part in parts if "=" in part)
        kind = fields.get("type")
        if kind not in ("ssh_connect", "ssh_request", "ssh_disconnect"):
            return
        pid = fields.get("ssh_pid")
        if not pid:
            match = re.search(r"ssh\[(\d+)\]", fields.get("process_chain", ""))
            pid = match.group(1) if match else None
        if not pid and kind == "ssh_connect":
            pid = f"line-{self.offset}"
        if not pid:
            return
        metadata = {key: fields[key] for key in ("user", "host", "alias", "cwd", "process_chain", "targets")
                    if fields.get(key)}
        if kind == "ssh_disconnect":
            self.live.pop(pid, None)
        elif kind == "ssh_connect":
            try:
                timestamp = datetime.fromisoformat(stamp.replace("Z", "+00:00"))
                if timestamp.tzinfo is None:
                    return
                started = timestamp.timestamp()
            except ValueError:
                return
            if now - started > MAX_AGE:
                return
            self.live.pop(pid, None)  # A reused PID is a new connection, not enrichment.
            self.live[pid] = {**metadata, "ssh_pid": pid, "started": started}
        elif pid in self.live:
            self.live[pid].update(metadata)


def terminal_state(last_attached=True):
    """Keep the last attachment state if tmux temporarily cannot answer."""
    width = shutil.get_terminal_size((80, 24)).columns
    pane = os.environ.get("TMUX_PANE")
    if pane:
        try:
            result = subprocess.run(
                ["tmux", "display-message", "-p", "-t", pane, "#{session_attached} #{pane_width}"],
                capture_output=True, text=True, timeout=1, check=True,
            )
            attached, width = map(int, result.stdout.split())
            return attached > 0, max(1, width)
        except (OSError, ValueError, subprocess.SubprocessError):
            return last_attached, width
    return True, width


def clip(text, width):
    if width <= 0:
        return ""
    if len(text) <= width:
        return text
    return text[:width] if width < 3 else text[:width - 2] + ".."


def shorten_home(path):
    home = str(Path.home())
    return "~" + path[len(home):] if path == home or path.startswith(home + "/") else path


def render_origin(chain):
    chain = re.sub(r"^ssh\[\d+\]\s*<-\s*", "", chain)
    nodes = re.split(r"\s*<-\s*", chain)
    for index, node in enumerate(nodes):
        match = re.fullmatch(r"(bash|sh|zsh)\[(\d+)\]", node)
        if not match:
            continue
        kind, pid = match.groups()
        try:
            result = subprocess.run(
                ["ps", "-ww", "-o", "command=", "-p", pid],
                capture_output=True, text=True, timeout=1, check=True,
            )
            for arg in result.stdout.split()[1:]:
                arg = arg.replace('"', "")
                if arg.endswith((".sh", ".bash", ".zsh")) or arg.startswith("/"):
                    nodes[index] = f"{kind}[{pid}:{Path(arg).name}]"
                    break
        except (OSError, subprocess.SubprocessError):
            pass
    return " <- ".join(nodes) if chain else "-"


def render(log, now, width, clear=False):
    colour = sys.stdout.isatty() and os.environ.get("SSH_ACTIVE_NO_COLOR") != "1"
    bright, normal, dim, reset = ("\033[1;36m", "\033[36m", "\033[2;36m", "\033[0m") if colour else ("",) * 4
    lines = []
    rows = list(reversed(log.live.values()))
    if not rows:
        lines.append(f"{dim}SSH attempts  -  clear{reset}")
    else:
        lines.append(f"{bright}SSH attempts  -  {len(rows)} active{reset}")
        lines.append(f"{dim}AGE  {'PEER':22} {'PID':5} {'CWD':32} ORIGIN{reset}")
    shown = 2 if len(rows) > 3 else 3
    for row in rows[:shown]:
        age = max(0, int(now - row["started"]))
        peer = row.get("alias") or row.get("host")
        if not peer:
            peer = re.sub(r":[0-9]+$", "", row.get("targets", "-").split(",")[0])
        if row.get("user"):
            peer = row["user"] + "@" + peer
        cwd = clip(shorten_home(row.get("cwd") or "-"), 32)
        origin = ""
        if width > 68:
            chain = row.get("process_chain", "")
            if row.get("_origin_chain") != chain:
                row["_origin_chain"] = chain
                row["_origin"] = render_origin(chain)
            origin = clip(row["_origin"], width - 68)
        shade = bright if age < 10 else normal if age < 20 else dim
        lines.append(f"{shade}{age:3}s  {clip(peer, 22):22} {clip(row['ssh_pid'], 5):5} {cwd:32} {origin}{reset}")
    if len(rows) > 3:
        lines.append(f"{dim}... {len(rows) - shown} more active{reset}")
    print(("\033[H\033[2J" if clear else "") + "\n".join(lines), flush=True)


def watch(log, once=False):
    attached = True
    while True:
        attached, width = terminal_state(attached)
        if attached or once:
            now = time.time()
            log.poll(now)
            render(log, now, width, clear=sys.stdout.isatty() and not once)
        if once:
            return
        time.sleep(1)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--once", action="store_true")
    state = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state")
    parser.add_argument("log", nargs="?", type=Path, default=state / "quickdash/ssh-connections.tsv")
    args = parser.parse_args()
    if not args.log.exists():
        args.log.parent.mkdir(parents=True, exist_ok=True)
        args.log.touch(exist_ok=True)
    try:
        watch(SSHLog(args.log), once=args.once or os.environ.get("SSH_ACTIVE_ONCE") == "1")
    except (KeyboardInterrupt, BrokenPipeError):
        pass


if __name__ == "__main__":
    main()
