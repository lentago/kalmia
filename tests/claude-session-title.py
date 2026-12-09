#!/usr/bin/env python3
"""Tests for roles/editors/files/claude-session-title.

Runs the hook as Claude Code would (JSON on stdin, environment, transcript on
disk) against a throwaway HOME, and checks the title it asks for.
"""
import json
import os
import subprocess
import sys
import tempfile

HOOK = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "roles", "editors", "files", "claude-session-title")
failures = []


def run(home, event, session_id, transcript, entrypoint="cli", session_title=None, host="box"):
    hook = {"hook_event_name": event, "session_id": session_id, "transcript_path": transcript}
    if session_title:
        hook["session_title"] = session_title
    env = {"HOME": home, "PATH": os.environ.get("PATH", ""), "CLAUDE_HOST_LABEL": host}
    if os.environ.get("XDG_CONFIG_HOME"):
        env["XDG_CONFIG_HOME"] = os.environ["XDG_CONFIG_HOME"]
    if entrypoint is not None:
        env["CLAUDE_CODE_ENTRYPOINT"] = entrypoint
    out = subprocess.run([sys.executable, HOOK], input=json.dumps(hook), capture_output=True, text=True, env=env, check=True)
    if not out.stdout.strip():
        return None
    return json.loads(out.stdout)["hookSpecificOutput"]["sessionTitle"]


def append(transcript, *entries):
    with open(transcript, "a") as fh:
        for entry in entries:
            fh.write(json.dumps(entry) + "\n")


def check(name, got, want):
    if got != want:
        failures.append(f"{name}: got {got!r}, want {want!r}")


with tempfile.TemporaryDirectory() as home:
    t = os.path.join(home, "s1.jsonl")
    append(t, {"type": "user", "message": "hi"})
    # Before Claude has titled the session, the hook must not name it: a hook
    # title would stop automatic titling for good.
    check("no title yet", run(home, "UserPromptSubmit", "s1", t), None)
    append(t, {"type": "ai-title", "aiTitle": "Fix the RC defaults"})
    check("prefixes the ai-title", run(home, "UserPromptSubmit", "s1", t), "box/term · Fix the RC defaults")
    append(t, {"type": "custom-title", "customTitle": "box/term · Fix the RC defaults"})
    check("leaves its own title alone", run(home, "UserPromptSubmit", "s1", t, session_title="box/term · Fix the RC defaults"), None)
    check("relabels a session resumed elsewhere",
          run(home, "SessionStart", "s1", t, entrypoint="claude-vscode", session_title="box/term · Fix the RC defaults"),
          "box/vscode · Fix the RC defaults")

    t2 = os.path.join(home, "s2.jsonl")
    append(t2, {"type": "custom-title", "customTitle": "deploy-fix"})
    check("prefixes a name someone gave", run(home, "SessionStart", "s2", t2, session_title="deploy-fix"), "box/term · deploy-fix")

    t3 = os.path.join(home, "s3.jsonl")
    append(t3, {"type": "custom-title", "customTitle": "box/kalmia-standing"})
    check("keeps a host-qualified name", run(home, "SessionStart", "s3", t3, session_title="box/kalmia-standing"), None)

    t3b = os.path.join(home, "s3b.jsonl")
    append(t3b, {"type": "custom-title", "customTitle": "feature/auth"})
    check("a slash is not a host", run(home, "SessionStart", "s3b", t3b, session_title="feature/auth"), "box/term · feature/auth")
    check("another host's prefix is a name, not ours",
          run(home, "SessionStart", "s3c", t3b, session_title="otherbox/term · x"), "box/term · otherbox/term · x")

    t4 = os.path.join(home, "s4.jsonl")
    append(t4, {"type": "ai-title", "aiTitle": "Wall pane"})
    check("vscode surface", run(home, "UserPromptSubmit", "s4", t4, entrypoint="claude-vscode"), "box/vscode · Wall pane")
    check("sdk surface", run(home, "UserPromptSubmit", "s4b", t4, entrypoint="sdk-cli"), "box/sdk · Wall pane")

    # Claude Desktop: its own record says whether the session was started from
    # the phone or the web (remoteControlSpawn) or by a claude.ai Project.
    records = os.path.join(home, ".config", "Claude", "claude-code-sessions", "acct", "org")
    os.makedirs(records)
    for rid, cli, spawn in [("local_a", "d1", None),
                            ("local_b", "d2", {"ccrSessionId": "cse_x", "rcChild": False}),
                            ("local_c", "d3", {"ccrSessionId": "cse_y", "projectThreadChild": True})]:
        rec = {"sessionId": rid, "cliSessionId": cli}
        if spawn:
            rec["remoteControlSpawn"] = spawn
        with open(os.path.join(records, rid + ".json"), "w") as fh:
            json.dump(rec, fh)
    for sid, want in [("d1", "desktop"), ("d2", "remote"), ("d3", "project")]:
        check(f"desktop record → {want}", run(home, "UserPromptSubmit", sid, t4, entrypoint="claude-desktop"), f"box/{want} · Wall pane")

    # Incremental reads: a title written after the last run is still seen.
    t5 = os.path.join(home, "s5.jsonl")
    append(t5, {"type": "user", "message": "x"})
    check("nothing yet", run(home, "UserPromptSubmit", "s5", t5), None)
    append(t5, {"type": "ai-title", "aiTitle": "Later title"})
    check("sees a later ai-title", run(home, "UserPromptSubmit", "s5", t5), "box/term · Later title")

    # Fails open: bad input prints nothing and exits 0.
    bad = subprocess.run([sys.executable, HOOK], input="not json", capture_output=True, text=True, env={"HOME": home})
    check("fails open", (bad.returncode, bad.stdout), (0, ""))

# A renamed host (kalmia's host_renames): titles under the old name move to the new one.
with tempfile.TemporaryDirectory() as home:
    t = os.path.join(home, "r.jsonl")
    append(t, {"type": "ai-title", "aiTitle": "Fix the RC defaults"})
    check("no renames file: an old prefix is someone else's",
          run(home, "UserPromptSubmit", "r1", t, session_title="oldbox/term · Fix the RC defaults"),
          "box/term · oldbox/term · Fix the RC defaults")
    os.makedirs(os.path.join(home, ".config", "claude-session-title"))
    with open(os.path.join(home, ".config", "claude-session-title", "host-renames.json"), "w") as fh:
        json.dump({"OldBox": "box", "elsewhere-old": "elsewhere"}, fh)
    check("moves its own title to the new name",
          run(home, "UserPromptSubmit", "r2", t, session_title="oldbox/term · Fix the RC defaults"), "box/term · Fix the RC defaults")
    check("moves a standing name to the new name",
          run(home, "UserPromptSubmit", "r3", t, session_title="OldBox/lentago-director"), "box/lentago-director")
    check("another machine's old name is still a name",
          run(home, "UserPromptSubmit", "r4", t, session_title="elsewhere-old/kalmia-standing"), "box/term · elsewhere-old/kalmia-standing")
    check("the new name is left alone", run(home, "UserPromptSubmit", "r5", t, session_title="box/kalmia-standing"), None)
    os.environ["XDG_CONFIG_HOME"] = os.path.join(home, "elsewhere")  # the role writes ~/.config regardless
    check("found under ~/.config whatever XDG_CONFIG_HOME says",
          run(home, "UserPromptSubmit", "r7", t, session_title="oldbox/term · y"), "box/term · y")
    del os.environ["XDG_CONFIG_HOME"]
    with open(os.path.join(home, ".config", "claude-session-title", "host-renames.json"), "w") as fh:
        fh.write("not json")
    check("a broken renames file is ignored", run(home, "UserPromptSubmit", "r6", t, session_title="box/term · x"), None)

# claude-settings-merge: adds what is missing, keeps what is there, idempotent.
MERGE = os.path.join(os.path.dirname(HOOK), "claude-settings-merge")
with tempfile.TemporaryDirectory() as d:
    settings, desktop = os.path.join(d, ".claude", "settings.json"), os.path.join(d, "desktop.json")
    os.makedirs(os.path.dirname(settings))
    with open(settings, "w") as fh:
        json.dump({"model": "opus", "hooks": {"UserPromptSubmit": [{"hooks": [{"type": "command", "command": "/x/heartbeat"}]}]}}, fh)
    with open(desktop, "w") as fh:
        json.dump({"preferences": {"other": 1}}, fh)

    def merge():
        return subprocess.run([sys.executable, MERGE, "--settings", settings, "--hook", "/h/cst", "--desktop-config", desktop],
                              capture_output=True, text=True, check=True).stdout

    check("merge reports a change", "changed" in merge(), True)
    s, dsk = json.load(open(settings)), json.load(open(desktop))
    check("RC on", s.get("remoteControlAtStartup"), True)
    check("other settings kept", s.get("model"), "opus")
    check("existing hook kept", s["hooks"]["UserPromptSubmit"][0]["hooks"][0]["command"], "/x/heartbeat")
    check("hook added once per event", [len(s["hooks"][e]) for e in ("UserPromptSubmit", "SessionStart")], [2, 1])
    check("desktop default on", dsk["preferences"], {"other": 1, "ccRemoteControlDefaultEnabled": True})
    check("merge is idempotent", merge().strip(), "ok")
    s["remoteControlAtStartup"] = False
    with open(settings, "w") as fh:
        json.dump(s, fh)
    merge()
    check("a user's off stays off", json.load(open(settings))["remoteControlAtStartup"], False)
    with open(settings, "w") as fh:
        json.dump({"hooks": ["odd"]}, fh)
    odd = subprocess.run([sys.executable, MERGE, "--settings", settings, "--hook", "/h/cst"], capture_output=True, text=True)
    check("an odd hooks shape is refused, file untouched",
          (odd.returncode != 0, "leaving the file alone" in odd.stderr, json.load(open(settings))), (True, True, {"hooks": ["odd"]}))
    with open(settings, "w") as fh:
        json.dump({}, fh)
    merge()
    check("missing desktop config is skipped",
          subprocess.run([sys.executable, MERGE, "--settings", settings, "--hook", "/h/cst", "--desktop-config", os.path.join(d, "nope.json")],
                         capture_output=True, text=True, check=True).stdout.strip(), "ok")

if failures:
    print("claude-session-title:", *failures, sep="\n  - ")
    sys.exit(1)
print("ok: claude-session-title")
