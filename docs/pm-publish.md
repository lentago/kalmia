# pm-publish — personal-matters publish runner (LXC 130, pve4)

A self-hosted GitHub Actions runner registered to the private
`cpitzi/personal-matters` repo with label `pm-publish` (#391). On every push to
that repo's `main`, its `publish.yml` workflow builds the MkDocs site from
`wiki/` into the pub.lan web share (`http://pub.lan/personal/`), so merges reach
pub.lan without anyone running `tools/publish.sh` by hand.

It is the second instance of the [pe-publish](pe-publish.md) model: the same
`pe_publish` role and the same job guard, with this repo's values, in a guest of
its own.

| | |
|---|---|
| Guest | LXC 130 `pm-publish`, pve4, DHCP, Debian 12, 2c / 1 GiB / 8 GB |
| Defined in | [`terraform/pm-publish.tf`](../terraform/pm-publish.tf) (CI apply-on-merge) |
| Provisioned by | `pm-publish.yml` + the `pe_publish` role, with [`roles/pe_publish/vars/pm_publish.yml`](../roles/pe_publish/vars/pm_publish.yml) |
| Runner | `/opt/actions-runner`, user `runner` (in `webdrop`, gid 1000), systemd service from `svc.sh` |
| Labels | `self-hosted`, `Linux`, `X64`, `pm-publish` |
| Job guard | `/usr/local/bin/pm-publish-job-guard.sh`, the job-started hook: only `publish.yml` on `main`, started by a push or a dispatch, runs (see below) |

It is deliberately not LXC 115 `gha-runner`, for the reason
[pe-publish](pe-publish.md) gives: that runner holds this repo's
`PROXMOX_VE_API_TOKEN` and runs the kalmia and claytonia applies.

## Why its own guest

A second runner registration inside LXC 123 would have been cheaper by one
container, and was rejected:

- **Isolation.** Bullpen agents push branches to both repos. The two runners
  would share a filesystem, the `runner` user and every mount, so a job from
  either repo could write the other's site, and a refusal's fail-closed path
  (below) would take both runners offline. In separate guests a job from one
  repo can reach only its own mount, and a guard trip stops only its own
  runner.
- **Names.** A personal-matters runner in a guest named `pe-publish` breaks
  rename discipline: the guest's name, tags, Notes and docs would all say
  professional-endeavors. LXC 130 carries its own name.
- **Cost.** Small: 1 GiB of pve4's memory and 8 GB of `local-lvm`, plus a
  second registration and Quarantine approval at build time. The role, the
  guard and its tests are shared, not copied, so a guard fix lands on both.

## Job guard

The guard is the pe-publish one, rendered from the same template with this
repo's values; the mechanics (why a refusal must stop the worker, the 30 s
SIGKILL, the fail-closed path) are in
[`docs/pe-publish.md` § Job guard](pe-publish.md#job-guard). For this runner,
`ACTIONS_RUNNER_HOOK_JOB_STARTED` in `/opt/actions-runner/.env` points at the
root-owned `/usr/local/bin/pm-publish-job-guard.sh`, which lets a job through
only when all four match:

| Variable | Must be |
|---|---|
| `GITHUB_REPOSITORY` | `cpitzi/personal-matters` |
| `GITHUB_REF` | `refs/heads/main` |
| `GITHUB_WORKFLOW_REF` | `cpitzi/personal-matters/.github/workflows/publish.yml@refs/heads/main` |
| `GITHUB_EVENT_NAME` | `push` or `workflow_dispatch` |

So `publish.yml` in personal-matters must run on a push to `main` and an
input-free dispatch only, with `runs-on: [self-hosted, pm-publish]`.

A refused job fails on the **Set up runner** step with
`Refused <workflow_ref> (ref <ref>, event <event>)`, and every later step is
skipped. **No `Runner.Worker` found** fails closed: the guard kills every
`runner` process and the runner stays offline until `pm-publish.yml` is
re-run. The signs are the same as pe-publish's, with this repo's names: a
publish run stuck at *Waiting for a runner*, the runner offline in
`gh api repos/cpitzi/personal-matters/actions/runners`,
`http://pub.lan/personal/` not changing, and
`journalctl -t pm-publish-job-guard -p crit` on the container.

[`tests/pe-publish-job-guard.sh`](../tests/pe-publish-job-guard.sh) renders and
runs every instance's guard: allowed jobs, every kind of refusal (including the
other instance's repo and workflow ref), and a tree with no `Runner.Worker`.
CI runs it on every PR that touches the role, `vars/pm_publish.yml` included
(`.github/workflows/pe-publish-guard.yml`).

To check: `journalctl -t pm-publish-job-guard` on the container lists the
refusals, and `grep HOOK /opt/actions-runner/.env` shows the wiring.

## Mounts

| In the container | NAS share (`/volume1/lentago/…`) | Mode |
|---|---|---|
| `/srv/www/personal` | `web/personal` | rw |

One directory, deliberately. Nothing else of the share is mounted, and
`/srv/www` itself is the container's own rootfs: anything written outside
`/srv/www/personal` never reaches pub.lan.

As on pe-publish, it is a bind mount of pve4's CIFS mount of the share, every
file forced to uid/gid 101000 (container 1000) at mode 0770, so `runner`
writes through the gid-1000 `webdrop` group and copies with `rsync -rt` (or
`--no-perms --no-owner --no-group`), not `-a`. The CI apply attaches it through
the pve4 mount hook, which checks it against the node's allowlist
(`pve_host_mount_hook_allow`); see
[`terraform/README.md` § Bind mounts — the mount hook](../terraform/README.md#bind-mounts--the-mount-hook).

## Build / rebuild

0. **Before the PR that adds the guest merges** (first build only): check that
   `web/personal` exists on the share (it does if `tools/publish.sh` has run),
   and push the mount hook allowlist to pve4, or the merge's apply fails at the
   hook ([`docs/pve-host.md` § Mount hook](pve-host.md#mount-hook)):

   ```bash
   ansible-playbook -i pve3,pve4, -u root pve-host.yml --check --diff
   ansible-playbook -i pve3,pve4, -u root pve-host.yml
   ```

1. **Guest and mount:** merged `terraform/pm-publish.tf` creates the CT and the
   apply attaches its mount. Check it from pve4:
   `pct exec 130 -- findmnt -t cifs`.
2. **Firewalla:** the new MAC (`BC:24:11:7A:83:75`) is put in the Firewalla's
   group 45 `Quarantine` (no internet) the moment it appears, so step 3 fails
   until the device is approved in the Firewalla app (device → group → remove
   Quarantine). The MAC is pinned in Terraform, so a rebuild keeps that
   approval. The address comes from the Firewalla's DHCP pool; the runner only
   dials out, so it needs no reservation. See `terraform/README.md`
   § Runner notes.
3. **Provision**, on the container, with a registration token (valid one hour)
   minted from a workstation where `gh` can administer the repo. The token is
   needed only while the runner is unregistered. Later runs skip registration.
   It is piped to the container on stdin, so it never appears on a command
   line: not in the workstation's shell history, and not in `ps` there or on
   pve4.

   ```bash
   gh api -X POST repos/cpitzi/personal-matters/actions/runners/registration-token -q .token |
     ssh root@pve4 "pct exec 130 -- env LC_ALL=C.UTF-8 bash -lc '
       read -r PM_PUBLISH_RUNNER_TOKEN && export PM_PUBLISH_RUNNER_TOKEN
       apt-get update && apt-get install -y git ansible
       git clone https://github.com/lentago/kalmia /opt/kalmia 2>/dev/null || git -C /opt/kalmia pull --ff-only
       cd /opt/kalmia && ansible-playbook -i inventory/hosts.yml pm-publish.yml'"
   ```

4. **Check:** the runner shows `online` under the repo's Settings → Actions →
   Runners (`gh api repos/cpitzi/personal-matters/actions/runners`). Then
   personal-matters can add its `publish.yml`.

A rebuild registers a new runner, and `--replace` takes over the old entry's
name. Delete any leftover offline entry from the repo's runner list.
