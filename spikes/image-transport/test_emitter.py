#!/usr/bin/env python3
"""Exercise the replay producer without Ghostty, Herdr, or a renderer build."""
import base64
import json
import os
from pathlib import Path
import pty
import select
import subprocess
import sys
import tempfile
import termios
import time
import unittest

EMITTER = Path(__file__).with_name("emitter.py")
UPLOAD = b"\x1b_Ga=t,f=24,s=1,v=1,i=424242,q=2;" + base64.b64encode(b"\xff\0\0") + b"\x1b\\"


class EmitterTests(unittest.TestCase):
    def run_emitter(self, commands, stream=UPLOAD):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "image.kitty"
            source.write_bytes(stream)
            events = root / "events.jsonl"
            result = subprocess.run(
                [sys.executable, str(EMITTER), str(source), "--events", str(events)],
                input=commands.encode(), capture_output=True, timeout=5,
            )
            records = [json.loads(line) for line in events.read_text().splitlines()] if events.exists() else []
            return result, records, events.exists()

    def test_placements_hide_and_text_never_repeat_the_upload(self):
        result, events, _ = self.run_emitter("place 30 10 2 3\ntext\nhide\nplace 20 8 0 2\nquit\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.count(UPLOAD), 1)
        self.assertEqual(result.stdout.count(b"a=p,"), 2)
        self.assertIn(b"a=d,d=i,", result.stdout)
        self.assertIn(b"a=d,d=I,", result.stdout)
        self.assertEqual([event["action"] for event in events],
                         ["upload", "place", "text", "hide", "place", "quit"])
        self.assertEqual(events[-1]["output_end"], len(result.stdout))
        self.assertTrue(all(a["output_end"] <= b["output_end"] for a, b in zip(events, events[1:])))

    def test_explicit_reupload_is_a_positive_control(self):
        result, events, _ = self.run_emitter("reupload\nquit\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.count(UPLOAD), 2)
        self.assertEqual([event["action"] for event in events], ["upload", "reupload", "quit"])

    def test_bad_placement_is_rejected_without_protocol_injection(self):
        result, events, _ = self.run_emitter("place 0 2 0 0\n")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn(b"a=p,", result.stdout)
        self.assertEqual(events[-1]["action"], "cleanup")
        self.assertIn(b"a=d,d=I,", result.stdout)

    def test_unowned_or_unsupported_fixture_emits_nothing(self):
        for stream in (UPLOAD.replace(b"424242", b"17"), UPLOAD + UPLOAD,
                       UPLOAD + b"\x1b_Ga=d,d=A\x1b\\", b"", UPLOAD[:-1],
                       UPLOAD.replace(b"q=2", b"q=2,t=f"),
                       b"\x1b_Ga=t,i=424242\x1b\\", b"\x1b_Ga=t,i=424242;\x1b\\"):
            with self.subTest(stream=stream):
                result, events, created = self.run_emitter("", stream)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, b"")
                self.assertEqual(events, [])
                self.assertFalse(created)

    def test_sigterm_frees_image_and_restores_tty_echo(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source, events = root / "image.kitty", root / "events.jsonl"
            source.write_bytes(UPLOAD)
            master, slave = pty.openpty()
            original = termios.tcgetattr(slave)
            child = subprocess.Popen([sys.executable, str(EMITTER), str(source), "--events", str(events)],
                                     stdin=slave, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            try:
                deadline = time.monotonic() + 3
                while time.monotonic() < deadline:
                    if events.exists() and events.read_text().endswith("\n"):
                        break
                    time.sleep(.01)
                else:
                    self.fail("producer did not become ready")
                self.assertFalse(termios.tcgetattr(slave)[3] & termios.ECHO)
                child.terminate()
                stdout, stderr = child.communicate(timeout=3)
                self.assertEqual(child.returncode, 143, stderr)
                self.assertTrue(stdout.endswith(b"a=d,d=I,i=424242,q=2\x1b\\"))
                self.assertEqual(termios.tcgetattr(slave), original)
            finally:
                if child.poll() is None:
                    child.kill()
                    child.communicate()
                os.close(slave)
                os.close(master)

    def test_sigterm_restores_echo_even_when_stdout_is_blocked(self):
        first = b"\x1b_Ga=t,f=24,s=524288,v=1,i=424242,q=2,m=1;"
        chunk = b"A" * 4096 + b"\x1b\\"
        stream = first + chunk + (b"\x1b_Gm=1;" + chunk) * 510 + b"\x1b_Gm=0;" + chunk
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source, events = root / "image.kitty", root / "events.jsonl"
            source.write_bytes(stream)
            master, slave = pty.openpty()
            original = termios.tcgetattr(slave)
            child = subprocess.Popen([sys.executable, str(EMITTER), str(source), "--events", str(events)],
                                     stdin=slave, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            try:
                deadline = time.monotonic() + 3
                while time.monotonic() < deadline:
                    if not termios.tcgetattr(slave)[3] & termios.ECHO:
                        break
                    time.sleep(.01)
                self.assertFalse(termios.tcgetattr(slave)[3] & termios.ECHO)
                self.assertTrue(select.select([child.stdout], [], [], 1)[0])
                time.sleep(.05)  # Let the write fill the pipe; do not drain it yet.
                self.assertEqual(events.read_text(), "")
                child.terminate()
                deadline = time.monotonic() + 3
                while time.monotonic() < deadline and termios.tcgetattr(slave) != original:
                    time.sleep(.01)
                self.assertEqual(termios.tcgetattr(slave), original)
                _, stderr = child.communicate(timeout=3)  # Now let output cleanup finish.
                self.assertEqual(child.returncode, 143, stderr)
            finally:
                if child.poll() is None:
                    child.kill()
                    child.communicate()
                os.close(slave)
                os.close(master)

    def test_eof_frees_only_the_owned_image(self):
        result, events, _ = self.run_emitter("")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(events[-1]["action"], "cleanup")
        self.assertTrue(result.stdout.endswith(b"a=d,d=I,i=424242,q=2\x1b\\"))


if __name__ == "__main__":
    unittest.main()
