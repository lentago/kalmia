# Restore bench

The restore bench ([#449](https://github.com/lentago/kalmia/issues/449)) is
the Intel NUC at `192.168.139.8`, formerly the cluster node `pve`, which left
`homelab-cluster` on 2026-12-09 (#445). Once its playbook lands, it will
restore one guest a night from the backups on neptune onto a bridge with no
uplink, boot it, check that it is healthy, time each step, publish a receipt
and destroy the copy. No receipt in the fleet yet records a restore of the
estate's own backups.

| | |
|---|---|
| Host | `restore-bench` (`restore-bench.lan`), standalone Proxmox VE, not in the cluster |
| Hardware | NUC5i7RYB: i7-5557U (2 cores, 4 threads, Broadwell), 16 GiB, two Samsung 850 EVO 500 GB SATA SSDs |
| Installed from | `forge/restore-bench/`, an automated-install ISO |
| Configured by | `restore-bench.yml` and the `restore_bench` role, to follow on #449 |

## Status

- **Install media:** in this repository (`forge/restore-bench/`).
- **Playbook, nightly drill and receipts:** to follow on #449. The design is
  in [the plan on the issue](https://github.com/lentago/kalmia/issues/449#issuecomment-7571640669).

## Layout

| Disk | Serial | Use |
|---|---|---|
| `sda`, 2.5-inch | `S2RANB0HA11603H` | OS: ext4 on LVM, 96 GiB root, 4 GiB swap, **no** `local-lvm` data pool |
| `sdb`, M.2 | `S24CNXAG707231B` | Blank after install. The `restore_bench` role makes it one whole-disk LVM-thin pool, `drill`, the only place restores land |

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
first boot, before networking starts. The layout never changes over SSH.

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
   minutes, then the box reboots.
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
restore_bench playbook writes the bench layout itself when it runs.

If the install itself fails, the installer drops to a shell
(`reboot-on-error = false`). Its logs are `/tmp/auto_installer.log` and
`/tmp/fetch_answer.log`.
