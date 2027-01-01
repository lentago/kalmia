#!/usr/bin/env python3
"""Tests for minecraft-java-sync (kalmia #494): which world a Java server should play, when it
may change, and what the script refuses.
Run: python3 tests/minecraft-java-sync.py"""
import hashlib
import importlib.util
import io
import json
import os
import tempfile
import unittest
import zipfile
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

spec = importlib.util.spec_from_file_location(
    "sync", Path(__file__).resolve().parent.parent / "roles/minecraft_java/files/minecraft-java-sync.py")
sync = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sync)

OWN = {"motd": "Home server (Java)", "gamemode": "survival", "difficulty": "easy"}
OWN_LINES = {"level-name": "world", **OWN}
SHA = "ab" * 32
ANN = {"slug": "Some-World", "title": "Some World", "file": "Some-World.zip", "sha256": SHA,
       "gamemode": "creative", "difficulty": "peaceful"}
ANN_LINES = {"level-name": "Some-World-abababab", "motd": "Some World", "gamemode": "creative",
             "difficulty": "peaceful"}


class Reply(io.BytesIO):
    """A download as urlopen returns it: the bytes, and the headers the script reads."""

    def __init__(self, data: bytes):
        super().__init__(data)
        self.headers = {"Content-Length": str(len(data))}
        self.taken = 0

    def read(self, *args):
        chunk = super().read(*args)
        self.taken += len(chunk)
        return chunk


def players(n):
    def f():
        if n == "never":
            raise AssertionError("players should not be asked")
        return n
    return f


class Target(unittest.TestCase):
    def test_announced_world(self):
        self.assertEqual(sync.target(ANN, OWN, OWN_LINES), ANN_LINES)

    def test_announced_own_world(self):
        self.assertEqual(sync.target({"own": True}, OWN, ANN_LINES), OWN_LINES)

    def test_no_announcement_keeps_a_published_world(self):
        self.assertIsNone(sync.target(None, OWN, ANN_LINES))

    def test_no_announcement_on_own_world_follows_the_role(self):
        changed = {**OWN, "difficulty": "normal"}
        self.assertEqual(sync.target(None, changed, OWN_LINES), {"level-name": "world", **changed})

    def test_no_announcement_on_a_new_guest_is_its_own_world(self):
        self.assertEqual(sync.target(None, OWN, {}), OWN_LINES)

    def test_malformed_announcements_are_refused(self):
        for bad in ({"title": "Colon: here"}, {"title": "x" * 60}, {"title": ""}, {"gamemode": "god"},
                    {"difficulty": "impossible"}, {"sha256": "AB" * 32}, {"sha256": "ab" * 31},
                    {"slug": "../world"}, {"slug": "has space"}, {"file": "../x.zip"}, {"file": "x.mcworld"},
                    {"file": "sub/x.zip"}, {"title": 7}, {"own": "true"}, {"own": True}, {"own": False}):
            with self.subTest(bad=bad), self.assertRaises(SystemExit):
                sync.target({**ANN, **bad}, OWN, OWN_LINES)

    def test_an_empty_object_is_not_an_instruction_to_go_home(self):
        with self.assertRaises(SystemExit):
            sync.target({}, OWN, ANN_LINES)

    def test_malformed_own_world_is_refused(self):
        with self.assertRaises(SystemExit):
            sync.target({"own": True}, {**OWN, "motd": "a=b"}, ANN_LINES)


class Decide(unittest.TestCase):
    def test_already_there(self):
        self.assertEqual(sync.decide({**ANN_LINES, "max-players": "8"}, ANN_LINES, True, players("never")), "serve")

    def test_change_with_players_waits(self):
        self.assertEqual(sync.decide(OWN_LINES, ANN_LINES, True, players(2)), "wait")

    def test_change_with_unknown_count_waits(self):
        self.assertEqual(sync.decide(OWN_LINES, ANN_LINES, True, players(None)), "wait")

    def test_change_on_an_empty_server_applies(self):
        self.assertEqual(sync.decide(OWN_LINES, ANN_LINES, True, players(0)), "apply")

    def test_stopped_server_applies_without_asking(self):
        self.assertEqual(sync.decide(OWN_LINES, ANN_LINES, False, players("never")), "apply")

    def test_one_changed_line_is_a_change(self):
        self.assertEqual(sync.decide({**ANN_LINES, "difficulty": "easy"}, ANN_LINES, True, players(0)), "apply")


class Files(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.home = Path(self.tmp.name)
        (self.home / "data").mkdir()
        me = (os.getuid(), os.getgid())
        for p in (patch.object(sync, "HOME", self.home), patch.object(sync, "DATA", self.home / "data"),
                  patch.object(sync, "PROPS", self.home / "data/server.properties"),
                  patch.object(sync, "ids", return_value=me)):
            p.start()
            self.addCleanup(p.stop)

    def zip(self, members: dict, mode=None) -> Path:
        path = self.home / "w.zip"
        with zipfile.ZipFile(path, "w") as z:
            for name, data in members.items():
                info = zipfile.ZipInfo(name)
                if mode:
                    info.external_attr = mode << 16
                z.writestr(info, data)
        return path

    def test_unpack_refuses_a_world_the_disk_has_no_room_for(self):
        z = self.zip({"level.dat": b"x" * 4096})
        with patch.object(sync, "free_bytes", return_value=sync.RESERVE + 4095):
            with self.assertRaises(SystemExit) as e:
                sync.unpack(z, sync.DATA / "Some-World-abababab")
        self.assertIn("not enough disk", str(e.exception))
        self.assertEqual([p.name for p in sync.DATA.iterdir()], [])

    def test_unpack_takes_a_world_that_leaves_the_reserve_free(self):
        z = self.zip({"level.dat": b"x" * 4096})
        with patch.object(sync, "free_bytes", return_value=sync.RESERVE + 4096):
            sync.unpack(z, sync.DATA / "Some-World-abababab")
        self.assertTrue((sync.DATA / "Some-World-abababab/level.dat").exists())

    def test_fetch_refuses_before_downloading_when_the_disk_is_short(self):
        reply = Reply(b"x" * 1000)
        with patch.object(sync, "free_bytes", return_value=sync.RESERVE + 2999), \
                patch.object(sync, "URL", "http://pub.lan/minecraft/java/h.json"), \
                patch.object(sync.urllib.request, "urlopen", return_value=reply):
            with self.assertRaises(SystemExit) as e:
                sync.fetch(ANN, sync.DATA / "Some-World-abababab")
        self.assertIn("not enough disk", str(e.exception))
        self.assertEqual(reply.taken, 0)
        self.assertEqual([p.name for p in self.home.iterdir() if p.name != "data"], [])

    def test_props_reads_the_servers_escapes(self):
        sync.PROPS.write_text("#Minecraft server properties\nlevel-type=minecraft\\:normal\nmotd=Some World\n")
        self.assertEqual(sync.props(), {"level-type": "minecraft:normal", "motd": "Some World"})

    def test_props_of_a_new_guest_is_empty(self):
        self.assertEqual(sync.props(), {})

    def test_set_props_replaces_and_appends_and_keeps_the_rest(self):
        sync.PROPS.write_text("max-players=8\nmotd=Old\n")
        sync.set_props(ANN_LINES)
        self.assertEqual(sync.props(), {"max-players": "8", **ANN_LINES})
        self.assertEqual(sync.PROPS.read_text().count("motd="), 1)

    def test_set_props_creates_the_file(self):
        sync.set_props(OWN_LINES)
        self.assertEqual(sync.props(), OWN_LINES)

    def test_unpack_a_world(self):
        dest = sync.DATA / "Some-World-abababab"
        sync.unpack(self.zip({"level.dat": "x", "session.lock": "y", "dimensions/a/region/r.0.0.mca": "z"}), dest)
        self.assertTrue((dest / "level.dat").exists())
        self.assertTrue((dest / "dimensions/a/region/r.0.0.mca").exists())
        self.assertFalse((dest / "session.lock").exists())
        self.assertEqual([p.name for p in sync.DATA.iterdir()], [dest.name])

    def test_unpack_refuses_a_path_outside(self):
        with self.assertRaises(SystemExit):
            sync.unpack(self.zip({"level.dat": "x", "../world/level.dat": "evil"}), sync.DATA / "W-abababab")
        self.assertEqual(list(sync.DATA.iterdir()), [])

    def test_unpack_refuses_a_link(self):
        with self.assertRaises(SystemExit):
            sync.unpack(self.zip({"level.dat": "/etc/passwd"}, mode=0o120777), sync.DATA / "W-abababab")
        self.assertEqual(list(sync.DATA.iterdir()), [])

    def test_unpack_needs_level_dat_at_the_top(self):
        with self.assertRaises(SystemExit):
            sync.unpack(self.zip({"World/level.dat": "x"}), sync.DATA / "W-abababab")
        self.assertEqual(list(sync.DATA.iterdir()), [])

    def test_fetch_refuses_a_wrong_hash(self):
        data = self.zip({"level.dat": "x"}).read_bytes()
        with patch.object(sync.urllib.request, "urlopen", return_value=Reply(data)), \
                patch.object(sync, "URL", "http://pub.lan/minecraft/java/host.json"), self.assertRaises(SystemExit):
            sync.fetch(ANN, sync.DATA / "Some-World-abababab")
        self.assertEqual(list(sync.DATA.iterdir()), [])
        self.assertEqual(sorted(p.name for p in self.home.iterdir()), ["data", "w.zip"])

    def test_fetch_takes_the_zip_beside_the_announcement(self):
        data = self.zip({"level.dat": "x"}).read_bytes()
        ann = {**ANN, "file": "Some World.zip", "sha256": hashlib.sha256(data).hexdigest()}
        with patch.object(sync.urllib.request, "urlopen", return_value=Reply(data)) as get, \
                patch.object(sync, "URL", "http://pub.lan/minecraft/java/host.json"):
            sync.fetch(ann, sync.DATA / "Some-World-abababab")
        self.assertEqual(get.call_args.args[0], "http://pub.lan/minecraft/java/Some%20World.zip")
        self.assertTrue((sync.DATA / "Some-World-abababab/level.dat").exists())


class Main(unittest.TestCase):
    def run_main(self, ann, current, *, active=True, count=0, have_world=False):
        """Run main() against a fake guest. Returns (stdout, lines written or None, systemctl calls,
        whether a world was fetched)."""
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        home = Path(tmp.name)
        (home / "data").mkdir()
        (home / "own-world.json").write_text(json.dumps(OWN))
        if have_world:
            (home / "data" / ANN_LINES["level-name"]).mkdir()
        calls = []

        def systemctl(*args):
            calls.append(args)
            return active if args[0] == "is-active" else True

        out = io.StringIO()
        with patch.object(sync, "HOME", home), patch.object(sync, "DATA", home / "data"), \
                patch.object(sync, "OWN_WORLD", home / "own-world.json"), \
                patch.object(sync, "STATE", home / "sync-state.json"), \
                patch.object(sync, "announcement", return_value=ann), \
                patch.object(sync, "props", return_value=current), \
                patch.object(sync, "set_props") as set_props, \
                patch.object(sync, "systemctl", side_effect=systemctl), \
                patch.object(sync, "players_online", return_value=count) as asked, \
                patch.object(sync, "fetch") as fetch, redirect_stdout(out):
            sync.main()
        written = set_props.call_args.args[0] if set_props.called else None
        self.asked = asked.called
        return out.getvalue(), written, [c for c in calls if c[0] != "is-active"], fetch.called

    def test_new_world_on_an_empty_server(self):
        out, written, calls, fetched = self.run_main(ANN, OWN_LINES)
        self.assertEqual(written, ANN_LINES)
        self.assertEqual(calls, [("restart", sync.SERVICE)])
        self.assertTrue(fetched)
        self.assertIn("switched to Some World (Some-World-abababab)", out)

    def test_new_world_waits_for_players(self):
        out, written, calls, fetched = self.run_main(ANN, OWN_LINES, count=1)
        self.assertEqual((written, calls, fetched), (None, [], False))
        self.assertIn("waiting: Some World (Some-World-abababab) is next, 1 player(s) online", out)

    def test_new_world_waits_when_the_count_is_unknown(self):
        out, written, calls, fetched = self.run_main(ANN, OWN_LINES, count=None)
        self.assertEqual((written, calls, fetched), (None, [], False))
        self.assertIn("player count unknown", out)

    def test_a_stopped_server_is_set_up_and_left_stopped(self):
        out, written, calls, fetched = self.run_main(ANN, OWN_LINES, active=False)
        self.assertEqual(written, ANN_LINES)
        self.assertEqual(calls, [])
        self.assertFalse(self.asked)
        self.assertIn("left stopped", out)

    def test_already_playing_it(self):
        out, written, calls, fetched = self.run_main(ANN, ANN_LINES)
        self.assertEqual((written, calls, fetched), (None, [], False))
        self.assertFalse(self.asked)
        self.assertIn("playing Some World", out)

    def test_a_copy_already_on_disk_is_not_downloaded_again(self):
        out, written, calls, fetched = self.run_main(ANN, OWN_LINES, have_world=True)
        self.assertEqual(written, ANN_LINES)
        self.assertFalse(fetched)

    def test_back_to_the_guests_own_world(self):
        out, written, calls, fetched = self.run_main({"own": True}, ANN_LINES)
        self.assertEqual(written, OWN_LINES)
        self.assertEqual(calls, [("restart", sync.SERVICE)])
        self.assertFalse(fetched)
        self.assertIn("switched to Home server (Java) (world)", out)

    def test_no_announcement_leaves_a_published_world_alone(self):
        out, written, calls, fetched = self.run_main(None, ANN_LINES)
        self.assertEqual((written, calls, fetched), (None, [], False))
        self.assertIn("no announcement: still playing Some World", out)

    def test_no_announcement_on_a_new_guest_sets_up_its_own_world(self):
        out, written, calls, fetched = self.run_main(None, {"max-players": "8"}, active=False)
        self.assertEqual(written, OWN_LINES)
        self.assertEqual((calls, fetched), ([], False))


class Announcement(unittest.TestCase):
    def test_no_url_is_no_announcement(self):
        with patch.object(sync, "URL", ""):
            self.assertIsNone(sync.announcement())

    def test_unreachable_is_no_announcement(self):
        out = io.StringIO()
        with patch.object(sync, "URL", "http://pub.lan/x.json"), \
                patch.object(sync.urllib.request, "urlopen", side_effect=OSError("down")), redirect_stdout(out):
            self.assertIsNone(sync.announcement())
        self.assertIn("no announcement at http://pub.lan/x.json", out.getvalue())

    def test_a_page_that_is_not_json_is_no_announcement(self):
        with patch.object(sync, "URL", "http://pub.lan/x.json"), \
                patch.object(sync.urllib.request, "urlopen", return_value=io.StringIO("<html>404</html>")), \
                redirect_stdout(io.StringIO()):
            self.assertIsNone(sync.announcement())

    def test_json_that_is_not_an_object_is_refused(self):
        with patch.object(sync, "URL", "http://pub.lan/x.json"), \
                patch.object(sync.urllib.request, "urlopen", return_value=io.StringIO("[1]")), \
                self.assertRaises(SystemExit):
            sync.announcement()


class Players(unittest.TestCase):
    def test_the_servers_list_reply(self):
        line = "[04:00:09] [Server thread/INFO]: System chat: There are 0 of a max of 8 players online:"
        self.assertEqual(sync.PLAYERS_RE.findall(line), ["0"])
        self.assertEqual(sync.PLAYERS_RE.findall(line.replace("are 0", "are 3")), ["3"])
        self.assertEqual(sync.PLAYERS_RE.findall("There are 2/8 players online"), [])


if __name__ == "__main__":
    unittest.main(verbosity=1)
