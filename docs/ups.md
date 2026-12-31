# UPS monitoring

neptune's CyberPower CP1500 (USB to neptune) protects neptune and the cluster
nodes pve3, pve4 and pve5. neptune's upsd (run by UGOS)
is the NUT primary. Every PVE host is a NUT **secondary** that shuts down when
the primary raises FSD on a low battery.

| Piece | Where | Owned by |
|---|---|---|
| upsd, the driver, the UPS name (`ups0`), `upsd.conf` | neptune, `/etc/nut/` | UGOS's UPS settings (the UI rewrites these files on save) |
| kalmia's secondary user, `kalmia-upsmon` | a marked block in neptune's `/etc/nut/upsd.users` | `neptune.yml` → `neptune` role (`--tags nut`) |
| that user's password | neptune, `/etc/kalmia/nut-upsmon.secret` (root, 0600), outside `/etc/nut` so a UGOS save cannot change it | created once by the `neptune` role |
| the NUT client: `nut.conf`, `upsmon.conf`, `nut-monitor` | each PVE host | `nut_client` role, through `pve-host.yml` (`pve_host`) |

The password goes from neptune's file into each client's `upsmon.conf` (0640
root:nut) at apply time, under `no_log`. It is never in the repo or on a
workstation.

## Apply

```bash
ansible-playbook -i neptune.local, -u cpitzi neptune.yml --tags nut
ansible-playbook -i pve3,pve4,pve5, -u root pve-host.yml
```

neptune goes first: the clients read the password from it. Each client's run
ends by waiting until neptune's upsd lists the client's address as a
logged-in monitor (`upsc -c ups0@192.168.139.6`), so a green run means it is
monitoring.

## Check

```bash
ssh cpitzi@neptune.local upsc -c ups0@192.168.139.6   # one line per logged-in monitor
ssh pve4 'journalctl -u nut-monitor -n 5 -o cat'   # no "failed" lines
```

The neptune role refuses to finish when upsd does not listen on the LAN, or
no longer serves `ups0`. Those are the two ways UGOS has broken monitoring.

## History (#459)

- **2026-09-03 to 2026-11-29:** upsd on neptune refused LAN connections, and every node logged `connect failed: Connection refused`.
- **2026-11-29 13:24:** a UGOS save rewrote `/etc/nut`. It renamed the UPS from `cyberpower` to `ups0` and replaced the `upsmon` user the nodes logged in with by a single `nut` master account.
- **2026-12-09:** the nodes' hand-made `MONITOR` lines were still failing when the restore bench (#449) found it. That night kalmia took over the client config, and neptune gained a dedicated secondary user. All four clients logged in.
- **2026-12-31:** the restore bench was retired (#489), which leaves the three cluster nodes as kalmia's clients. The bench's host keeps its NUT login until it is reinstalled, so `upsc -c` lists a fourth monitor until then.

Nothing alerted in those three months. An alert on monitor login failures is
tracked separately.
