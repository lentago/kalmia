#!/usr/bin/env python3
"""Tests for pub's photo-inbox mirror (roles/pub/files/photo-inbox-mirror, #473).

The mirror runs with root's Drive credential and writes to a share every
bullpen job can read, so what it will and will not copy is tested end to end.
A stand-in `rclone` on PATH serves a local folder as the source: it lists it
for lsjson and copies exactly the named files for copy. Run:
python3 tests/photo-inbox-mirror.py
"""

import json
import os
import subprocess
import sys
import tempfile
import time
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
SCRIPT = os.path.join(ROOT, "roles", "pub", "files", "photo-inbox-mirror")

FAKE_RCLONE = r'''#!/usr/bin/env python3
import datetime, json, os, shutil, sys
a = sys.argv[1:]
if os.environ.get("FAKE_RCLONE_FAIL") == a[0]:
    sys.stderr.write("stand-in rclone: told to fail\n"); sys.exit(1)
if a[0] == "lsjson":
    out = []
    for n in sorted(os.listdir(a[1])):
        p = os.path.join(a[1], n)
        if os.path.isfile(p):
            t = datetime.datetime.fromtimestamp(os.path.getmtime(p), datetime.timezone.utc)
            f = {"Name": n, "Path": n, "Size": os.path.getsize(p), "IsDir": False,
                 "ModTime": t.strftime("%Y-%m-%dT%H:%M:%S.000000000Z")}
            if os.environ.get("FAKE_RCLONE_IDS"):   # as Drive does: one id per upload
                f["ID"] = "id-%s-%d" % (n, os.stat(p).st_mtime_ns)
            out.append(f)
    print(json.dumps(out))
elif a[0] == "copy":
    src, dest = a[1], a[2]
    names = [l.rstrip("\n") for l in open(a[a.index("--files-from-raw") + 1]) if l.strip()]
    os.makedirs(dest, exist_ok=True)
    for n in names:
        if os.path.isfile(os.path.join(src, n)):
            shutil.copy2(os.path.join(src, n), os.path.join(dest, n))
else:
    sys.exit(2)
'''


def at(day, hour=12):
    """Seconds since the epoch for a UTC day in December 2026."""
    import datetime
    return datetime.datetime(2026, 12, day, hour, tzinfo=datetime.timezone.utc).timestamp()


class Mirror(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        t = self.tmp.name
        self.src, self.dest = os.path.join(t, "drive"), os.path.join(t, "share")
        self.state, self.kid = os.path.join(t, "state"), os.path.join(t, "kid-folder")
        self.targets = os.path.join(t, "targets")
        for d in (self.src, self.dest, self.kid, os.path.join(t, "bin")):
            os.makedirs(d)
        with open(os.path.join(t, "bin", "rclone"), "w") as f:
            f.write(FAKE_RCLONE)
        os.chmod(os.path.join(t, "bin", "rclone"), 0o755)
        with open(self.targets, "w") as f:
            f.write("# written by hand on pub\nkid/visit-notes=%s\nBad Key=/nowhere\n" % self.kid)
        self.env = dict(os.environ, PATH=os.path.join(t, "bin") + os.pathsep + os.environ["PATH"],
                        PHOTO_INBOX_SRC=self.src, PHOTO_INBOX_DEST=self.dest, PHOTO_INBOX_STATE=self.state,
                        PHOTO_INBOX_TARGETS=self.targets, PHOTO_INBOX_NEED_MOUNT="0")

    def tearDown(self):
        self.tmp.cleanup()

    def photo(self, name, day, size=10):
        path = os.path.join(self.src, name)
        with open(path, "wb") as f:
            f.write(b"x" * size)
        os.utime(path, (at(day), at(day)))

    def run_mirror(self, *args, **env):
        return subprocess.run([sys.executable, SCRIPT] + list(args), capture_output=True, text=True,
                              env=dict(self.env, **env))

    def new(self):
        d = os.path.join(self.dest, "new")
        return sorted(os.listdir(d)) if os.path.isdir(d) else []

    def request(self, name, body):
        d = os.path.join(self.dest, "requests")
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, name), "w") as f:
            f.write(body if isinstance(body, str) else json.dumps(body))

    def result(self, kind, name):
        with open(os.path.join(self.dest, "requests", kind, name)) as f:
            return json.load(f)

    def test_nothing_is_copied_until_the_record_is_seeded(self):
        self.photo("20261218_135204.jpg", 18)
        r = self.run_mirror()
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("Run --seed first", r.stdout)
        self.assertEqual(self.new(), [])

    def test_seed_marks_the_roll_as_seen_and_later_photos_are_handed_over(self):
        self.photo("20261001_090000.jpg", 1)
        self.photo("20261210_090000.jpg", 10)
        self.assertEqual(self.run_mirror("--seed").returncode, 0)
        self.assertEqual(self.run_mirror().returncode, 0)
        self.assertEqual(self.new(), [])
        self.photo("20261218_135204.jpg", 18)
        r = self.run_mirror()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.new(), ["20261218_135204.jpg"])
        self.assertIn("1 new photo(s) handed over", r.stdout)
        # A photo the job deleted from new/ is not brought back.
        os.unlink(os.path.join(self.dest, "new", "20261218_135204.jpg"))
        self.run_mirror()
        self.assertEqual(self.new(), [])
        # rclone stages on pub's own disk, and nothing is left behind there or on the share.
        self.assertFalse(os.path.exists(os.path.join(self.state, "incoming")))
        self.assertEqual(sorted(os.listdir(self.dest)), ["new", "requests", "status.json"])

    def test_seed_before_leaves_newer_photos_to_hand_over(self):
        self.photo("20261210_090000.jpg", 10)
        self.photo("20261218_135204.jpg", 18)
        r = self.run_mirror("--seed", "--before", "2026-12-17T20:00:00-05:00")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("1 left to hand over", r.stdout)
        self.run_mirror()
        self.assertEqual(self.new(), ["20261218_135204.jpg"])

    def test_only_images_of_a_sane_name_and_size_are_copied(self):
        self.run_mirror("--seed")
        self.photo("20261218_135204.jpg", 18)
        self.photo("PXL_20261218_140000000.MP.JPG", 18)
        self.photo("20261218_140100.mp4", 18)
        self.photo(".hidden.jpg", 18)
        self.photo("notes.txt", 18)
        self.photo("huge.jpg", 18, size=200)
        self.photo("empty.jpg", 18, size=0)
        r = self.run_mirror(PHOTO_INBOX_MAX_BYTES="100")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.new(), ["20261218_135204.jpg", "PXL_20261218_140000000.MP.JPG"])
        self.assertIn("5 file(s) passed over", r.stdout)
        # Passed over once, for good: a second run does not reconsider them.
        self.assertIn("0 file(s) passed over", self.run_mirror(PHOTO_INBOX_MAX_BYTES="1000").stdout)

    def test_a_run_takes_the_oldest_first_and_leaves_the_rest_waiting(self):
        self.run_mirror("--seed")
        for day in (15, 16, 17, 18):
            self.photo("202612%d_090000.jpg" % day, day)
        r = self.run_mirror(PHOTO_INBOX_MAX_NEW="3")
        self.assertEqual(self.new(), ["20261215_090000.jpg", "20261216_090000.jpg", "20261217_090000.jpg"])
        self.assertIn("1 waiting for the next run", r.stdout)
        self.run_mirror(PHOTO_INBOX_MAX_NEW="3")
        self.assertEqual(len(self.new()), 4)

    def test_a_run_stops_at_its_byte_budget_but_always_takes_one(self):
        self.run_mirror("--seed")
        for day in (15, 16, 17):
            self.photo("202612%d_090000.jpg" % day, day, size=60)
        self.run_mirror(PHOTO_INBOX_MAX_RUN_BYTES="130")
        self.assertEqual(self.new(), ["20261215_090000.jpg", "20261216_090000.jpg"])
        self.run_mirror(PHOTO_INBOX_MAX_RUN_BYTES="10")
        self.assertEqual(len(self.new()), 3)

    def test_a_link_planted_on_the_share_is_never_followed(self):
        # Every bullpen job can write the share, and the mirror runs as root.
        victim = os.path.join(self.tmp.name, "victim")
        os.makedirs(victim)
        old = os.path.join(victim, "keep.conf")
        with open(old, "w") as f:
            f.write("keep")
        os.utime(old, (time.time() - 90 * 86400,) * 2)
        self.run_mirror("--seed")
        self.photo("20261218_135204.jpg", 18)
        for planted in ("new", "requests", os.path.join("requests", "done"), os.path.join("requests", "refused")):
            with self.subTest(planted):
                path = os.path.join(self.dest, planted)
                os.makedirs(os.path.dirname(path), exist_ok=True)
                if os.path.isdir(path) and not os.path.islink(path):
                    os.rmdir(path)
                os.symlink(victim, path)
                r = self.run_mirror()
                self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
                self.assertIn("is not a plain folder", r.stdout)
                self.assertEqual(os.listdir(victim), ["keep.conf"])
                os.unlink(path)
        # With the links gone the photo is handed over as usual.
        self.assertEqual(self.run_mirror().returncode, 0)
        self.assertEqual(self.new(), ["20261218_135204.jpg"])

    def test_a_file_where_a_folder_belongs_fails_the_run(self):
        self.run_mirror("--seed")
        self.photo("20261218_135204.jpg", 18)
        with open(os.path.join(self.dest, "new"), "w") as f:
            f.write("not a folder")
        r = self.run_mirror()
        self.assertEqual(r.returncode, 1)
        self.assertIn("is not a plain folder", r.stdout)

    def test_a_planted_partial_name_is_replaced_not_followed(self):
        victim = os.path.join(self.tmp.name, "victim.txt")
        with open(victim, "w") as f:
            f.write("keep")
        self.run_mirror("--seed")
        self.photo("20261218_135204.jpg", 18)
        os.makedirs(os.path.join(self.dest, "new"))
        os.symlink(victim, os.path.join(self.dest, "new", ".20261218_135204.jpg.partial"))
        self.assertEqual(self.run_mirror().returncode, 0)
        self.assertEqual(self.new(), ["20261218_135204.jpg"])
        with open(victim) as f:
            self.assertEqual(f.read(), "keep")

    def test_a_new_photo_that_reuses_a_name_is_handed_over(self):
        ids = {"FAKE_RCLONE_IDS": "1"}
        self.photo("IMG_0001.jpg", 10)
        self.run_mirror("--seed", **ids)
        self.run_mirror(**ids)
        self.assertEqual(self.new(), [])
        self.photo("IMG_0001.jpg", 18)          # the camera's counter wrapped: a new upload
        self.run_mirror(**ids)
        self.assertEqual(self.new(), ["IMG_0001.jpg"])
        os.unlink(os.path.join(self.dest, "new", "IMG_0001.jpg"))
        self.run_mirror(**ids)
        self.assertEqual(self.new(), [])
        self.request("a.json", {"file": "IMG_0001.jpg", "to": "kid/visit-notes"})
        self.run_mirror(**ids)
        self.assertEqual(os.listdir(self.kid), ["IMG_0001.jpg"])

    def test_a_waiting_photo_is_never_written_over_by_one_of_the_same_name(self):
        ids = {"FAKE_RCLONE_IDS": "1"}
        self.run_mirror("--seed", **ids)
        self.photo("IMG_0001.jpg", 17, size=10)
        self.run_mirror(**ids)
        waiting = os.path.join(self.dest, "new", "IMG_0001.jpg")
        self.assertEqual(os.path.getsize(waiting), 10)
        self.photo("IMG_0001.jpg", 18, size=20)     # a new upload reuses the name before the job ran
        r = self.run_mirror(**ids)
        self.assertEqual(os.path.getsize(waiting), 10)
        self.assertIn("1 waiting for the next run", r.stdout)
        os.unlink(waiting)                          # the job deals with the first
        self.run_mirror(**ids)
        self.assertEqual(os.path.getsize(waiting), 20)

    def test_an_odd_name_cannot_break_the_record(self):
        self.run_mirror("--seed")
        self.photo("20261217_090000.jpg", 17)
        self.photo("odd\tname\n20261201_000000.jpg\tx.mp4", 17)
        self.run_mirror()
        self.photo("20261218_090000.jpg", 18)
        r = self.run_mirror()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.new(), ["20261217_090000.jpg", "20261218_090000.jpg"])
        with open(os.path.join(self.state, "seen")) as f:
            lines = f.read().splitlines()
        self.assertEqual(len(lines), 3)
        self.assertTrue(all(line.count("\t") == 1 for line in lines))
        # The odd file's line smuggled in no photo name a request could then use.
        self.request("a.json", {"file": "20261201_000000.jpg", "to": "kid/visit-notes"})
        self.run_mirror()
        self.assertEqual(self.result("refused", "a.json")["reason"],
                         "not a photo this mirror has seen in the source folder")

    def test_an_over_long_request_name_does_not_block_the_queue(self):
        self.run_mirror("--seed")
        self.photo("20261218_135204.jpg", 18)
        self.run_mirror()
        self.request("0" * 245 + ".json", {"file": "20261218_135204.jpg", "to": "kid/visit-notes"})
        self.request("b.json", {"file": "20261218_135204.jpg", "to": "kid/visit-notes"})
        r = self.run_mirror()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("over-long name", r.stdout)
        self.assertEqual(self.result("done", "b.json")["result"], "copied")
        self.assertEqual(os.listdir(os.path.join(self.dest, "requests")).count("b.json"), 0)
        self.assertEqual(sorted(os.listdir(os.path.join(self.dest, "requests"))), ["done", "refused"])

    def test_photos_handed_over_before_a_write_fails_stay_on_record(self):
        self.run_mirror("--seed")
        self.photo("20261217_090000.jpg", 17)
        self.photo("20261218_090000.jpg", 18)
        # A folder sits where the second photo's partial file goes: writing it fails.
        os.makedirs(os.path.join(self.dest, "new", ".20261218_090000.jpg.partial"))
        r = self.run_mirror()
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("20261217_090000.jpg", self.new())
        # The job files and deletes the first; it must not come back.
        os.unlink(os.path.join(self.dest, "new", "20261217_090000.jpg"))
        os.rmdir(os.path.join(self.dest, "new", ".20261218_090000.jpg.partial"))
        self.assertEqual(self.run_mirror().returncode, 0)
        self.assertEqual(self.new(), ["20261218_090000.jpg"])

    def test_a_failed_copy_is_tried_again(self):
        self.run_mirror("--seed")
        self.photo("20261218_135204.jpg", 18)
        self.assertEqual(self.run_mirror(FAKE_RCLONE_FAIL="copy").returncode, 1)
        self.assertEqual(self.new(), [])
        self.assertEqual(self.run_mirror().returncode, 0)
        self.assertEqual(self.new(), ["20261218_135204.jpg"])

    def test_a_listing_failure_fails_the_run_and_copies_nothing(self):
        self.run_mirror("--seed")
        self.photo("20261218_135204.jpg", 18)
        r = self.run_mirror(FAKE_RCLONE_FAIL="lsjson")
        self.assertEqual(r.returncode, 1)
        self.assertIn("cannot list the source folder", r.stdout)
        self.assertEqual(self.new(), [])

    def test_every_run_that_reaches_the_share_leaves_its_status(self):
        def status():
            with open(os.path.join(self.dest, "status.json")) as f:
                return json.load(f)
        self.run_mirror()                       # not seeded: it never reaches the share
        self.assertFalse(os.path.exists(os.path.join(self.dest, "status.json")))
        self.run_mirror("--seed")
        self.run_mirror()
        self.assertTrue(status()["ok"])
        self.assertRegex(status()["at"], r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$")
        good = status()["ok_at"]
        self.assertEqual(good, status()["at"])
        time.sleep(1.1)
        self.run_mirror(FAKE_RCLONE_FAIL="lsjson")
        self.assertFalse(status()["ok"])
        self.assertEqual(status()["ok_at"], good)       # the last good run, not this one
        self.assertNotEqual(status()["at"], good)
        os.unlink(os.path.join(self.dest, "status.json"))
        os.symlink(self.targets, os.path.join(self.dest, "status.json"))
        self.run_mirror()                       # a link planted at its name is replaced, not followed
        self.assertTrue(status()["ok"])
        self.assertFalse(os.path.islink(os.path.join(self.dest, "status.json")))
        with open(self.targets) as f:
            self.assertIn("kid/visit-notes=", f.read())

    def test_an_unattached_share_copies_nothing(self):
        self.run_mirror("--seed")
        self.photo("20261218_135204.jpg", 18)
        r = self.run_mirror(PHOTO_INBOX_NEED_MOUNT="1")
        self.assertEqual(r.returncode, 1)
        self.assertIn("is not a mount", r.stdout)
        self.assertEqual(self.new(), [])

    def test_a_photo_nobody_dealt_with_leaves_the_share_but_not_the_source(self):
        self.run_mirror("--seed")
        self.photo("20261218_135204.jpg", 18)
        self.run_mirror()
        held = os.path.join(self.dest, "new", "20261218_135204.jpg")
        # Arrival time, not the camera's: a just-copied old photo is not pruned.
        self.assertGreater(os.path.getmtime(held), time.time() - 60)
        os.utime(held, (time.time() - 8 * 86400,) * 2)
        r = self.run_mirror()
        self.assertEqual(self.new(), [])
        self.assertIn("still in Drive", r.stdout)
        self.assertTrue(os.path.exists(os.path.join(self.src, "20261218_135204.jpg")))

    def test_a_request_copies_a_seen_photo_to_a_named_target(self):
        self.run_mirror("--seed")
        self.photo("20261218_135204.jpg", 18)
        self.run_mirror()
        self.request("a.json", {"file": "20261218_135204.jpg", "to": "kid/visit-notes"})
        r = self.run_mirror()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(os.listdir(self.kid), ["20261218_135204.jpg"])
        self.assertEqual(self.result("done", "a.json")["result"], "copied")
        self.assertFalse(os.path.exists(os.path.join(self.dest, "requests", "a.json")))
        self.assertTrue(os.path.exists(os.path.join(self.src, "20261218_135204.jpg")))

    def test_requests_that_reach_outside_are_refused_without_a_copy(self):
        self.run_mirror("--seed")
        self.photo("20261218_135204.jpg", 18)
        self.run_mirror()
        with open(os.path.join(self.tmp.name, "secret.jpg"), "w") as f:
            f.write("s")
        bad = {
            "path.json": {"file": "../secret.jpg", "to": "kid/visit-notes"},
            "unseen.json": {"file": "never-synced.jpg", "to": "kid/visit-notes"},
            "target.json": {"file": "20261218_135204.jpg", "to": "somewhere-else"},
            "rawpath.json": {"file": "20261218_135204.jpg", "to": self.tmp.name},
            "badkey.json": {"file": "20261218_135204.jpg", "to": "Bad Key"},
            "extra.json": {"file": "20261218_135204.jpg", "to": "kid/visit-notes", "dest": "/tmp"},
            "types.json": {"file": ["20261218_135204.jpg"], "to": "kid/visit-notes"},
            "garbage.json": "not json",
            "long.json": json.dumps({"file": "20261218_135204.jpg", "to": "kid/visit-notes"}) + " " * 3000,
        }
        for name, body in bad.items():
            self.request(name, body)
        os.symlink(self.targets, os.path.join(self.dest, "requests", "link.json"))
        os.makedirs(os.path.join(self.dest, "requests", "dir.json"))
        r = self.run_mirror()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(os.listdir(self.kid), [])
        for name in list(bad) + ["link.json", "dir.json"]:
            with self.subTest(name):
                res = self.result("refused", name)
                self.assertEqual(res["result"], "refused")
                self.assertNotIn("file", res)   # the request's own text is not repeated
                self.assertFalse(os.path.lexists(os.path.join(self.dest, "requests", name)))
        self.assertIn("0 copied, 11 refused", r.stdout)

    def test_requests_are_capped_a_run_and_a_failed_copy_waits(self):
        self.run_mirror("--seed")
        self.photo("20261218_135204.jpg", 18)
        self.run_mirror()
        for i in range(3):
            self.request("r%d.json" % i, {"file": "20261218_135204.jpg", "to": "kid/visit-notes"})
        r = self.run_mirror(PHOTO_INBOX_MAX_REQUESTS="2", FAKE_RCLONE_FAIL="copy")
        self.assertEqual(r.returncode, 1)
        self.assertEqual(os.listdir(self.kid), [])
        self.assertEqual(len([n for n in os.listdir(os.path.join(self.dest, "requests")) if n.endswith(".json")]), 3)
        r = self.run_mirror(PHOTO_INBOX_MAX_REQUESTS="2")
        self.assertIn("2 copied, 0 refused, 1 left", r.stdout)
        self.assertEqual(os.listdir(self.kid), ["20261218_135204.jpg"])

    def test_a_copy_that_keeps_failing_is_given_up_after_a_day(self):
        self.run_mirror("--seed")
        self.photo("20261218_135204.jpg", 18)
        self.run_mirror()
        self.request("a.json", {"file": "20261218_135204.jpg", "to": "kid/visit-notes"})
        self.assertEqual(self.run_mirror(FAKE_RCLONE_FAIL="copy").returncode, 1)
        self.assertTrue(os.path.exists(os.path.join(self.dest, "requests", "a.json")))
        os.utime(os.path.join(self.dest, "requests", "a.json"), (time.time() - 25 * 3600,) * 2)
        self.assertEqual(self.run_mirror(FAKE_RCLONE_FAIL="copy").returncode, 1)
        self.assertEqual(self.result("refused", "a.json")["reason"], "the copy kept failing for a day")
        self.assertFalse(os.path.exists(os.path.join(self.dest, "requests", "a.json")))

    def test_no_source_is_a_setup_error(self):
        self.assertEqual(self.run_mirror(PHOTO_INBOX_SRC="").returncode, 2)
        self.assertEqual(self.run_mirror("--bogus").returncode, 2)


if __name__ == "__main__":
    unittest.main()
