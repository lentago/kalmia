#!/usr/bin/env python3
"""Tests for the wait/load/switch decision in bedrock-lan-sync (kalmia #323).
Run: python3 tests/bedrock-lan-sync-decide.py"""
import importlib.util
import io
import json
import subprocess
import tempfile
from contextlib import redirect_stdout
import unittest
from pathlib import Path
from unittest.mock import MagicMock, Mock, call, patch

spec = importlib.util.spec_from_file_location(
    "sync", Path(__file__).resolve().parent.parent / "roles/minecraft_lan/files/bedrock-lan-sync.py")
sync = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sync)

OLD, NEW, OTHER = "My-World-aaaaaaaa", "My-World-bbbbbbbb", "Other-cccccccc"


def players(n):
    def f():
        if n is None:
            raise AssertionError("players should not be asked")
        return n
    return f


class Decide(unittest.TestCase):
    def test_up_to_date(self):
        self.assertEqual(sync.decide(OLD, "T", OLD, "T", True, players(None)), "serve")

    def test_new_copy_with_players_waits(self):
        self.assertEqual(sync.decide(OLD, "T", NEW, "T", True, players(2)), "wait")

    def test_new_copy_empty_loads(self):
        self.assertEqual(sync.decide(OLD, "T", NEW, "T", True, players(0)), "load")

    def test_new_slug_switches_at_once(self):
        self.assertEqual(sync.decide(OLD, "T", OTHER, "U", True, players(None)), "switch")

    def test_server_down_loads(self):
        self.assertEqual(sync.decide(OLD, "T", NEW, "T", False, players(None)), "load")

    def test_same_name_but_down_starts(self):
        self.assertEqual(sync.decide(OLD, "T", OLD, "T", False, players(None)), "load")

    def test_slug(self):
        self.assertEqual(sync.world_slug(NEW), "My-World")
        self.assertEqual(sync.world_slug(""), "")


class Sync(unittest.TestCase):
    def run_sync(self, reply, *, level=NEW, fifo_error=None, journal_error=None, journal_status=0):
        slug, hash_prefix = level.rsplit("-", 1)
        sha = hash_prefix * 8
        announcement = {"slug": slug, "title": "Updated Title", "sha256": sha, "file": "world.mcworld"}
        out = io.StringIO()
        state = Mock()
        with (
            patch.object(sync.urllib.request, "urlopen", return_value=io.StringIO(json.dumps(announcement))),
            patch.object(sync, "props", return_value={"level-name": OLD, "server-name": "T"}),
            patch.object(sync, "set_props") as set_props,
            patch.object(sync, "systemctl", return_value=True) as service,
            patch.object(sync, "WORLDS", MagicMock()),
            patch.object(sync, "STATE", state),
            patch.object(sync.os, "open", return_value=3),
            patch.object(sync.os, "write", return_value=5, side_effect=fifo_error) as write,
            patch.object(sync.os, "close") as close,
            patch.object(sync.time, "monotonic", side_effect=[0, 0, 10, 10]),
            patch.object(sync.time, "sleep"),
            patch.object(
                sync.subprocess, "run",
                return_value=subprocess.CompletedProcess([], journal_status, reply, "journal error"),
                side_effect=journal_error,
            ),
            redirect_stdout(out),
        ):
            sync.main()
        write.assert_called_once_with(3, b"list\n")
        close.assert_called_once_with(3)
        return out.getvalue(), set_props, service, state

    def assert_pending(self, reply, reason, **kwargs):
        output, set_props, service, state = self.run_sync(reply, **kwargs)
        self.assertIn(reason, output)
        self.assertIn("waiting:", output)
        set_props.assert_not_called()
        self.assertEqual(service.call_args_list, [call("is-active", "--quiet", sync.SERVICE)])
        state.write_text.assert_not_called()
        return output

    def test_fifo_error_holds_update(self):
        self.assert_pending("", "console list command failed", fifo_error=BrokenPipeError("closed"))

    def test_missing_or_unrecognized_reply_holds_update(self):
        for reply in ("", "There are zero players online", "There are 0/8 players onlineish"):
            with self.subTest(reply=reply):
                self.assert_pending(reply, "no recognizable console list reply")

    def test_journal_failure_holds_even_with_zero_in_output(self):
        self.assert_pending("There are 0/8 players online:", "journalctl exited 1", journal_status=1)

    def test_journal_timeout_holds_update(self):
        self.assert_pending("", "could not read the console reply",
                            journal_error=subprocess.TimeoutExpired("journalctl", 10))

    def test_players_online_hold_update(self):
        self.assert_pending("There are 2/8 players online: Alice, Bob", "2 player(s) online")

    def test_title_change_waits_with_accurate_log(self):
        output = self.assert_pending("There are 1/8 players online: Alice", "title change", level=OLD)
        self.assertNotIn("new world copy", output)

    def test_confirmed_zero_applies_world_or_title_change(self):
        for level in (NEW, OLD):
            with self.subTest(level=level):
                output, set_props, service, state = self.run_sync("There are 0/8 players online:", level=level)
                set_props.assert_called_once_with({"level-name": level, "server-name": "Updated Title"})
                self.assertEqual(service.call_args_list, [
                    call("is-active", "--quiet", sync.SERVICE), call("restart", sync.SERVICE),
                ])
                state.write_text.assert_called_once()
                self.assertIn("switched to Updated Title", output)


class HealJoinPort(unittest.TestCase):
    """The serve path through main() and heal_join_port (kalmia #348)."""

    def run_serve(self, *, ss, age=120.0, count=0, ss_error=None, port="19132"):
        """ss: stdout of `ss -ltnH` (None => nonzero exit). Returns (stdout, service mock, players mock)."""
        announcement = {"slug": "My-World", "title": "T", "sha256": "a" * 64, "file": "world.mcworld"}
        ss_result = subprocess.CompletedProcess([], 0 if ss is not None else 1, ss or "", "ss broke")
        out = io.StringIO()
        with (
            patch.object(sync.urllib.request, "urlopen", return_value=io.StringIO(json.dumps(announcement))),
            patch.object(sync, "props", return_value={"level-name": OLD, "server-name": "T", "server-port": port}),
            patch.object(sync, "systemctl", return_value=True) as service,
            patch.object(sync, "players_online", return_value=count) as asked,
            patch.object(sync, "seconds_active", return_value=age),
            patch.object(sync.subprocess, "run", return_value=ss_result, side_effect=ss_error) as run,
            patch.object(sync, "HEAL_LOG", self.heal_log),
            redirect_stdout(out),
        ):
            sync.main()
        self.ss_args = run.call_args[0][0] if run.called else None
        return out.getvalue(), service, asked

    def setUp(self):
        # Each test gets its own restart log: empty, writable, and never the real one.
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.heal_log = Path(self.tmp.name) / "lan-heal.json"

    def test_restart_is_recorded(self):
        with patch.object(sync.time, "time", return_value=5000.0):
            _, service, _ = self.run_serve(ss="")
        self.assertTrue(self.restarted(service))
        self.assertEqual(json.loads(self.heal_log.read_text()), [5000.0])

    def test_restart_budget_stops_a_loop(self):
        now = 10_000.0
        self.heal_log.write_text(json.dumps([now - 300, now - 200, now - 100]))
        with patch.object(sync.time, "time", return_value=now):
            out, service, _ = self.run_serve(ss="")
        self.assertFalse(self.restarted(service))
        self.assertIn("but not restarting: 3 restarts in the last 60 min", out)
        self.assertNotIn("restoring", out)

    def test_restarts_outside_the_window_do_not_count(self):
        now = 10_000.0
        old = now - sync.HEAL_WINDOW - 1
        self.heal_log.write_text(json.dumps([old, old, old, now - 10]))
        with patch.object(sync.time, "time", return_value=now):
            _, service, _ = self.run_serve(ss="")
        self.assertTrue(self.restarted(service))
        self.assertEqual(json.loads(self.heal_log.read_text()), [now - 10, now])

    def test_unreadable_restart_log_reads_as_empty(self):
        self.heal_log.write_text("not json")
        _, service, _ = self.run_serve(ss="")
        self.assertTrue(self.restarted(service))

    def test_unwritable_restart_log_blocks_the_restart(self):
        self.heal_log = Path(self.tmp.name) / "missing-dir" / "lan-heal.json"
        out, service, _ = self.run_serve(ss="")
        self.assertFalse(self.restarted(service))
        self.assertIn("cannot record it", out)

    def restarted(self, service):
        return call("restart", sync.SERVICE) in service.call_args_list

    def test_listener_present_does_nothing(self):
        out, service, asked = self.run_serve(ss="LISTEN 0 4096 0.0.0.0:19132 0.0.0.0:*\n")
        self.assertFalse(self.restarted(service))
        asked.assert_not_called()
        self.assertEqual(out.strip(), f"serving T ({OLD})")
        self.assertEqual(self.ss_args, ["ss", "-ltnH", "sport = :19132"])

    def test_listener_missing_after_grace_restarts(self):
        out, service, _ = self.run_serve(ss="")
        self.assertTrue(self.restarted(service))
        self.assertIn("serving T", out)
        self.assertIn("after restoring the join port", out)

    def test_uses_configured_port(self):
        self.run_serve(ss="", port="19200")
        self.assertEqual(self.ss_args, ["ss", "-ltnH", "sport = :19200"])

    def test_listener_missing_inside_grace_does_nothing(self):
        for age in (0.0, sync.JOIN_GRACE - 1, None):
            with self.subTest(age=age):
                out, service, asked = self.run_serve(ss="", age=age)
                self.assertFalse(self.restarted(service))
                asked.assert_not_called()
                self.assertNotIn("restoring", out)

    def test_ss_failure_does_nothing(self):
        for kwargs in ({"ss": None}, {"ss": "", "ss_error": FileNotFoundError("ss")},
                       {"ss": "", "ss_error": subprocess.TimeoutExpired("ss", 10)}):
            with self.subTest(**{k: str(v) for k, v in kwargs.items()}):
                out, service, _ = self.run_serve(**kwargs)
                self.assertFalse(self.restarted(service))
                self.assertIn("join port unknown", out)

    def test_players_online_or_unknown_blocks_restart(self):
        for count in (1, 3, None):
            with self.subTest(count=count):
                out, service, _ = self.run_serve(ss="", count=count)
                self.assertFalse(self.restarted(service))
                self.assertIn("not restarting", out)
                self.assertNotIn("restoring", out)

    def test_failed_restart_exits(self):
        with patch.object(sync, "join_port_listening", return_value=False), \
                patch.object(sync, "seconds_active", return_value=99), \
                patch.object(sync, "players_online", return_value=0), \
                patch.object(sync, "HEAL_LOG", self.heal_log), \
                patch.object(sync, "systemctl", return_value=False):
            with self.assertRaises(SystemExit):
                sync.heal_join_port("19132")

    def test_seconds_active(self):
        def show(out):
            return subprocess.CompletedProcess([], 0, out, "")
        with patch.object(sync.time, "monotonic", return_value=100.0):
            with patch.object(sync.subprocess, "run", return_value=show("40000000\n")):
                self.assertEqual(sync.seconds_active(), 60.0)
            for bad in ("0\n", "", "n/a"):
                with patch.object(sync.subprocess, "run", return_value=show(bad)):
                    self.assertIsNone(sync.seconds_active())


if __name__ == "__main__":
    unittest.main()
