# Restore drill receipt — 2026-12

**What this is:** the restore bench's nightly drills for the month, written by `restore-bench-drill` ([kalmia#449](https://github.com/lentago/kalmia/issues/449)). Each drill restores one guest's newest backup from neptune onto a bridge with no uplink, boots it, probes it and destroys it. Guests appear by vmid and class only.

| Field | Value |
|---|---|
| Period | 2026-12 |
| Operator | the restore bench's timer, unattended |
| Version tested | Proxmox VE 9.3.1 on the bench; archives from the cluster's own vzdump jobs |
| Drills | 23: 21 passed, 2 failed |
| **Total elapsed time** | **38.6 min** restoring and booting |
| Slowest drill | vm 102: restore 7.6 min, boot 1.3 min |
| All checks green? | No |

## Drills

| Date (UTC) | Guest | Dump age | Restore | Boot to healthy | State | Result |
|---|---|---|---|---|---|---|
| 2026-12-10 02:20 | haos 100 | 1.3 h | 1.8 min | 0.2 min | agent | pass |
| 2026-12-10 10:15 | vm 102 | 3.3 h | 7.6 min | 1.3 min | degraded | pass |
| 2026-12-11 10:15 | lxc 105 | 122.3 h | 0.4 min | 0.1 min | running | pass |
| 2026-12-12 10:15 | lxc 113 | 146.3 h | 0.5 min | 0.1 min | running | pass |
| 2026-12-13 10:15 | lxc 114 | 2.2 h | 0.2 min | 0.1 min | running | pass |
| 2026-12-14 10:15 | lxc 115 | 26.2 h | 0.4 min | 0.1 min | running | pass |
| 2026-12-15 10:15 | lxc 118 | 50.2 h | 0.3 min | 0.1 min | running | pass |
| 2026-12-16 10:15 | lxc 119 | 74.2 h | 0.5 min | 1.1 min | running | pass |
| 2026-12-17 10:15 | vm 120 | 98.2 h | 1.2 min | 1.3 min | degraded | pass |
| 2026-12-18 10:15 | vm 121 | 122.2 h | 1 min | — | — | fail (probe) |
| 2026-12-19 10:15 | lxc 122 | 146.2 h | 0.2 min | 1.1 min | running | pass |
| 2026-12-20 10:15 | lxc 125 | 2.2 h | 0.2 min | 0.1 min | running | pass |
| 2026-12-21 10:15 | lxc 128 | 26.2 h | 0.1 min | 0.1 min | running | pass |
| 2026-12-22 10:15 | haos 100 | 1.3 h | 1.9 min | 0.2 min | agent | pass |
| 2026-12-23 10:15 | vm 102 | 3.3 h | 7.4 min | 1.3 min | degraded | pass |
| 2026-12-24 10:15 | lxc 105 | 98.3 h | 0.5 min | 0.1 min | running | pass |
| 2026-12-25 10:15 | lxc 113 | 122.3 h | 0.5 min | 0.1 min | running | pass |
| 2026-12-26 10:15 | lxc 114 | 146.2 h | 0.3 min | 0.1 min | running | pass |
| 2026-12-27 10:15 | lxc 115 | 2.2 h | 0.4 min | 0.1 min | running | pass |
| 2026-12-28 10:15 | lxc 118 | 26.2 h | 0.3 min | 0.1 min | running | pass |
| 2026-12-29 10:15 | lxc 119 | 50.2 h | 0.5 min | 1.1 min | running | pass |
| 2026-12-30 10:15 | vm 120 | 74.2 h | 1.2 min | 1.3 min | degraded | pass |
| 2026-12-31 10:15 | vm 121 | 98.2 h | 1.1 min | — | — | fail (probe) |

## Closed out

The restore bench was retired on 2026-12-31 ([kalmia#489](https://github.com/lentago/kalmia/issues/489)), so this is its only receipt. It is the file the bench wrote, unchanged above this section.

- **The two failures are one guest.** VM 121 (Fedora) restored and booted both times and its guest agent answered. SELinux then refused the agent's `systemctl is-system-running` query ("Access denied"), and the probe counts an unreadable systemd state as a failure. Neither run shows a bad archive.
- **Every other covered guest restored and booted from its newest archive**, twelve guests in all, nine of them twice.
- **The drill's code** is in this repository's history. It was last present at commit `86d36ae` (`roles/restore_bench/`, `restore-bench.yml`, `forge/restore-bench/`, `docs/restore-bench.md`).
