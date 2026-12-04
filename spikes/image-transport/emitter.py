#!/usr/bin/env python3
"""Replay one pre-encoded image, then accept metadata-only actions on stdin.

Use only in an owned test terminal. Events acknowledge producer writes, not
terminal parsing or display completion. No terminal response queries are sent.
"""
import argparse
import base64
import json
from pathlib import Path
import re
import signal
import sys
import termios
import time

IMAGE_ID = 424242


def command(fields):
    return b"\x1b_G" + fields.encode("ascii") + b"\x1b\\"


def validate_stream(stream):
    """Accept only one conforming direct upload of our reserved image and placements."""
    pattern = rb"\x1b_G([^;\x1b]+)(?:;([^\x1b]*))?\x1b\\"
    cursor_only = rb"(?:\x1b7|\x1b8|\x1b\[[0-9]+;[0-9]+H)*"
    uploads, pending, end, payload_bytes = 0, False, 0, 0
    for packet in re.finditer(pattern, stream):
        if re.fullmatch(cursor_only, stream[end:packet.start()]) is None:
            raise ValueError("fixture contains unsupported terminal controls")
        end = packet.end()
        pairs = packet[1].decode("ascii").split(",")
        fields = dict(pair.split("=", 1) for pair in pairs)
        if len(fields) != len(pairs):
            raise ValueError("duplicate fixture header key")
        if "i" in fields and fields["i"] != str(IMAGE_ID):
            raise ValueError(f"fixture must use reserved image ID {IMAGE_ID}")
        action = fields.get("a")
        payload = packet[2] or b""
        if action in ("t", "T"):
            if uploads or pending or fields.get("i") != str(IMAGE_ID) or fields.get("t", "d") != "d":
                raise ValueError("fixture must contain one direct upload of the reserved image")
            uploads += 1
        elif pending and action is None and "m" in fields and set(fields) <= {"i", "m", "q"}:
            pass
        elif action == "p" and uploads == 1 and not pending and fields.get("i") == str(IMAGE_ID):
            if payload:
                raise ValueError("fixture placement must not carry pixels")
            continue
        else:
            raise ValueError("fixture contains unsupported image commands")
        if packet[2] is None or fields.get("m", "0") not in ("0", "1") or len(payload) > 4096:
            raise ValueError("invalid fixture upload chunk")
        payload_bytes += len(base64.b64decode(payload, validate=True))
        pending = fields.get("m", "0") == "1"
    if uploads != 1 or pending or payload_bytes == 0 or re.fullmatch(cursor_only, stream[end:]) is None:
        raise ValueError("fixture requires one complete reserved-ID upload")


def terminate(signum, _frame):
    raise SystemExit(128 + signum)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stream", type=Path, help="trusted, pre-encoded Kitty upload/placement stream")
    parser.add_argument("--events", required=True, type=Path, help="private JSONL write-completion log")
    args = parser.parse_args()
    with args.stream.open("rb") as source:
        stream = source.read(128 * 1024 * 1024 + 1)
    if len(stream) > 128 * 1024 * 1024:
        parser.error("test stream exceeds 128 MiB")
    validate_stream(stream)
    signal.signal(signal.SIGTERM, terminate)
    old_tty = termios.tcgetattr(0) if sys.stdin.isatty() else None
    output_end = 0
    cleanup_action = "cleanup"
    with args.events.open("x", encoding="utf-8") as events:
        def emit(action, data):
            nonlocal output_end
            sys.stdout.buffer.write(data)
            sys.stdout.buffer.flush()
            output_end += len(data)
            events.write(json.dumps(dict(action=action, output_end=output_end,
                                         bytes_written=len(data), wall_ns=time.time_ns(),
                                         monotonic_ns=time.monotonic_ns())) + "\n")
            events.flush()

        try:
            if old_tty is not None:
                quiet = termios.tcgetattr(0)
                quiet[3] &= ~termios.ECHO
                termios.tcsetattr(0, termios.TCSANOW, quiet)
            emit("upload", stream)
            for line in sys.stdin:
                parts = line.split()
                if not parts:
                    continue
                action = parts[0]
                if action == "place" and len(parts) == 5:
                    width, height, x, y = map(int, parts[1:])
                    if not (1 <= width <= 65535 and 1 <= height <= 65535
                            and 0 <= x <= 65534 and 0 <= y <= 65534):
                        raise ValueError("invalid placement bounds")
                    emit(action, b"\x1b7" + f"\x1b[{y + 1};{x + 1}H".encode()
                         + command(f"a=p,i={IMAGE_ID},p=1,q=2,C=1,c={width},r={height}") + b"\x1b8")
                elif action == "hide" and len(parts) == 1:
                    emit(action, command(f"a=d,d=i,i={IMAGE_ID},q=2"))
                elif action == "text" and len(parts) == 1:
                    emit(action, b"\x1b7\x1b[1;1HImage transport spike: metadata/text redraw\x1b8")
                elif action == "reupload" and len(parts) == 1:
                    emit(action, stream)
                elif action == "quit" and len(parts) == 1:
                    cleanup_action = "quit"
                    break
                else:
                    raise ValueError(f"unknown or malformed action: {action}")
        finally:
            # Restore input before any best-effort output: a blocked stdout must
            # not keep tty echo disabled while cleanup waits for its consumer.
            try:
                if old_tty is not None:
                    termios.tcsetattr(0, termios.TCSANOW, old_tty)
            finally:
                emit(cleanup_action, command(f"a=d,d=I,i={IMAGE_ID},q=2"))


if __name__ == "__main__":
    main()
