# pe-publish — professional-endeavors publish runner (LXC 123, pve4)

A self-hosted GitHub Actions runner registered to the private
`cpitzi/professional-endeavors` repo with label `pe-publish` (#190). On every
push to that repo's `main`, its `publish.yml` workflow builds the MkDocs site
into the pub.lan web share (`http://pub.lan/wiki/`) and renews its two brasenia
wall panes, so merges reach pub.lan without anyone opening a session.

| | |
|---|---|
| Guest | LXC 123 `pe-publish`, pve4, 192.168.139.5, Debian 12, 2c / 1 GiB / 8 GB |
| Defined in | [`terraform/pe-publish.tf`](../terraform/pe-publish.tf) (CI apply-on-merge) |
| Provisioned by | `pe-publish.yml` + the `pe_publish` role |
| Runner | `/opt/actions-runner`, user `runner` (in `webdrop`, gid 1000), systemd service from `svc.sh` |
| Labels | `self-hosted`, `Linux`, `X64`, `pe-publish` |
| Job guard | `/usr/local/bin/pe-publish-job-guard.sh`, the job-started hook (a script the runner runs before any of a job's steps): only `publish.yml` on `main`, started by a push or a dispatch, runs (see below) |

The `pe_publish` role also builds LXC 130 `pm-publish`, the same runner for
`cpitzi/personal-matters` with its own values, guest and guard
([`docs/pm-publish.md`](pm-publish.md)). This page covers its default instance.

It is deliberately not LXC 115 `gha-runner`. That runner holds this repo's
`PROXMOX_VE_API_TOKEN` and runs the kalmia and claytonia applies, so a personal
repo's workflows with write access to pub's web root don't run there.

## Job guard

The runner takes any job in the repo labelled `pe-publish`, and a branch can
edit any workflow. It can point a `pull_request` job at
`runs-on: [self-hosted, pe-publish]`, or drop `publish.yml`'s
`if: github.ref == 'refs/heads/main'` and dispatch it from itself. Bullpen
agents push branches to that repo, so the runner enforces main-only itself
([#195](https://github.com/lentago/kalmia/issues/195)). The workflow's own
guard is editable by the branch.

`ACTIONS_RUNNER_HOOK_JOB_STARTED` in `/opt/actions-runner/.env` points at the
root-owned `/usr/local/bin/pe-publish-job-guard.sh`. It lets a job through
only when all four match:

| Variable | Must be |
|---|---|
| `GITHUB_REPOSITORY` | `cpitzi/professional-endeavors` |
| `GITHUB_REF` | `refs/heads/main` |
| `GITHUB_WORKFLOW_REF` | `cpitzi/professional-endeavors/.github/workflows/publish.yml@refs/heads/main` |
| `GITHUB_EVENT_NAME` | `push` or `workflow_dispatch` |

The values come from the job's `github` context, which the server builds. The
runner starts the hook with an empty environment plus that context, so a
workflow's `env:` can't spoof them.

`publish.yml` runs only on a push to `main` and an input-free dispatch. Any
other event that runs `main`'s copy of the workflow, such as
`pull_request_target`, `schedule` or `workflow_run`, carries the same ref and
workflow ref as a push to `main`, so only the event name tells them apart
([#206](https://github.com/lentago/kalmia/issues/206)).

A refusal has to stop the job, not just fail it. The hook is the first entry
in the job's step queue. A non-zero exit only marks the job failed, and the
runner still runs every later step whose condition holds, so a branch could
add `if: always()`. So on refusal the hook:

1. writes an `::error` annotation and a `pe-publish-job-guard` journal line,
2. sends SIGTERM to its `Runner.Worker`. The worker shuts down, skips every
   remaining step (post steps included) without evaluating its condition, and
   fails the job. On its way down it cancels the hook as well: SIGINT, then
   SIGTERM 7.5 s later (the hook ignores both), then SIGKILL 2.5 s after that,
3. sends SIGKILL to the worker if the hook is still running 30 s later, which
   means the worker isn't shutting down.

In the run, a refused job fails on the **Set up runner** step with
`Refused <workflow_ref> (ref <ref>, event <event>)`, and every later step is
skipped. The runner service stays up for the next job.

**No `Runner.Worker` found.** The hook finds its worker by walking up its
parent processes to the one named `Runner.Worker`. A runner release that
renames the worker or reshapes the tree would leave the walk empty-handed, and
then exiting would only fail the job, which still runs its `if: always()`
steps. So the hook fails closed instead: it sends SIGKILL to every process the
`runner` user owns, which is the worker under whatever name it now has, the
listener and the service. Nothing else runs as `runner`. The unit `svc.sh`
writes has no `Restart=`, so the runner stays offline and publishing stops
until someone re-provisions it.

Nothing alerts on that yet ([drosera#292](https://github.com/lentago/drosera/issues/292)).
The signs are:

- the next merge's publish run sits at *Waiting for a runner to pick up this
  job* in the repo's Actions tab, and GitHub fails it after 24 h, the queue
  limit for self-hosted runners,
- the runner shows as offline
  (`gh api repos/cpitzi/professional-endeavors/actions/runners`), and
  `http://pub.lan/wiki/` stops changing,
- on the container, the runner's unit is failed (`systemctl --failed`), and
  `journalctl -t pe-publish-job-guard -p crit` gives the reason.

To recover, teach the guard the new tree and re-run `pe-publish.yml`, which
starts the service again.

[`tests/pe-publish-job-guard.sh`](../tests/pe-publish-job-guard.sh) renders the
hook and runs it under fake runner process trees, as a throwaway uid in a fresh
PID namespace: allowed jobs, every kind of refusal, and a tree with no
`Runner.Worker`. It does that for each instance of the role (this one and
pm-publish), and each guard must also refuse the other repo's `publish.yml`.
CI runs it on every PR that touches the role
(`.github/workflows/pe-publish-guard.yml`).

**Residual gap:** a job cancelled after *Set up job* finishes but before the
hook's first line runs (a window of milliseconds) still runs its
`if: always()` steps. A cancellation during *Set up job* itself ends the job
with no steps run. Closing that window means the runner can't write the share
until something outside the job approves it. That is a pull-based publish, not
a hook.

To check: `journalctl -t pe-publish-job-guard` on the container lists the
refusals, and `grep HOOK /opt/actions-runner/.env` shows the wiring.

## Mounts

| In the container | NAS share (`/volume1/lentago/…`) | Mode |
|---|---|---|
| `/srv/www/wiki` | `web/wiki` | rw |
| `/srv/www/viewport/panes/search-map` | `web/viewport/panes/search-map` | rw |
| `/srv/www/viewport/panes/search-board` | `web/viewport/panes/search-board` | rw |

They are deliberately narrow. Only those three directories are the share;
everything else under `/srv/www`, including `/srv/www/viewport` itself, is
the container's own rootfs, and anything written there never reaches pub.lan.

They are bind mounts of pve4's CIFS mount of the share, which forces every file
to uid/gid 101000 (container 1000) at mode 0770. Membership of the gid-1000
`webdrop` group is what lets `runner` write, and pub's Caddy reads through the
same group. Ownership and mode can't be changed on the share, so copy with
`rsync -rt` (or `--no-perms --no-owner --no-group`), not `-a`.

Bind mounts are root@pam-only, so Terraform doesn't set them: the CI apply
calls the pve4 mount hook, which attaches each mount only if it matches the
node's allowlist. A rebuilt container gets its mounts back with no manual step.
See [`terraform/README.md` § Bind mounts — the mount hook](../terraform/README.md#bind-mounts--the-mount-hook)
and [`docs/pve-host.md` § Mount hook](pve-host.md#mount-hook).

## Build / rebuild

1. **Guest and mounts:** merged `terraform/pe-publish.tf` creates the CT and the
   apply attaches its three mounts. Check them from pve4:
   `pct exec 123 -- findmnt -t cifs`.
2. **Provision**, on the container, with a registration token (valid one hour)
   minted from a workstation where `gh` can administer the repo. The token is
   needed only while the runner is unregistered. Later runs skip registration.
   It is piped to the container on stdin, so it never appears on a command
   line: not in the workstation's shell history, and not in `ps` there or on
   pve4.

   ```bash
   gh api -X POST repos/cpitzi/professional-endeavors/actions/runners/registration-token -q .token |
     ssh root@pve4 "pct exec 123 -- env LC_ALL=C.UTF-8 bash -lc '
       read -r PE_PUBLISH_RUNNER_TOKEN && export PE_PUBLISH_RUNNER_TOKEN
       apt-get update && apt-get install -y git ansible
       git clone https://github.com/lentago/kalmia /opt/kalmia 2>/dev/null || git -C /opt/kalmia pull --ff-only
       cd /opt/kalmia && ansible-playbook -i inventory/hosts.yml pe-publish.yml'"
   ```

3. **Check:** the runner shows `online` under the repo's Settings → Actions →
   Runners (`gh api repos/cpitzi/professional-endeavors/actions/runners`).

A rebuild registers a new runner, and `--replace` takes over the old entry's
name. Delete any leftover offline entry from the repo's runner list.

**Firewalla:** new-device quarantine is off (checked 2026-11-29), so a new MAC
reaches the internet at once and needs no approval. The MAC is pinned in
Terraform, so a rebuild keeps the guest's Firewalla device identity and any
DHCP reservation for it. If quarantine is turned back on, a new MAC starts in
group 45 `Quarantine` (no internet) until approved in the Firewalla app. See
`terraform/README.md` § Runner notes.
