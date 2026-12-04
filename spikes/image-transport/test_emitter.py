#!/usr/bin/env python3
"""Exercise the replay producer without Ghostty, Herdr, or a renderer build."""
import base64
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

EMITTER = Path(__file__).with_name("emitter.py")
UPLOAD = b"\x1b_Ga=t,f=24,s=1,v=1,i=424242,q=2;" + base64.b64encode(b"\xff\0\0") + b"\x1b\\"


class EmitterTests(unittest.TestCase):
    def run_emitter(self, commands):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "image.kitty"
            source.write_bytes(UPLOAD)
            events = root / "events.jsonl"
            result = subprocess.run(
                [sys.executable, str(EMITTER), str(source), "--events", str(events)],
                input=commands.encode(), capture_output=True, timeout=5,
            )
            records = [json.loads(line) for line in events.read_text().splitlines()]
            return result, records

    def test_placements_hide_and_text_never_repeat_the_upload(self):
        result, events = self.run_emitter("place 30 10 2 3\ntext\nhide\nplace 20 8 0 2\nquit\n")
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
        result, events = self.run_emitter("reupload\nquit\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.count(UPLOAD), 2)
        self.assertEqual([event["action"] for event in events], ["upload", "reupload", "quit"])

    def test_bad_placement_is_rejected_without_protocol_injection(self):
        result, events = self.run_emitter("place 0 2 0 0\n")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn(b"a=p,", result.stdout)
        self.assertEqual(events[-1]["action"], "cleanup")
        self.assertIn(b"a=d,d=I,", result.stdout)

    def test_eof_frees_only_the_owned_image(self):
        result, events = self.run_emitter("")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(events[-1]["action"], "cleanup")
        self.assertTrue(result.stdout.endswith(b"a=d,d=I,i=424242,q=2\x1b\\"))


if __name__ == "__main__":
    unittest.main()
