#!/usr/bin/env python3
"""Incremental SSH panel and its existing shell entry point."""

from datetime import datetime, timezone
import importlib.util
import io
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parent
SPEC = importlib.util.spec_from_file_location("ssh_active", ROOT / "ghostty-quickdash-ssh-active.py")
panel = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(panel)
NOW = 1_800_000_000


def event(kind="connect", pid="42", age=0, **fields):
    stamp = datetime.fromtimestamp(NOW - age, timezone.utc).isoformat()
    fields = {"type": "ssh_" + kind, "ssh_pid": pid, **fields}
    return stamp + "\t" + "\t".join(f"{key}={value}" for key, value in fields.items()) + "\n"


class LogTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.path = Path(self.temp.name) / "ssh.tsv"
        self.path.touch()
        self.log = panel.SSHLog(self.path)

    def append(self, text):
        with self.path.open("a") as stream:
            stream.write(text)

    def poll(self, now=NOW):
        self.log.poll(now)
        return list(self.log.live.values())

    def test_lifecycle_request_enrichment_and_literal_tabs(self):
        self.append(event("request", pid="99", host="not-live"))
        self.append(event(host="host", process_chain="ssh[42] <- zsh[7]").replace("\t", r"\t"))
        self.append(event("request", user="slu", alias="work"))
        rows = self.poll()
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["host"], "host")
        self.assertEqual(rows[0]["alias"], "work")
        self.assertEqual(rows[0]["user"], "slu")
        self.append(event("disconnect"))
        self.assertEqual(self.poll(), [])

    def test_unchanged_log_is_not_reopened_and_append_keeps_offset(self):
        self.append(event(host="first"))
        self.poll()
        offset = self.log.offset
        with patch.object(Path, "open", side_effect=AssertionError("reread unchanged log")):
            self.assertEqual(len(self.poll()), 1)
        self.append(event(pid="43", host="second"))
        self.poll()
        self.assertGreater(self.log.offset, offset)
        self.assertEqual(list(self.log.live), ["42", "43"])

    def test_expiry_even_without_new_data_and_no_orphan_requests(self):
        self.append(event(age=900, host="edge"))
        self.append(event(pid="43", age=901, host="old"))
        self.assertEqual(len(self.poll()), 1)
        self.assertEqual(self.poll(NOW + 1), [])
        self.append(event("request", host="must-not-resurrect"))
        self.assertEqual(self.poll(NOW + 1), [])

    def test_partial_record_waits_for_newline(self):
        record = event(host="partial")
        self.append(record[:-1])
        self.assertEqual(self.poll(), [])
        self.assertEqual(self.log.offset, 0)
        self.append("\n")
        self.assertEqual(self.poll()[0]["host"], "partial")

    def test_rotation_missing_path_and_truncation(self):
        self.append(event(host="before"))
        self.poll()
        self.path.rename(self.path.with_suffix(".old"))
        self.assertEqual(len(self.poll()), 1)
        self.path.write_text(event(pid="43", host="rotated"))
        self.assertEqual([row["host"] for row in self.poll()], ["rotated"])
        self.path.write_text(event(pid="44", host="x"))
        self.assertEqual([row["host"] for row in self.poll()], ["x"])
        self.path.write_text(event(pid="45", host="rewritten-and-larger-than-before"))
        self.assertEqual([row["host"] for row in self.poll()], ["rewritten-and-larger-than-before"])

    def test_reused_pid_resets_metadata_and_missing_pid_uses_chain(self):
        self.append(event(host="old", user="old-user"))
        self.poll()
        self.append(event(host="new"))
        self.append(event(pid="", process_chain="ssh[43] <- zsh[7]", host="chain"))
        rows = self.poll()
        self.assertNotIn("user", rows[0])
        self.assertEqual(list(self.log.live), ["42", "43"])

    def test_bad_timestamps_and_non_events_are_ignored(self):
        self.append("broken\ttype=ssh_connect\tssh_pid=42\n")
        self.append(event("other"))
        self.assertEqual(self.poll(), [])

    def test_once_wrapper_output_and_overflow(self):
        age = NOW - int(datetime.now(timezone.utc).timestamp())
        for pid in range(4):
            self.append(event(pid=str(pid), age=age, host=f"host{pid}", cwd=str(Path.home() / "work")))
        result = subprocess.run(
            ["sh", str(ROOT / "ghostty-quickdash-ssh-active.sh"), "--once", str(self.path)],
            env={**os.environ, "SSH_ACTIVE_NO_COLOR": "1"},
            capture_output=True, text=True, timeout=5,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("4 active", result.stdout)
        self.assertIn("host3", result.stdout)
        self.assertIn("~/work", result.stdout)
        self.assertIn("2 more active", result.stdout)
        self.assertNotIn("\x1b", result.stdout)


class AttachmentTests(unittest.TestCase):
    def test_tmux_reports_attachment_and_width_in_one_query(self):
        with patch.dict(os.environ, {"TMUX_PANE": "%3"}), patch.object(
            panel.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, "0 186\n", "")
        ) as run:
            self.assertEqual(panel.terminal_state(), (False, 186))
            self.assertIn("#{session_attached}", run.call_args.args[0][-1])
            self.assertIn("#{pane_width}", run.call_args.args[0][-1])

    def test_missing_tmux_fails_open(self):
        with patch.dict(os.environ, {"TMUX_PANE": "%3"}), patch.object(
            panel.subprocess, "run", side_effect=FileNotFoundError
        ):
            self.assertTrue(panel.terminal_state()[0])

    def test_detach_skips_log_and_render_then_reattach_catches_up(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "ssh.tsv"
            path.write_text(event(host="before"))
            log = panel.SSHLog(path)
            states = iter([(False, 100), (True, 100), (False, 100), (True, 100)])
            output = io.StringIO()
            ticks = 0

            def sleep(_):
                nonlocal ticks
                ticks += 1
                if ticks == 1:
                    self.assertEqual(log.offset, 0)
                    self.assertEqual(output.getvalue(), "")
                if ticks == 2:
                    with path.open("a") as stream:
                        stream.write(event("disconnect"))
                if ticks == 3:
                    self.assertIn("42", log.live)  # Detached: disconnect not consumed yet.
                if ticks == 4:
                    raise KeyboardInterrupt

            with patch.object(panel, "terminal_state", side_effect=lambda: next(states)), patch.object(
                panel.time, "sleep", side_effect=sleep
            ), patch.object(panel.time, "time", return_value=NOW), patch.object(panel.sys, "stdout", output):
                with self.assertRaises(KeyboardInterrupt):
                    panel.watch(log)
            self.assertEqual(log.live, {})
            self.assertIn("clear", output.getvalue())


if __name__ == "__main__":
    unittest.main()
