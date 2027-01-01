#!/usr/bin/env python3
"""Play the Java world announced on pub.lan (kalmia #494, docs/minecraft-java.md).

Each Java server follows one announcement (ANNOUNCE_URL, JSON), named for its own hostname. It
names a published world and how it is played:
  {"slug": "Some-World", "title": "Some World", "file": "Some-World.zip", "sha256": "<64 hex>",
   "gamemode": "creative", "difficulty": "peaceful"}
or sends the server back to the guest's own world:
  {"own": true}
The zip sits next to the announcement and holds a world folder's contents, level.dat at its top.
A new world (by slug and hash) is downloaded, checked against the hash and unpacked into
data/<slug>-<hash[:8]>, beside the guest's own world (data/world), which this script never
writes. Earlier copies are kept, so going back to one resumes where it was left. Nothing
prunes them, so a world is only downloaded while RESERVE stays free on the disk the worlds
share: a full disk would break the running world's saves.

The hash and the zip come over the same plain-HTTP channel. The check catches a partial or
corrupted download. It is no defence against someone who can write to pub.lan: whoever can
write the announcement chooses the world.

What the server plays is four lines of server.properties: level-name, motd, gamemode and
difficulty. This script is their only writer. The guest's own world takes them from OWN_WORLD
(own-world.json, written by the role).

With no announcement (none published, pub.lan down, the share behind it missing) a server that
plays a published world keeps playing it: a missing file is never an instruction. A server on
its own world keeps that too, and picks up a changed own-world.json.

A change waits while anyone is on the server: it is made on a tick when the console `list`
confirms zero players, and an unknown count keeps it pending. A stopped server is set up for
the world and left stopped, so a stop-first copy of a world is never interrupted.

Run by minecraft-java-sync.timer. Prints "playing ...", "switched to ...", "waiting ...",
"set to play ..." or "no announcement ...".
"""
import fcntl
import hashlib
import json
import os
import pwd
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
import zipfile
from datetime import datetime
from pathlib import Path

URL = os.environ.get("ANNOUNCE_URL", "")
HOME = Path(os.environ.get("MINECRAFT_HOME", "/opt/minecraft"))
USER = os.environ.get("MINECRAFT_USER", "minecraft")
DATA = HOME / "data"
PROPS, STATE, OWN_WORLD = DATA / "server.properties", HOME / "sync-state.json", HOME / "own-world.json"
OWN_LEVEL = "world"  # the server's default level-name: the guest's own world
SERVICE = "minecraft-java.service"
CONSOLE = Path(os.environ.get("MINECRAFT_CONSOLE", "/run/minecraft/console"))
PLAYERS_RE = re.compile(r"There are ([0-9]+) of a max of [0-9]+ players online\b")
KEYS = ("level-name", "motd", "gamemode", "difficulty")
GAMEMODES = ("survival", "creative", "adventure", "spectator")
DIFFICULTIES = ("peaceful", "easy", "normal", "hard")
# The server rewrites server.properties as a Java properties file and escapes ":", "=", "#" and
# "!" in values. A title holding one would read back different from what was written, so the
# announcement may not carry them. The MOTD also has a length limit of its own.
TITLE_RE = re.compile(r"[A-Za-z0-9 ',.()&-]{1,59}")
# Kept free on the worlds' disk after a download and after unpacking it. Published copies are
# never pruned, and the world being played has to keep saving.
RESERVE = 2 << 30


def own_target(own: dict) -> dict:
    """The four lines for the guest's own world, from own-world.json."""
    motd, mode, diff = own.get("motd", ""), own.get("gamemode", ""), own.get("difficulty", "")
    if not (isinstance(motd, str) and TITLE_RE.fullmatch(motd) and mode in GAMEMODES and diff in DIFFICULTIES):
        sys.exit(f"malformed {OWN_WORLD}: {own!r}")
    return {"level-name": OWN_LEVEL, "motd": motd, "gamemode": mode, "difficulty": diff}


def world_target(ann: dict) -> dict:
    """The four lines for an announced world. Exits on a malformed announcement."""
    slug, title, file, sha = ann.get("slug", ""), ann.get("title", ""), ann.get("file", ""), ann.get("sha256", "")
    ok = (all(isinstance(v, str) for v in (slug, title, file, sha))
          and re.fullmatch(r"[A-Za-z0-9-]{1,64}", slug) and re.fullmatch(r"[0-9a-f]{64}", sha)
          and re.fullmatch(r"[^/\\]{1,128}\.zip", file) and TITLE_RE.fullmatch(title)
          and ann.get("gamemode") in GAMEMODES and ann.get("difficulty") in DIFFICULTIES)
    if not ok:
        sys.exit(f"malformed announcement: {ann!r}")
    return {"level-name": f"{slug}-{sha[:8]}", "motd": title, "gamemode": ann["gamemode"],
            "difficulty": ann["difficulty"]}


def target(ann, own: dict, current: dict):
    """What the server should play: the four lines, or None to leave it as it is. `ann` is the
    announcement, or None when there is none to read."""
    if ann is None:
        level = current.get("level-name", OWN_LEVEL)
        return own_target(own) if level == OWN_LEVEL else None
    if "own" in ann:
        if ann != {"own": True}:  # one thing or the other: an announcement that says both says neither
            sys.exit(f"malformed announcement: {ann!r}")
        return own_target(own)
    return world_target(ann)


def decide(current: dict, want: dict, active: bool, players) -> str:
    """What to do about the four lines: "serve" (they already say so), "apply" (write them, and
    restart a running server) or "wait" (the server may have players). `players` returns an
    integer count or None when the count is unknown; it is asked only when it matters."""
    if all(current.get(k) == v for k, v in want.items()):
        return "serve"
    if not active:
        return "apply"
    return "apply" if players() == 0 else "wait"


def players_online(wait: float = 10.0):
    """Ask the console for a player count and return None if it cannot be confirmed."""
    try:
        fd = os.open(CONSOLE, os.O_WRONLY | os.O_NONBLOCK)
        try:
            since = datetime.now().strftime("%Y-%m-%d %H:%M:%S.%f")
            if os.write(fd, b"list\n") != len(b"list\n"):
                print("player count unknown: incomplete console list command")
                return None
        finally:
            os.close(fd)
    except OSError as e:
        print(f"player count unknown: console list command failed ({e})")
        return None

    deadline = time.monotonic() + wait
    while (remaining := deadline - time.monotonic()) > 0:
        try:
            result = subprocess.run(
                ["journalctl", "-u", SERVICE, "--since", since, "-o", "cat", "--no-pager"],
                capture_output=True, text=True, timeout=remaining,
            )
            if result.returncode:
                print(f"player count unknown: journalctl exited {result.returncode}: {result.stderr.strip()}")
                return None
            found = PLAYERS_RE.findall(result.stdout)
            if found:
                return int(found[-1])
        except (OSError, subprocess.TimeoutExpired, ValueError) as e:
            print(f"player count unknown: could not read the console reply ({e})")
            return None
        time.sleep(min(0.5, max(0, deadline - time.monotonic())))
    print(f"player count unknown: no recognizable console list reply within {wait:g}s")
    return None


def systemctl(*args) -> bool:
    return subprocess.run(["systemctl", *args], capture_output=True).returncode == 0


def ids():
    pw = pwd.getpwnam(USER)
    return pw.pw_uid, pw.pw_gid


def unescape(value: str) -> str:
    """A value as the server wrote it, without the backslashes of a Java properties file."""
    return re.sub(r"\\(.)", r"\1", value)


def props() -> dict:
    """server.properties as a dict; empty when the server has never written one."""
    try:
        lines = PROPS.read_text().splitlines()
    except FileNotFoundError:
        return {}
    return {k: unescape(v) for k, v in (ln.split("=", 1) for ln in lines if "=" in ln and not ln.startswith("#"))}


def set_props(values: dict):
    text = PROPS.read_text() if PROPS.exists() else ""
    for k, v in values.items():
        text, n = re.subn(rf"^{re.escape(k)}=.*$", lambda _: f"{k}={v}", text, flags=re.M)
        if not n:
            text = (text.rstrip("\n") + "\n" if text else "") + f"{k}={v}\n"
    tmp = PROPS.with_name(PROPS.name + ".tmp")
    tmp.write_text(text)
    os.chmod(tmp, 0o644)
    os.chown(tmp, *ids())
    os.replace(tmp, PROPS)


def chown_tree(path: Path):
    uid, gid = ids()
    for root, dirs, files in os.walk(path):
        os.chown(root, uid, gid)
        for n in dirs + files:
            os.chown(os.path.join(root, n), uid, gid, follow_symlinks=False)


def free_bytes(path: Path) -> int:
    return shutil.disk_usage(path).free


def need_room(size: int, what: str):
    """Stop unless `size` more bytes leave RESERVE free on the worlds' disk."""
    free = free_bytes(DATA)
    if free - size < RESERVE:
        sys.exit(f"not enough disk for {what}: it needs {size >> 20} MiB, {free >> 20} MiB are free and "
                 f"{RESERVE >> 20} MiB stay free for the worlds already here. Remove an old copy under {DATA}")


def unpack(archive: Path, dest: Path):
    """Extract a world zip (a world folder's contents) into dest, refusing anything that would
    land outside it or isn't a plain file or directory, and a world the disk has no room for."""
    with zipfile.ZipFile(archive) as z:
        need_room(sum(m.file_size for m in z.infolist()), "the announced world, unpacked")
    tmp = Path(tempfile.mkdtemp(prefix=".incoming-", dir=DATA))
    try:
        with zipfile.ZipFile(archive) as z:
            for m in z.infolist():
                kind = (m.external_attr >> 16) & 0o170000
                target_path = (tmp / m.filename).resolve()
                if kind not in (0, 0o100000, 0o040000) or not target_path.is_relative_to(tmp.resolve()):
                    sys.exit(f"refusing archive member {m.filename!r}")
                z.extract(m, tmp)
        if not (tmp / "level.dat").exists():
            sys.exit("the announced world has no level.dat at its top level")
        (tmp / "session.lock").unlink(missing_ok=True)
        os.chmod(tmp, 0o755)
        chown_tree(tmp)
        os.rename(tmp, dest)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def fetch(ann: dict, dest: Path):
    """Download the announced zip, check it against the announced hash and unpack it into dest."""
    url = urllib.parse.urljoin(URL, urllib.parse.quote(ann["file"]))
    fd, tmp = tempfile.mkstemp(prefix=".download-", dir=HOME)
    try:
        h = hashlib.sha256()
        with os.fdopen(fd, "wb") as out, urllib.request.urlopen(url, timeout=600) as r:
            # Before the download: the zip and its unpacked copy are on the disk together for a
            # moment, and a world's files barely compress. unpack() checks the exact size.
            need_room(3 * int(r.headers.get("Content-Length") or 0), "the announced world's download")
            while chunk := r.read(1 << 20):
                h.update(chunk)
                out.write(chunk)
        if h.hexdigest() != ann["sha256"]:
            sys.exit(f"{url} does not match the announced SHA-256; not playing it")
        unpack(Path(tmp), dest)
    finally:
        Path(tmp).unlink(missing_ok=True)


def announcement():
    """The announcement as a dict, or None when there is none to read."""
    if not URL:
        return None
    try:
        with urllib.request.urlopen(URL, timeout=20) as r:
            ann = json.load(r)
    except Exception as e:  # noqa: BLE001 - nothing published yet, or pub.lan unreachable
        print(f"no announcement at {URL} ({e})")
        return None
    if not isinstance(ann, dict):
        sys.exit(f"malformed announcement: {ann!r}")
    return ann


def main():
    # One sync at a time: the timer's tick and the play's own run would otherwise unpack the same
    # world and rewrite server.properties together. The second one waits, then sees the first's work.
    with open(HOME / "sync.lock", "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        sync()


def sync():
    try:
        own = json.loads(OWN_WORLD.read_text())
    except (OSError, ValueError) as e:
        sys.exit(f"cannot read {OWN_WORLD} ({e}); the role writes it")
    ann = announcement()
    current = props()
    want = target(ann, own, current)
    if want is None:
        print(f"no announcement: still playing {current.get('motd', '?')} ({current.get('level-name', '?')})")
        return
    name, title = want["level-name"], want["motd"]
    active = systemctl("is-active", "--quiet", SERVICE)
    seen = []

    def count():
        seen.append(players_online())
        return seen[-1]

    action = decide(current, want, active, count)
    if action == "serve":
        print(f"playing {title} ({name})")
        return
    if action == "wait":
        n = seen[-1]
        reason = "player count unknown" if n is None else f"{n} player(s) online"
        print(f"waiting: {title} ({name}) is next, {reason}")
        return
    if name != OWN_LEVEL and not (DATA / name).exists():
        fetch(ann, DATA / name)
    set_props(want)
    STATE.write_text(json.dumps({"level": name, "title": title, "sha256": (ann or {}).get("sha256", "")}) + "\n")
    if not active:
        print(f"set to play {title} ({name}); the server is stopped and was left stopped")
        return
    if not systemctl("restart", SERVICE):
        sys.exit(f"could not restart {SERVICE}; see journalctl -u {SERVICE}")
    print(f"switched to {title} ({name})")


if __name__ == "__main__":
    main()
