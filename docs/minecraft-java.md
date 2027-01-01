# minecraft-java — Java Edition servers for the LAN (LXC 131 and 132, pve3)

Two Minecraft Java Edition servers for the household's Java clients (#491,
#494). The two editions don't mix: a Java client can't join the Bedrock server
([`minecraft-lan`](minecraft-lan.md), LXC 125), and the Bedrock tablets can't
join these. A vanilla server plays one world at a time, so two worlds that
should both be up take two servers.

**How clients join: add each as a server.** In Minecraft Java Edition,
**Multiplayer → Add Server**, server address `192.168.139.41` or
`192.168.139.40`. The client has to run the servers' version
(`minecraft_java_version`, 26.4.1 today): pick it under **Installations** in
the launcher. A dedicated server never shows up under "LAN worlds" by itself;
only a game opened with **Open to LAN** does. Each server's line in the list
shows the name of the world it is playing.

| | |
|---|---|
| Guests | LXC 131 `minecraft-java`, 192.168.139.41, and LXC 132 `minecraft-java-2`, 192.168.139.40. Both pve3, Debian 12, 4c / 6 GiB / 24 GB |
| Defined in | [`terraform/minecraft-java.tf`](../terraform/minecraft-java.tf) (CI apply-on-merge) |
| Provisioned by | `minecraft-java.yml` + the `minecraft_java` role, the same for both, with no per-host variable |
| Server | `/opt/minecraft/server.jar` → `jars/server-<version>.jar`; `/opt/minecraft/jre` → `jre-<version>`; user `minecraft`; `minecraft-java.service` |
| Worlds and settings | `/opt/minecraft/data`: `world/` (the guest's own), one folder per published copy, `server.properties`, `ops.json`, `logs/` |
| Which world it plays | `minecraft-java-sync.timer`, from an announcement on pub.lan (below) |
| Port | TCP 25565. LAN only (nothing is forwarded) |

**Why pve3 and not beside the Bedrock server on pve4.** A server's tick loop
runs on one thread and lags when it has to wait for a core. pve4 has the memory
but its cores are the busy ones: the stream encoder, the agent workers and two
CI runners. pve3 runs Home Assistant and one CI runner and is otherwise idle.
Home Assistant keeps its share there: each guest is capped at four of pve3's
six cores and carries the same CPU weight as VM 100 (`cpu_units` 100, where
the CI runner has 50), so when all are busy Home Assistant still gets its
share. Both servers' caps together exceed the node's cores. That has not been
seen under load: nobody has played on both at once yet.

## Which world a server plays

Each guest has **a world of its own**, `/opt/minecraft/data/world`, which the
server creates on its first start on it, from a random seed. It is persistent:
nothing replaces it.

A server can play **a published world** instead. Every minute
`minecraft-java-sync` reads an announcement named for the guest's hostname,
`http://pub.lan/minecraft/java/<hostname>.json`
(`minecraft_java_announce_url`). The private build repo writes it, which keeps
world names out of this public one. It says one of two things:

```json
{"slug": "Some-World", "title": "Some World", "file": "Some-World.zip",
 "sha256": "<64 hex>", "gamemode": "creative", "difficulty": "peaceful"}
```

```json
{"own": true}
```

- **A published world.** The zip sits beside the announcement and holds a world
  folder's contents, `level.dat` at its top. The script downloads it, checks
  the SHA-256, unpacks it into `data/<slug>-<first 8 of the hash>`, and sets
  four lines of `server.properties`: `level-name`, `motd` (the title),
  `gamemode` and `difficulty`. Then it restarts the server.
- **`{"own": true}`** sends the server back to `data/world`, played as
  `minecraft_java_own_world` says (survival, easy).
- **No announcement** changes nothing. A missing file, pub.lan down and the
  share behind it unmounted all look alike, so none of them is an instruction:
  a server on a published world stays on it.

Three rules hold for every change:

- **It waits while anyone is playing.** The script asks the console for the
  player count and changes worlds only on a confirmed zero. An unknown count
  keeps the change pending. There is no override: to switch sooner, ask the
  players off, and the next tick makes the change.
- **A stopped server stays stopped.** The script sets it up for the announced
  world and leaves it down, so the stop-first copy below is never interrupted.
- **The guest's own world is never written.** Published copies are separate
  folders. Earlier copies are kept, so going back to a world resumes it where
  it was left, and a new release of a world (a new hash) starts a fresh copy.
  Nothing prunes old copies, because a copy is where the players' changes to
  that world live. Instead the script downloads a world only while 2 GiB stay
  free on the guest's disk afterwards, so old copies can't crowd out the saves
  of the world being played. When it refuses, the unit fails with
  `not enough disk`, and the server keeps playing what it had: remove a copy
  nobody wants under `/opt/minecraft/data` and the next tick goes on.

**What the hash is for.** The announcement and the zip come from pub.lan over
plain HTTP, so the SHA-256 check catches a partial or corrupted download and
nothing more. Whoever can write to that folder on the NAS share chooses what
the servers play. That is the same trust the Bedrock server's `lan.json`
already carries, and the servers are LAN only.

Only one sync runs at a time (a lock file, `/opt/minecraft/sync.lock`): the
play's own run and a timer tick that meet wait for each other.

`journalctl -u minecraft-java-sync -n 5 --no-pager` says what it decided:
`playing …`, `waiting: … is next, 2 player(s) online`, `switched to …`. The
sync script is the only writer of those four lines; the role leaves them
alone. The title may hold letters, digits, spaces and `' , . ( ) & -` only,
because the server escapes other punctuation when it rewrites the file.

## Protecting a world

A world exists only in its guest. Two things protect it:

- **Backups.** `guests-weekly` takes the whole guest every Sunday. The dump is
  a snapshot of a running server, not coordinated with a world save: a chunk
  being written at that moment can come back damaged, and anything since the
  last autosave is missing. It is the fallback for a lost guest. The stop-first
  copy below is the only one sure to be consistent, so take it before anything
  risky (an upgrade, a rebuild). To restore the world alone from a dump,
  restore it to a spare VMID and copy `data/world` across with the server
  stopped.
- **The destroy guard.** Each resource carries `prevent_destroy`, so a plan
  that would replace a guest fails instead of deleting it
  ([`terraform/README.md`](../terraform/README.md), § Destroy guards).

To copy a guest's own world by hand, stop the server first so the files are
complete. The sync leaves a stopped server stopped:

```bash
ssh root@pve3 "pct exec 131 -- sh -c 'systemctl stop minecraft-java && tar -C /opt/minecraft/data -czf /root/world-\$(date +%F).tar.gz world; systemctl start minecraft-java'"
```

While a server plays a published world, its own world is closed and can be
copied without stopping anything.

## Settings

The role owns these `server.properties` lines (`minecraft_java_properties`);
the server writes the rest with its defaults:

- **8 players.** The game mode and the difficulty come with the world (above):
  survival and easy on a guest's own world, whatever the announcement says on
  a published one. The server applies both when it starts. An operator can
  change them for a running world from the console or in the game
  (`gamemode`, `difficulty`); the next start puts the announced ones back.
- **Online mode.** Each player signs in with their own Microsoft account that
  owns Java Edition, so the guest needs the WAN. Two people can't play at once
  on one account: the second sign-in ends the first.
- **Whitelist off.** 26.4 ships with it on, which refuses every player not
  listed. Who may join is decided by who can reach the server: a device on the
  main LAN. The same decision as `minecraft-lan`'s allowlist.
- **`spawn-protection=0`.** The stock 16 lets only operators build near the
  spawn point, and a new server has no operators.
- **Both remote consoles off** (`enable-rcon`, `management-server-enabled`).
  Commands go through the FIFO below.

The server rewrites `server.properties` as a Java properties file when it
starts. It keeps the role's values, but it escapes `:`, `=`, `#` and `!`, so a
value holding one of those would change on every play. Don't use them in
`minecraft_java_properties`.

**The EULA.** The server won't start until `data/eula.txt` says `eula=true`,
which is agreement to the [Minecraft EULA](https://aka.ms/MinecraftEULA). The
role writes that line (`minecraft_java_eula`).

**Operators.** Nobody is one until the console says so. Java has no setting
that makes every player an operator, as the Bedrock server's
`default-player-permission-level` does:

```bash
ssh root@pve3 "pct exec 131 -- sh -c 'echo \"op PlayerName\" > /run/minecraft/console'"
```

Player names stay out of this repo, which is public. `ops.json` lives in the
guest, one per server, and covers every world that server plays.

## Console

The server's stdin is a FIFO, so commands can be written to it and replies
read from the journal:

```bash
echo "list" > /run/minecraft/console
journalctl -u minecraft-java -n 20 --no-pager
```

`systemctl stop minecraft-java` sends `stop`, which saves the world, and waits
for the server to exit. A server that dies is started again after ten seconds.
On LXC 132 the commands are the same with `pct exec 132`.

## Upgrading the server

Java clients don't update themselves onto a new version the way the tablets
do: the launcher keeps every installed version, so the household moves when
the pin moves.

1. Find the new version's entry in
   `https://piston-meta.mojang.com/mc/game/version_manifest_v2.json` and open
   its `url`. `downloads.server.url` is the jar, and `javaVersion.majorVersion`
   is the Java it needs.
2. Download the jar, check its SHA-1 against `downloads.server.sha1`, and take
   its SHA-256.
3. In one PR, set `minecraft_java_version`, `minecraft_java_server_url` and
   `minecraft_java_server_sha256`. If the Java version changed, set the three
   `minecraft_java_jre_*` values from Temurin's release page too.
4. Copy the world (above), then re-run the playbook on **both** guests while
   nobody is playing. The new jar lands beside the old one and each server
   restarts on it with the same world. One pin serves both, so a guest left
   behind refuses every client that has moved.

A newer server upgrades a world's format when it opens it, and an older
server can't read it afterwards. To go back, restore the copy from step 4.
Published copies are made for one server version: after a bump, the build repo
has to publish them again for the new one.

## Build / rebuild

1. **Firewalla reservation.** `192.168.139.41` and `.40` are inside the DHCP
   pool, so each guest's pinned MAC (`BC:24:11:9B:FF:32` for 131,
   `BC:24:11:5E:C7:A2` for 132) is reserved to its address on the Firewalla:
   the `hosts2` file and the redis `ipAllocation` policy, all set 2026-12-31.
   New-device quarantine is off, so a new MAC reaches the internet at once.
2. **Guest:** merged `terraform/minecraft-java.tf` creates the CTs on pve3.
   They have no bind mount, so nothing goes in the mount hook's allowlist.
3. **Provision**, on the container (131 here; the same with 132):

   ```bash
   ssh root@pve3 "pct exec 131 -- env LC_ALL=C.UTF-8 bash -lc '
     apt-get update && apt-get install -y git ansible
     if [ -d /opt/kalmia ]; then git -C /opt/kalmia pull --ff-only; else git clone https://github.com/lentago/kalmia /opt/kalmia; fi
     cd /opt/kalmia && ansible-playbook -i inventory/hosts.yml minecraft-java.yml'"
   ```

   A changed setting or version restarts the server, so run it while nobody is
   playing (`echo list > /run/minecraft/console`).
4. **Check:** the play prints what the sync decided, waits for TCP 25565 and
   prints the server's start lines from the journal. From the LAN, a Java
   client that has added the server shows it in the list with its version and
   the name of the world it plays (`Home server (Java)` on a guest's own).

A rebuild from the template starts a **new world** of the guest's own, and
downloads the announced one again as a fresh copy. To keep what was there,
restore the guest from its latest dump instead, or copy the folders under
`data/` out first and back in with the server stopped.
