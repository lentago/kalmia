# Restore bench

The restore bench ([#449](https://github.com/lentago/kalmia/issues/449)) is
the Intel NUC at `192.168.139.8`, formerly the cluster node `pve`, which left
`homelab-cluster` on 2026-12-09 (#445). Every night it restores one guest
from the backups on neptune onto a bridge with no uplink, boots it, checks that
it is healthy, times each step, publishes a receipt and destroys the copy.
Before it, no receipt in the fleet recorded a restore of the estate's own
backups.

| | |
|---|---|
| Host | `restore-bench` (`restore-bench.lan`), standalone Proxmox VE, not in the cluster |
| Hardware | NUC5i7RYB: i7-5557U (2 cores, 4 threads, Broadwell), 16 GiB, two Samsung 850 EVO 500 GB SATA SSDs |
| Installed from | `forge/restore-bench/`, an automated-install ISO |
| Configured by | `restore-bench.yml` and the `restore_bench` role |
| Drill | `restore-bench-drill.timer`, 05:15 daily, unattended; no Claude in the loop |

## Status

#449 stays open until one full rotation has published its receipts and a
failed-drill wall claim has been tested. The design is in
[the plan on the issue](https://github.com/lentago/kalmia/issues/449#issuecomment-7571640669).
The `backups.json` producer folds in the bench's fragment in a separate change
on #449.

## Layout

| Disk | Serial | Use |
|---|---|---|
| `sda`, 2.5-inch | `S2RANB0HA11603H` | OS: ext4 on LVM, 96 GiB root, 4 GiB swap, **no** `local-lvm` data pool |
| `sdb`, M.2 | `S24CNXAG707231B` | Untouched by the installer, so it still carries an old install's partitions. The `restore_bench` role wipes it once (behind a flag) and makes it one whole-disk LVM-thin pool, `drill`, the only place restores land |

Restores go to LVM-thin because every node's `local-lvm` is LVM-thin, so the
measured times are the estate's real restore path. A thin pool the drill fills
cannot reach the OS's volume group.

**Network.** The management address is on the NIC itself (`lan0`, pinned to
its MAC). The host's only bridge is `vmbr0`, with no ports and no address
(IPv6 is off on it, so not even link-local), so no bridge on the bench reaches
the LAN and a restored guest cannot reach the host. The health probes need no
network: a VM is probed through its QEMU guest agent (a virtio serial channel)
and a container through `pct exec`. Restored guest configs already say
`bridge=vmbr0` and so land on the isolated bridge. The installer always
bridges the NIC, so `first-boot.sh` rewrites `/etc/network/interfaces` on
first boot, before networking starts. Normally the layout never changes over
SSH. If the hook failed, the playbook makes the same change over SSH: it reloads
detached, behind a timer that restores the old file after four minutes unless
the play reconnects and cancels it.

## Build the install ISO

On a workstation with docker (the driver or xws):

```bash
forge/restore-bench/build-iso.sh            # writes to ~/restore-bench-iso/
```

The script:

1. Downloads `proxmox-ve_9.3-1.iso` and Proxmox's archive keyring once, and
   checks both against pinned sha256 sums.
2. In a `debian:trixie` container, installs `proxmox-auto-install-assistant`
   from the PVE repository and generates a random root password. Only the
   password's yescrypt hash goes into a rendered copy of `answer.toml`; the
   password itself is never printed or kept.
3. Runs `validate-answer`, then
   `prepare-iso --fetch-from iso --on-first-boot first-boot.sh`.
4. Writes `~/restore-bench-iso/restore-bench-proxmox-ve_9.3-1-<date>.iso`,
   mode 0600, and prints its sha256.

Nobody knows the root password. The box is reached with the SSH keys in
`answer.toml` (the driver's and xws's). If you want a console or web UI login,
set a password by hand afterwards:

```bash
ssh -t root@192.168.139.8 passwd
```

**The ISO stays off pub.lan.** It holds only the hash of a discarded password,
but pub.lan is readable from the whole LAN with directory browsing on. Write it
to a USB stick, then delete it.

## Install (at the box)

The NUC has no out-of-band management, so the first install needs someone at
it. All data on the 2.5-inch SSD is erased. The M.2 SSD is not touched by the
installer; the playbook wipes it later.

1. Write the ISO to a USB stick of 2 GB or more from the workstation, as a raw
   image. Ventoy and similar tools are untested.

   ```bash
   lsblk -d -o NAME,SIZE,MODEL,TRAN      # find the stick; it shows TRAN=usb
   sudo dd if=~/restore-bench-iso/restore-bench-proxmox-ve_9.3-1-<date>.iso \
     of=/dev/sdX bs=4M conv=fsync status=progress
   ```

2. Plug the stick, a monitor and a keyboard into the NUC, with network on the
   onboard port. Power it on and press **F10** for the boot menu. Pick the USB
   stick's **UEFI** entry. The box boots UEFI today.
3. The installer's menu shows **Automated Installation** and starts it by
   itself after 10 seconds. Nothing is asked. The install takes about 10
   minutes, then the box reboots. Don't touch the keyboard while the stick
   loads. On the first install (2026-12-09) a key pressed too early gave a GRUB
   `file /boot/… not found` error. If you see it, power-cycle, pick the UEFI
   entry again, and let the countdown run.
4. Remove the stick when the screen goes dark for the reboot, so the NUC boots
   from disk.
5. The console shows the login prompt with
   `https://192.168.139.8:8006/`. From the workstation:

   ```bash
   ssh-keygen -R 192.168.139.8 -f ~/.ssh/known_hosts
   ssh root@192.168.139.8 'hostname -f; ip -br addr; bridge link'
   ```

   Expect `restore-bench.lan`, the address on `lan0`, `vmbr0` with no
   address at all, and **no lines** from `bridge link`: no interface is a
   member of any bridge.

If the network check fails, the first-boot hook didn't apply. Its log is in
`journalctl -b -u 'proxmox-first-boot*'`. The box is then on the installer's
layout: `vmbr0` is bridged to the LAN and carries the management address, so
the isolation above does **not** hold yet. Nothing is restored in that state:
the drill refuses to run while any bridge has a physical member, and the
restore_bench playbook writes the bench layout itself when it runs. On
2026-12-09 the hook failed this way (fixed in #458): the layout was applied over
SSH instead, with `first-boot.sh before-network` and a detached `ifreload -a`,
behind a timer that would have restored the installer's file after four
minutes. The address stays on the same NIC, so the session survives.

If the install itself fails, the installer drops to a shell
(`reboot-on-error = false`). Its logs are `/tmp/auto_installer.log` and
`/tmp/fetch_answer.log`.

## Configure

From a workstation whose key root accepts on the bench and on pve4:

```bash
ansible-playbook -i 192.168.139.8, -u root restore-bench.yml --check --diff
# first run on a freshly installed bench only: wipe the M.2 SSD
ansible-playbook -i 192.168.139.8, -u root restore-bench.yml -e restore_bench_init_drill_disk=true
# every later run
ansible-playbook -i 192.168.139.8, -u root restore-bench.yml
```

| Piece | What |
|---|---|
| `/etc/network/interfaces` | The same layout `first-boot.sh` writes, from `interfaces.j2`. A first run on a freshly installed box changes nothing; on the installer's layout it moves the address to `lan0`, reloading detached behind a four-minute rollback timer that the play cancels once it reconnects |
| `/etc/sysctl.d/90-restore-bench.conf` | IPv4 and IPv6 forwarding off |
| apt sources | The enterprise repositories disabled, `pve-no-subscription` enabled |
| `drill` storage | VG `drill` on the M.2 SSD, thin pool `data` at 95% of it, registered as PVE `lvmthin` storage `drill` for images and container root disks. The play refuses to touch a disk that is not already the `drill` VG unless `restore_bench_init_drill_disk=true` |
| neptune mounts | systemd mount units, NFSv3, `soft`: `/volume1/PROXMOX/dump` **read-only** at `/mnt/neptune/dump`; `/volume1/lentago/status-src` and `/volume1/lentago/web/viewport` read-write at `/mnt/neptune/status` and `/mnt/neptune/viewport`, the only places the drill writes. No credential: the exports admit the LAN with `all_squash`. A server-side read-only export is #451 |
| NUT | A secondary of `ups0@192.168.139.6`, neptune's CyberPower CP1500, as pve was. The `upsmon` credential is taken from the `MONITOR` line in pve4's `upsmon.conf` at apply time (`no_log`), so it is never in the repo or a workstation file. The UPS name comes from `restore_bench_ups`, not from pve4, whose line still names `cyberpower`. UGOS renamed the UPS to `ups0` on 2026-11-29. No early load-shedding: a box shut down on battery stays off when the power returns unless the UPS cycles its outlets |
| `pane` | brasenia's `bin/pane` at a pinned commit, checked against its sha256 |
| The drill | `/usr/local/sbin/restore-bench-drill`, its settings in `/etc/restore-bench/config.json`, `restore-bench-drill.service` and `.timer` |

## The drill

`restore-bench-drill` runs one drill per night at 05:15. That is after the
04:00 HAOS dump and the Sunday 03:00 weekly job, before the 08:00 HAOS dump,
and away from the 02:00 workstation job. `Persistent=false`, so a missed night
is not caught up during the day: it shows as a stale receipt.

1. **Preflight.** It refuses to run when:
   - the host is in a cluster (`/etc/pve/corosync.conf` exists);
   - any bridge has a member that is not a guest's `tap`/`veth`/`fwpr`/`fwln` interface, or a hardware device;
   - any bridge has an address;
   - IP forwarding is on;
   - the isolated bridge is missing;
   - the dump share is not mounted read-only.

   It destroys any guest left on the bench from an earlier run, recorded as a note. If a vzdump is still writing (`*.dat`, `*.tmp` in the dump directory), it waits up to 45 minutes.
2. **Pick.** The covered guests are the ones `backups.json` lists with `covered: true` and an archive. The last good list is cached. A cycle drills each of them once, least recently drilled first. 13 guests today, so a cycle is about two weeks.
3. **Restore** the newest complete archive with `qmrestore`/`pct restore --storage drill --unique 1`, timed.
4. **Sanitise** before first boot. It rewrites the restored config:
   - removes `usbN`, `hostpciN`, `parallelN`, `virtiofsN`, any `serialN` that is not a socket, `hookscript`, `args`, `affinity`, `startup`, `numaN` and `protection` (VMs), and bind-mount `mpN`, `devN`, every raw `lxc.*` key, `hookscript` and `protection` (containers);
   - drops `[PENDING]` and every other section, since a pending change would apply at start;
   - puts every `netN` on `vmbr0` without `tag`, `trunks` or `firewall`;
   - sets `onboot 0`, caps memory at 12 GiB (balloon off), and caps vCPUs at 4 (PVE refuses more than the host has).

   It then reads the config back through `qm config`/`pct config` and checks every one of those. A single leftover fails the stage, and the guest never starts.
5. **Boot and probe**, timed, 15 minutes at most:

   | Class | Probe | Healthy when |
   |---|---|---|
   | `lxc` | `pct exec … systemctl is-system-running --wait` | `running` or `degraded` |
   | `vm` | guest agent `ping`, then the same through `qm guest exec` | `running` or `degraded`; `agent` only when the guest's policy or SELinux refuses guest-exec. Any other probe failure, or no systemd state, fails the drill |
   | `haos` (VM 100) | guest agent `ping` and `get-osinfo` | `agent`. Checking that Core answers on :8123 is the next step on #449; it needs a host address on `vmbr0` from a non-LAN range, which the preflight then allows explicitly |

   `degraded` counts as booted. On a bridge with no uplink, units that need the network fail by design, so `degraded` cannot tell a bad restore from a missing network. The state reached is recorded.
6. **Destroy** the copy (`qm destroy`/`pct destroy --purge`).

## Receipts

Statuses, timestamps, counts and timings only, with a vmid and a class (`haos`,
`vm`, `lxc`), never a guest name, hostname or address. Command errors stay on
the bench, in the journal and in `/var/lib/restore-bench/runs.jsonl`.

| Where | What |
|---|---|
| `status-src/restore-bench.json` on the share | The last run, each covered guest's latest drill, and the cycle's progress. The `backups.json` producer folds it in as `restore_drill` (separate change on #449) |
| Loki, `{job="restore_bench"}` | One JSON line per drill, label `result`, pushed to the LAN Alloy receiver on LXC 105. No metrics series (drosera#330). An alert for a silent stream is drosera#360 |
| `status-src/restore-bench/YYYY-MM.md` on the share | The month's drills in the lupinus ADR-0003 receipt shape. An EM session commits it under `receipts/`: committing from the bench would put a GitHub credential on it |
| The wall | A failed drill claims pane `restore-bench` (`attention`, 12 hours, `--origin fleet`). The next pass releases it. A bench that is down cannot claim for itself: that is the stale receipt and drosera#360 |

Each run records the bench's own PVE version (`bench_pve`). The bench installs
from 9.3-1 while the nodes may run older releases, so a failure can be told
apart from version skew.

## Run it by hand

```bash
ssh root@192.168.139.8
systemctl start restore-bench-drill          # tonight's drill, now
restore-bench-drill --vmid 115               # a given covered guest; recorded like any drill
restore-bench-drill --vmid 100 --no-boot     # restore, sanitise, check, destroy; publishes nothing
restore-bench-drill --test-claim             # put a test card on the wall; records nothing
restore-bench-drill --release                # take the pane down
journalctl -u restore-bench-drill -n 200
```
