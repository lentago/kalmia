# Backup status file

`http://pub.lan/status/backups.json` feeds the Backups lens of the lab status
board ([epigaea#674](https://github.com/lentago/epigaea/issues/674)). Home
Assistant's proxmoxve integration only sees the newest backup task per node,
so a guest that drops out of a job goes unnoticed; this file lists every guest.
kalmia owns producing it (kalmia#428); epigaea consumes it.

## Pieces

| Where | What | Applied by |
|---|---|---|
| neptune | `kalmia-btrfs-scrub.timer` (monthly, #430) runs the scrub; `kalmia-nas-status.timer` (hourly) writes the btrfs scrub state of `/volume1` to `/volume1/lentago/status-src/nas.json` | `neptune.yml` → `neptune` role |
| restore bench (.8) | `restore-bench-drill.timer` (nightly) restores, boots and probes one covered guest and writes its receipt to `/volume1/lentago/status-src/restore-bench.json` | `restore-bench.yml` → `restore_bench` role (#449, added in #453); see [restore-bench.md](restore-bench.md) |
| pve4 | `kalmia-backup-status.timer` (hourly) reads the cluster API with `pvesh`, folds in the neptune and restore bench fragments and writes `web/status/backups.json` on the share | `pve-host.yml` → `pve_host` role (`pve_host_backup_status_nodes`) |

The split exists because `pvesh` runs only on a PVE node and the scrub state
is only readable on neptune. Neither reaches the other over SSH, so no new
credential is involved: the fragment crosses through the NAS share both
already use. neptune is a push target like the PVE nodes (no Ansible on the
box), reached as `cpitzi` with passwordless sudo.

```bash
ansible-playbook -i neptune.local, -u cpitzi neptune.yml --check --diff
ansible-playbook -i neptune.local, -u cpitzi neptune.yml
ansible-playbook -i pve4, -u root pve-host.yml --check --diff
ansible-playbook -i pve4, -u root pve-host.yml
```

Apply neptune first so the fragment exists. Inspect without writing:
`ssh root@pve4 'kalmia-backup-status --print --dest x --nas-fragment /mnt/neptune-lentago/status-src/nas.json'`.

## Fields (schema 1)

Statuses, timestamps (ISO-8601 UTC) and counts only. No guest names,
hostnames, addresses or secrets.

| Field | Meaning |
|---|---|
| `schema` | Always `1` |
| `generated_at` | When the file was written; the timer runs hourly |
| `vzdump.storage` | Backup storage the counts come from (`neptune`) |
| `vzdump.guests[]` | One entry per non-template guest in the cluster, by `vmid` |
| `…guests[].type` | `qemu` or `lxc` |
| `…guests[].covered` | `false` when no enabled vzdump job includes the guest (for example the bullpen runner pool, excluded by design) |
| `…guests[].result` | `ok` when at least one archive exists, `none` when the storage holds none. vzdump removes a failed archive, so an archive is a success |
| `…guests[].last_backup`, `age_hours`, `size_bytes` | Newest archive's time, age and size; null when `result` is `none` |
| `…guests[].count`, `oldest_backup` | Archives held for the guest and the oldest one, to check against the job's `prune_backups` |
| `vzdump.orphan_archives` | Archives for VMIDs that are no longer guests |
| `vzdump.task_failures_7d` | vzdump tasks on any node in the last 7 days that ended with something other than OK or WARNINGS |
| `vzdump.last_task_end`, `last_task_status` | Most recent vzdump task's end time and state (`ok`, `warnings` or `error`; the task's own error text is never published) |
| `vzdump.jobs[]` | `id`, `enabled`, `schedule`, `prune_backups` for each cluster job |
| `nas` | neptune's fragment, or `null` when it cannot be read |
| `nas.generated_at` | When neptune wrote the fragment |
| `nas.fragment_stale` | `true` when the fragment is older than 26 hours |
| `nas.scrub.status` | `never`, `running`, `finished`, `aborted`, … as `btrfs scrub status` reports; `never` when no scrub has run |
| `nas.scrub.last_run`, `duration_s` | Start time and length of the last scrub; null when `never` |
| `nas.scrub.errors_found` | Sum of the errors the scrub reported; `0` for none, null when it never ran |
| `restore_drill` | The restore bench's fragment (#449), or `null` before its first drill or when it cannot be read. The producer copies only the fields below; any other key in the fragment is dropped, so nothing the bench adds later reaches `pub.lan` without a change here |
| `restore_drill.generated_at`, `fragment_stale` | When the bench wrote it, and `true` when that is more than 26 hours ago: the bench drills nightly, so a stale fragment means a drill did not run |
| `restore_drill.bench_pve` | The bench's own Proxmox VE version, so a failure can be told apart from version skew with the nodes |
| `restore_drill.last_run` | The latest drill: `started_at`, `finished_at`, `vmid`, `type`, `class` (`haos`, `vm` or `lxc`), `dump_time`, `dump_age_hours`, `dump_size_bytes`, `restore_minutes`, `boot_minutes`, `boot_state` (`running`, `degraded` or `agent`), `result` (`pass` or `fail`), `stage` (where it failed: `preflight`, `inventory`, `archive`, `restore`, `sanitise`, `start`, `probe` or `internal`; null on a pass) and `bench_pve`. `vmid` is null when the drill failed before picking a guest |
| `restore_drill.guests[]` | Each covered guest's latest drill: `vmid`, `type`, `class`, `last_drill`, `result`, `stage`, `dump_age_hours`, `restore_minutes`, `boot_minutes`, `boot_state` |
| `restore_drill.rotation` | `cycle` (one cycle drills every covered guest once), `covered`, `drilled` this cycle, `started_at`, `last_completed_at` |
| `offsite` | `null`: no second or off-site copy exists today. A future producer fills this in |

SMART reallocated and pending sector counts (optional in #428) are not
included: `smartctl` is not installed on neptune. Adding it is a separate
decision.

## Limits

- **Scrub schedule (#430).** `kalmia-btrfs-scrub.timer` starts a scrub of
  `/volume1` on the first Saturday of the month at 21:00, in the idle I/O
  class, so a run of a few hours ends before `guests-weekly` (Sun 03:00).
  `Persistent=true` runs a missed scrub at the next boot. With `-B` the unit's
  result follows the scrub's exit status, which btrfs-progs documents as
  non-zero when errors are found or the scrub is interrupted (unverified on
  neptune until a scrub has run); see `systemctl status kalmia-btrfs-scrub`.
- **If a UGOS update drops the units.** Units in `/etc/systemd/system` are
  outside UGOS's package-managed paths, and they survived a neptune reboot,
  but a firmware update is untested. Nothing alerts by itself. If the status
  timer is gone, `nas.fragment_stale` turns `true` within a day. If only the
  scrub timer is gone, the fragment stays fresh and the one signal is
  `nas.scrub.last_run` not advancing (older than about 35 days means the
  schedule is gone); no check reads it yet.
  Recovery is re-running `neptune.yml`.
- Writes use a temp file and a rename on the CIFS share, as in-place writes
  there are unreliable.
