#!/usr/bin/env python3
"""Tests for the Claude Code footer: roles/editors/files/claude-statusline, the
footer part of claude-settings-merge, and the claude_footer_links defaults.

Runs the status line as Claude Code would (JSON on stdin, environment,
transcript on disk) and checks what each row says, with colors and OSC 8 link
wrappers stripped. Needs bash, jq and git, as the hosts do.
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

import yaml

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
STATUSLINE = os.path.join(ROOT, "roles", "editors", "files", "claude-statusline")
MERGE = os.path.join(ROOT, "roles", "editors", "files", "claude-settings-merge")
DEFAULTS = os.path.join(ROOT, "roles", "editors", "defaults", "main.yml")
ANSI = re.compile(r"\x1b\[[0-9;]*m")
OSC8 = re.compile(r"\x1b\]8;;([^\x1b]*)\x1b\\")
failures = []


def check(name, ok, detail=""):
    if not ok:
        failures.append(f"{name}{': ' + detail if detail else ''}")


def render(payload, env=None, raw=False):
    base = {"PATH": os.environ.get("PATH", ""), "HOME": os.environ.get("HOME", "/tmp"), "TERM": "xterm-256color",
            "CLAUDE_CODE_ENTRYPOINT": "cli"}
    base.update(env or {})
    stdin = payload if isinstance(payload, str) else json.dumps(payload)
    out = subprocess.run(["bash", STATUSLINE], input=stdin, capture_output=True, text=True, env=base, timeout=20)
    check(f"exit 0 for {stdin[:40]!r}", out.returncode == 0, out.stderr.strip())
    if raw:
        return out.stdout
    return OSC8.sub("", ANSI.sub("", out.stdout)).splitlines()


def links(stdout):
    return [u for u in OSC8.findall(stdout) if u]


def git(repo, *args):
    subprocess.run(["git", "-C", repo, "-c", "user.name=t", "-c", "user.email=t@example.invalid", *args],
                   check=True, capture_output=True)


with tempfile.TemporaryDirectory() as tmp:
    # A repo with one of each: staged, modified, untracked.
    repo = os.path.join(tmp, "repo")
    os.makedirs(repo)
    git(repo, "init", "-q", "-b", "main")
    for name in ("a", "b"):
        with open(os.path.join(repo, name), "w") as fh:
            fh.write("1\n")
    git(repo, "add", "a", "b")
    git(repo, "commit", "-q", "-m", "init")
    with open(os.path.join(repo, "a"), "w") as fh:
        fh.write("2\n")
    with open(os.path.join(repo, "s"), "w") as fh:
        fh.write("new\n")
    git(repo, "add", "s")
    with open(os.path.join(repo, "u"), "w") as fh:
        fh.write("untracked\n")

    transcript = os.path.join(tmp, "t.jsonl")
    with open(transcript, "w") as fh:
        for entry in (
            {"type": "user", "origin": {"kind": "human"}, "promptSource": "typed", "message": {"content": "hi"}},
            {"type": "user", "origin": {"kind": "human"}, "promptSource": "sdk", "clientPlatform": "android",
             "message": {"content": "from the phone"}},
            # Neither may change the answer: a meta turn, and a peer's message.
            {"type": "user", "isMeta": True, "origin": {"kind": "human"}, "message": {"content": "meta"}},
            {"type": "user", "origin": {"kind": "peer"}, "message": {"content": "peer"}},
        ):
            fh.write(json.dumps(entry, separators=(",", ":")) + "\n")

    full = {
        "cwd": repo, "transcript_path": transcript, "session_name": "box/term · Fix the footer",
        "model": {"id": "claude-opus-5-5", "display_name": "Opus 5.5"}, "effort": {"level": "xhigh"},
        "workspace": {"current_dir": repo, "project_dir": repo, "added_dirs": [],
                      "repo": {"host": "github.com", "owner": "lentago", "name": "kalmia"}},
        "pr": {"number": 422, "url": "https://github.com/lentago/kalmia/pull/422", "review_state": "changes_requested"},
        "cost": {"total_cost_usd": 12.3456, "total_duration_ms": 4512345, "total_api_duration_ms": 1234567,
                 "total_lines_added": 582, "total_lines_removed": 2},
        "context_window": {"total_input_tokens": 241002, "context_window_size": 1000000,
                           "used_percentage": 61.4, "remaining_percentage": 38.6},
        "exceeds_200k_tokens": True,
        "prompt_cache": {"warm": True, "expires_at": 4102444800},
        "rate_limits": {"five_hour": {"used_percentage": 83, "resets_at": 4102444800},
                        "seven_day": {"used_percentage": 61, "resets_at": 4102444800}},
    }
    rc = {"CLAUDE_CODE_BRIDGE_SESSION_ID": "session_01TEST", "ALACRITTY_WINDOW_ID": "1"}
    rows = render(full, rc)
    check("three rows", len(rows) == 3, repr(rows))
    where, session, meters = (rows + ["", "", ""])[:3]
    for want in ("lentago/kalmia", "⎇ main", "+1", "~1", "?1", "PR #422 changes requested"):
        check(f"where row shows {want!r}", want in where, where)
    for want in ("box/term · Fix the footer", "term·alacritty", "⇄ RC", "↩ phone (android)"):
        check(f"session row shows {want!r}", want in session, session)
    for want in ("[Opus 5.5 · xhigh]", "ctx 61% · 241k", "1.0M max", ">200k", "cache ", "5h 83%", "7d 61%",
                 "$12.35", "1h15m", "(api 20m)", "+582", "−2"):
        check(f"meters row shows {want!r}", want in meters, meters)
    urls = links(render(full, rc, raw=True))
    for want in ("https://github.com/lentago/kalmia", "https://github.com/lentago/kalmia/pull/422",
                 "https://claude.ai/code/session_01TEST"):
        check(f"links to {want}", want in urls, repr(urls))

    # Remote Control off, the last turn typed here, inside tmux.
    with open(transcript, "a") as fh:
        fh.write(json.dumps({"type": "user", "origin": {"kind": "human"}, "promptSource": "typed",
                             "message": {"content": "back at the desk"}}, separators=(",", ":")) + "\n")
    session = render(full, {"TMUX": "/tmp/tmux,1,0", "TERM_PROGRAM": "tmux", "ALACRITTY_WINDOW_ID": "1"})[1]
    check("RC off when the bridge variable is unset", "RC off" in session and "⇄ RC" not in session, session)
    check("no client mark for a turn typed here", "↩" not in session, session)
    check("tmux named plainly", "term·tmux" in session and "alacritty" not in session, session)

    # The same turn written as spaced JSON, keys in another order.
    with open(transcript, "a") as fh:
        fh.write(json.dumps({"clientPlatform": "web_claude_ai", "origin": {"kind": "human"}, "type": "user",
                             "message": {"content": "from a browser"}}) + "\n")
    session = render(full)[1]
    check("client found in spaced JSON", "↩ web" in session, session)

    # Hostile values: escape sequences in text, an expression where a number belongs.
    marker = os.path.join(tmp, "pwned")
    hostile = dict(full, session_name="ok\x1b]52;c;aGk=\x07title\u009b31m",
                   cwd=repo + "\x1b[2J", context_window={"used_percentage": 5, "total_input_tokens": f"a[$(touch {marker})]"},
                   cost={"total_cost_usd": 1, "total_lines_added": f"x[$(touch {marker})]"})
    hostile["workspace"] = dict(full["workspace"], current_dir=repo + "\x1b[2J")
    raw = render(hostile, rc, raw=True)
    bad = [c for c in ("\x07", "\x1b]52", "\x1b[2J", "\u009b") if c in raw]
    check("control characters stripped from displayed values", not bad, repr(bad))
    check("title still shown without them", "ok]52;c;aGk=title31m" in OSC8.sub("", ANSI.sub("", raw)), repr(raw[:200]))
    check("no arithmetic evaluation of payload strings", not os.path.exists(marker))

    clean = os.path.join(tmp, "clean")
    os.makedirs(clean)
    git(clean, "init", "-q", "-b", "trunk")
    git(clean, "commit", "-q", "--allow-empty", "-m", "init")
    where = render({"cwd": clean})[0]
    check("clean tree marked", "⎇ trunk" in where and "✓" in where, where)

    other = render({}, {"CLAUDE_CODE_ENTRYPOINT": "claude-vscode"})
    check("empty payload: where and session rows only", len(other) == 2, repr(other))
    check("surface from the entrypoint", other[1:] and other[1].startswith("vscode"), repr(other))
    check("garbage input still renders", len(render("not json")) == 2)
    meters = render({"prompt_cache": {"warm": True, "expires_at": 4102444800}})
    check("no leading separator when the meters row starts later",
          len(meters) == 3 and meters[2].startswith("cache "), repr(meters))

    # ── settings merge ───────────────────────────────────────────────────────
    footer_links = yaml.safe_load(open(DEFAULTS))["claude_footer_links"]
    settings = os.path.join(tmp, "settings.json")

    def merge(*extra, env=None):
        e = dict(os.environ, KALMIA_LINKS=json.dumps(footer_links), **(env or {}))
        return subprocess.run([sys.executable, MERGE, "--settings", settings, *extra],
                              capture_output=True, text=True, env=e)

    args = ("--statusline", "bash /home/u/.claude/statusline-command.sh", "--footer-links-env", "KALMIA_LINKS")
    out = merge(*args)
    data = json.load(open(settings))
    check("merge adds the status line", data.get("statusLine") == {
        "type": "command", "command": "bash /home/u/.claude/statusline-command.sh", "refreshInterval": 2}, repr(data))
    check("merge adds the link badges", data.get("footerLinksRegexes") == footer_links)
    check("merge reports the change", out.stdout.startswith("changed"), out.stdout)
    check("no Remote Control or hooks without --hook", "remoteControlAtStartup" not in data and "hooks" not in data,
          repr(data))
    check("second run is a no-op", merge(*args).stdout.strip() == "ok")

    mine = {"statusLine": {"type": "command", "command": "~/mine.sh"}, "footerLinksRegexes": []}
    json.dump(mine, open(settings, "w"))
    merge(*args)
    check("a status line set another way stays", json.load(open(settings)) == mine)

    out = merge("--footer-links-env", "KALMIA_NOPE")
    check("missing links variable fails", out.returncode != 0 and json.load(open(settings)) == mine, out.stderr)

    # ── link patterns, matched by JavaScript as Claude Code matches them ────
    text = ("See lentago/kalmia#421, drosera#169, .github#404, tool#12, anthropics/claude-code#999, "
            "docs/x.md#3, a/b/docs/y#4, foo-kalmia#5 and `kalmia#430`.")
    want = ["https://github.com/lentago/kalmia/issues/421", "https://github.com/anthropics/claude-code/issues/999",
            "https://github.com/lentago/drosera/issues/169", "https://github.com/lentago/.github/issues/404",
            "https://github.com/lentago/kalmia/issues/430"]
    js = r"""
const [rules, text] = JSON.parse(require("fs").readFileSync(0, "utf8"));
const out = [];
for (const r of rules) {
  for (const m of text.matchAll(new RegExp(r.pattern, "g"))) {
    out.push(r.url.replace(/\{(\w+)\}/g, (_, k) => encodeURIComponent(m.groups[k])));
  }
}
console.log(JSON.stringify(out));
"""
    if shutil.which("node"):
        out = subprocess.run(["node", "-e", js], input=json.dumps([footer_links, text]),
                             capture_output=True, text=True)
        check("node runs the link patterns", out.returncode == 0, out.stderr.strip())
        found = json.loads(out.stdout or "[]")
    else:  # no node: Python's re, with JavaScript's (?<name> rewritten. A weaker check.
        print("note: node not found, link patterns checked with Python's re", file=sys.stderr)
        found = []
        for entry in footer_links:
            pattern = re.sub(r"\(\?<(?=\w)", "(?P<", entry["pattern"])
            for m in re.finditer(pattern, text, re.ASCII):
                found.append(re.sub(r"\{(\w+)\}", lambda g: m.group(g.group(1)), entry["url"]))
    check("link patterns match refs and skip paths", found == want, f"got {found}")

if failures:
    print("claude-footer:", *failures, sep="\n  - ")
    sys.exit(1)
print("ok: claude-footer")
