#!/usr/bin/env python3
"""Tests for pub's workflow starter (roles/pub/files/start-workflows, #483).

It runs with a token that may write, and its list names private repositories,
so what it sends, what it refuses and what it prints are tested end to end
against a stand-in GitHub on localhost. Run: python3 tests/start-workflows.py
"""

import json
import os
import subprocess
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
SCRIPT = os.path.join(ROOT, "roles", "pub", "files", "start-workflows")
TOKEN = "github_pat_madeup_0123456789"
EXPIRY = "2027-03-27 13:00:00 UTC"


class Forge(HTTPServer):
    """Answers from `plan`: path -> a list of (status, body), the last repeated."""

    def __init__(self):
        super().__init__(("127.0.0.1", 0), Handler)
        self.plan, self.seen, self.silent = {}, [], set()   # silent: paths answered with no expiry
        threading.Thread(target=self.serve_forever, daemon=True).start()


class Handler(BaseHTTPRequestHandler):
    def answer(self):
        size = int(self.headers.get("Content-Length") or 0)
        body = json.loads(self.rfile.read(size)) if size else None
        self.server.seen.append((self.command, self.path, body, self.headers.get("Authorization")))
        plan = self.server.plan.get(self.path, [(404, None)])
        status, reply = plan.pop(0) if len(plan) > 1 else plan[0]
        raw = b"" if reply is None else json.dumps(reply).encode()
        self.send_response(status)
        if 300 <= status < 400:
            self.send_header("Location", "/moved")
        if self.path not in self.server.silent:
            self.send_header("github-authentication-token-expiration", EXPIRY)
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    do_GET = do_POST = answer

    def log_message(self, *args):
        pass


def start(repo, file):
    return f"/repos/{repo}/actions/workflows/{file}/dispatches"


class StartWorkflows(unittest.TestCase):
    def setUp(self):
        self.forge = Forge()
        self.addCleanup(self.forge.server_close)
        self.addCleanup(self.forge.shutdown)
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = folder.name
        self.write("github-token", TOKEN + "\n")

    def write(self, name, text):
        with open(os.path.join(self.folder, name), "w", encoding="utf-8") as handle:
            handle.write(text)

    def run_it(self, *args, api=None):
        done = subprocess.run(
            [sys.executable, SCRIPT, *args], capture_output=True, text=True, timeout=30,
            env={"PATH": os.environ["PATH"], "CREDENTIALS_DIRECTORY": self.folder, "START_WORKFLOWS_PAUSE": "0",
                 "START_WORKFLOWS_API": api or f"http://127.0.0.1:{self.forge.server_port}"})
        self.assertNotIn(TOKEN, done.stdout + done.stderr)
        self.assertNotIn("Traceback", done.stderr)
        return done

    def test_starts_each_in_order_on_its_branch(self):
        self.write("targets", "# a comment\n\nme/one land.yml\n  me/one watch.yaml   release/2 \n")
        self.forge.plan = {start("me/one", "land.yml"): [(200, {"workflow_run_id": 1})],
                           start("me/one", "watch.yaml"): [(204, None)]}
        done = self.run_it()
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(self.forge.seen, [
            ("POST", start("me/one", "land.yml"), {"ref": "main"}, f"Bearer {TOKEN}"),
            ("POST", start("me/one", "watch.yaml"), {"ref": "release/2"}, f"Bearer {TOKEN}")])

    def test_one_refusal_does_not_stop_the_next_and_is_not_repeated(self):
        for status in (401, 403, 404, 422):
            with self.subTest(status=status):
                self.forge.seen.clear()
                self.write("targets", "me/one a.yml\nme/two b.yml\n")
                self.forge.plan = {start("me/one", "a.yml"): [(status, {})], start("me/two", "b.yml"): [(204, None)]}
                done = self.run_it()
                self.assertEqual(done.returncode, 1)
                self.assertIn("me/one a.yml: NOT started", done.stdout)
                self.assertIn("me/two b.yml: started", done.stdout)
                self.assertEqual(len(self.forge.seen), 2)

    def test_a_server_error_is_tried_again(self):
        self.write("targets", "me/one a.yml\n")
        self.forge.plan = {start("me/one", "a.yml"): [(502, None), (503, None), (204, None)]}
        self.assertEqual(self.run_it().returncode, 0)
        self.assertEqual(len(self.forge.seen), 3)

    def test_it_gives_up_on_a_server_that_stays_down(self):
        self.write("targets", "me/one a.yml\n")
        self.forge.plan = {start("me/one", "a.yml"): [(502, None)]}
        self.assertEqual(self.run_it().returncode, 1)
        self.assertEqual(len(self.forge.seen), 4)
        done = self.run_it(api="http://127.0.0.1:1")
        self.assertEqual(done.returncode, 1)
        self.assertIn("could not be reached", done.stdout)

    def test_a_redirect_is_a_failure_and_the_token_does_not_follow_it(self):
        self.write("targets", "me/old a.yml\n")
        for status in (301, 302, 307, 308):
            with self.subTest(status=status):
                self.forge.seen.clear()
                self.forge.plan = {start("me/old", "a.yml"): [(status, None)], "/moved": [(204, None)]}
                done = self.run_it()
                self.assertEqual(done.returncode, 1)
                self.assertIn("renamed or moved", done.stdout)
                self.assertNotIn("/moved", [path for _, path, _, _ in self.forge.seen])

    def test_a_bad_line_stops_everything_before_anything_starts(self):
        for line in ("me/one", "one a.yml", "me/one a.txt", "me/one ../a.yml", "me/.. a.yml", "me/one/x a.yml",
                     "me/one a.yml main extra", "me/one a.yml -x", "me/one a.yml?x=1", "https://x/me/one a.yml"):
            with self.subTest(line=line):
                self.write("targets", f"me/good ok.yml\n{line}\n")
                done = self.run_it()
                self.assertEqual(done.returncode, 2)
                self.assertIn("line 2", done.stderr)
                self.assertNotIn(line, done.stderr)
        self.assertEqual(self.forge.seen, [])

    def test_not_set_up(self):
        for name, text in (("targets", ""), ("targets", "# nothing\n"), ("github-token", "\n"), ("github-token", "two words")):
            with self.subTest(name=name, text=text):
                self.write("targets", "me/one a.yml\n")
                self.write("github-token", TOKEN)
                self.write(name, text)
                self.assertEqual(self.run_it().returncode, 2)
        self.write("github-token", TOKEN)
        os.remove(os.path.join(self.folder, "targets"))
        self.assertEqual(self.run_it().returncode, 2)
        self.assertEqual(self.forge.seen, [])

    def test_check_only_reads(self):
        self.write("targets", "me/one a.yml\nme/one b.yml\n")
        self.forge.plan = {"/repos/me/one/actions/workflows/a.yml": [(200, {"state": "active"})],
                           "/repos/me/one/actions/workflows/b.yml": [(200, {"state": "disabled_manually"})]}
        done = self.run_it("--check")
        self.assertEqual(done.returncode, 1)
        self.assertIn(EXPIRY, done.stdout)
        self.assertIn("a.yml: there and switched on", done.stdout)
        self.assertIn("b.yml: state disabled_manually", done.stdout)
        self.assertEqual({method for method, *_ in self.forge.seen}, {"GET"})
        self.write("targets", "me/one a.yml\n")
        self.assertEqual(self.run_it("--check").returncode, 0)

    def test_check_shows_the_expiry_once_even_when_the_first_cannot_be_read(self):
        self.write("targets", "me/gone a.yml\nme/one b.yml\nme/one c.yml\n")
        self.forge.plan = {f"/repos/me/one/actions/workflows/{file}": [(200, {"state": "active"})] for file in ("b.yml", "c.yml")}
        self.forge.silent = {"/repos/me/gone/actions/workflows/a.yml"}
        done = self.run_it("--check")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(done.stdout.count(EXPIRY), 1)
        self.forge.silent = set(self.forge.plan) | self.forge.silent
        self.assertIn("token expires: no date given", self.run_it("--check").stdout)

    def test_an_unknown_argument_starts_nothing(self):
        self.write("targets", "me/one a.yml\n")
        self.assertEqual(self.run_it("--chekc").returncode, 2)
        self.assertEqual(self.forge.seen, [])


if __name__ == "__main__":
    unittest.main()
