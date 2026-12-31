# minecraft-java — Java Edition server for the LAN (LXC 131, pve3)

A Minecraft Java Edition server for the household's Java clients (#491). The
two editions don't mix: a Java client can't join the Bedrock server
([`minecraft-lan`](minecraft-lan.md), LXC 125), and the Bedrock tablets can't
join this one.

**How clients join: add it as a server.** In Minecraft Java Edition,
**Multiplayer → Add Server**, server address `192.168.139.41`. The client has
to run the server's version (`minecraft_java_version`, 26.4.1 today): pick it
under **Installations** in the launcher. A dedicated server never shows up
under "LAN worlds" by itself; only a game opened with **Open to LAN** does.

| | |
|---|---|
| Guest | LXC 131 `minecraft-java`, pve3, 192.168.139.41, Debian 12, 4c / 6 GiB / 24 GB |
| Defined in | [`terraform/minecraft-java.tf`](../terraform/minecraft-java.tf) (CI apply-on-merge) |
| Provisioned by | `minecraft-java.yml` + the `minecraft_java` role |
| Server | `/opt/minecraft/server.jar` → `jars/server-<version>.jar`; `/opt/minecraft/jre` → `jre-<version>`; user `minecraft`; `minecraft-java.service` |
| World and settings | `/opt/minecraft/data`: `world/`, `server.properties`, `ops.json`, `logs/` |
| Port | TCP 25565. LAN only (nothing is forwarded) |

**Why pve3 and not beside the Bedrock server on pve4.** The server's tick loop
runs on one thread and lags when it has to wait for a core. pve4 has the memory
but its cores are the busy ones: the stream encoder, the agent workers and two
CI runners. pve3 runs Home Assistant and one CI runner and is otherwise idle.
Home Assistant keeps its share there: this guest is capped at four of pve3's
six cores and carries the same CPU weight as VM 100 (`cpu_units` 100, where
the CI runner has 50), so when both are busy Home Assistant still gets its two.

## The world

One persistent world, in `/opt/minecraft/data/world`. The server creates it on
its first start, from a random seed. Nothing announces or replaces it: unlike
the Bedrock server, this one is for playing, not for showing the published
builds.

The world exists only in this guest. Two things protect it:

- **Backups.** `guests-weekly` takes the whole guest every Sunday. The dump is
  a snapshot of a running server, not coordinated with a world save: a chunk
  being written at that moment can come back damaged, and anything since the
  last autosave is missing. It is the fallback for a lost guest. The stop-first
  copy below is the only one sure to be consistent, so take it before anything
  risky (an upgrade, a rebuild). To restore the world alone from a dump,
  restore it to a spare VMID and copy `data/world` across with the server
  stopped.
- **The destroy guard.** The resource carries `prevent_destroy`, so a plan that
  would replace the guest fails instead of deleting it
  ([`terraform/README.md`](../terraform/README.md), § Destroy guards).

To copy the world by hand, stop the server first so the files are complete:

```bash
ssh root@pve3 "pct exec 131 -- sh -c 'systemctl stop minecraft-java && tar -C /opt/minecraft/data -czf /root/world-\$(date +%F).tar.gz world; systemctl start minecraft-java'"
```

## Settings

The role owns these `server.properties` lines (`minecraft_java_properties`);
the server writes the rest with its defaults:

- **Survival, easy, 8 players.** An operator can change the first two for a
  running world from the console or in the game (`gamemode`, `difficulty`).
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
guest.

## Console

The server's stdin is a FIFO, so commands can be written to it and replies
read from the journal:

```bash
echo "list" > /run/minecraft/console
journalctl -u minecraft-java -n 20 --no-pager
```

`systemctl stop minecraft-java` sends `stop`, which saves the world, and waits
for the server to exit. A server that dies is started again after ten seconds.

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
4. Copy the world (above), then re-run the playbook while nobody is playing.
   The new jar lands beside the old one and the server restarts on it with the
   same world.

A newer server upgrades the world's format when it opens it, and an older
server can't read it afterwards. To go back, restore the copy from step 4.

## Build / rebuild

1. **Firewalla reservation.** `192.168.139.41` is inside the DHCP pool, so the
   guest's pinned MAC (`BC:24:11:9B:FF:32`) is reserved to it on the Firewalla:
   the `hosts2` file and the redis `ipAllocation` policy, both set 2026-12-31.
   New-device quarantine is off, so the new MAC reaches the internet at once.
2. **Guest:** merged `terraform/minecraft-java.tf` creates the CT on pve3. It
   has no bind mount, so nothing goes in the mount hook's allowlist.
3. **Provision**, on the container:

   ```bash
   ssh root@pve3 "pct exec 131 -- env LC_ALL=C.UTF-8 bash -lc '
     apt-get update && apt-get install -y git ansible
     if [ -d /opt/kalmia ]; then git -C /opt/kalmia pull --ff-only; else git clone https://github.com/lentago/kalmia /opt/kalmia; fi
     cd /opt/kalmia && ansible-playbook -i inventory/hosts.yml minecraft-java.yml'"
   ```

   A changed setting or version restarts the server, so run it while nobody is
   playing (`echo list > /run/minecraft/console`).
4. **Check:** the play waits for TCP 25565 and prints the server's start lines
   from the journal. From the LAN, a Java client that has added the server
   shows it in the list with its version and the MOTD `Home server (Java)`.

A rebuild from the template starts a **new world**. To keep the old one,
restore the guest from its latest dump instead, or copy `data/world` out first
and back in with the server stopped.
