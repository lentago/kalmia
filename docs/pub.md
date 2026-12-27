# pub (LXC 114) — Morning Brief publisher

`pub` (114, pve4, `pub.lan` / `192.168.139.9`) serves the claude.ai "Morning
brief" routine's output at `http://pub.lan/brief/`. The container *shell* is
Terraform-managed (`terraform/containers.tf`); the in-guest publisher —
rclone, the `publish-morning-brief` script, and its systemd oneshot/timer —
is codified by the `pub` role and the `pub.yml` playbook. See kalmia#54.

Caddy (the webserver that actually serves `/srv/www`) is half covered: its
**config** — the Caddyfile and the sortable directory-listing template — is
role-managed since #144 (see [Caddy config](#caddy-config-and-the-sortable-index-144)),
while the caddy **package** is still installed by hand from the upstream apt
repo.

## Caddy config and the sortable index (#144)

`roles/pub/files/caddy/Caddyfile` and `roles/pub/files/caddy/browse.html` are
deployed to `/etc/caddy/` (0644, root) when `pub_caddy_manage_config` is true
and `/usr/bin/caddy` exists; otherwise the block logs a warning and skips. The
Caddyfile is checked with `caddy validate --adapter caddyfile` before it is
written, and any change to either file notifies the `Reload caddy` handler
(`systemctl reload caddy`, which the packaged unit runs as `caddy reload
--force`, so a template-only change is picked up too).

The Caddyfile is the one-liner it always was: `:80`, `root * /srv/www`, gzip,
`file_server` with `browse /etc/caddy/browse.html`. The template keeps the
root page's drop-target card and the per-folder "Index of" header, and makes
the listing sortable on Caddy's own browse parameters: the **Name**, **Size**
and **Modified** headers link to `?sort=namedirfirst|size|time&order=asc|desc`,
the active column shows an arrow, clicking it again flips the order (names
start A→Z, sizes and dates start largest/newest first). Caddy sorts
server-side and remembers the choice in `sort`/`order` cookies, so it carries
across folders; no JavaScript is involved. `http://pub.lan/?sort=time&order=desc`
is the "what was just published" view.

One path is not a file: `handle /viewport/pipeline.json` forwards requests to
drosera's pipeline producer on LXC 105 (`grafana-stack`, 192.168.139.20:8611;
#146, lentago/drosera#266). That guest holds the Loki credentials but mounts no
web share, so the change-pipeline document reaches the viewport bus (the
`web/viewport/` folder on the share, where brasenia's producers read and write
the wall display's panes) through pub rather than as a file on the share, and
pub needs no Loki credential for it (brasenia ADR-0005). While the producer is down the path answers 502; the brasenia
producers read that as "no rows". Check: `curl -s http://pub.lan/viewport/pipeline.json | jq .schema`.

The caddy package is not installed by the role. On a rebuild, install it from
the upstream repo first (the Debian/Ubuntu steps at
<https://caddyserver.com/docs/install#debian-ubuntu-raspbian>; the container
has `caddy-stable.list` from that recipe), then run the play. Check:

```bash
caddy validate --adapter caddyfile --config /etc/caddy/Caddyfile
curl -s 'http://pub.lan/?sort=time&order=desc' | grep -m1 'class="active"'
```

## Running the play

Self-provisioning, same model as `site.yml`: run it *on* the container.

```bash
# on pub, as root (no sudo/sshd on this container — enter via the PVE host:
#   ssh pve4 'pct enter 114'   or   lxc-attach -n 114):
apt-get install -y ansible git
git clone https://github.com/lentago/kalmia.git
cd kalmia
ansible-galaxy collection install -r requirements.yml
ansible-playbook -i inventory/hosts.yml pub.yml
```

This installs rclone, deploys `/usr/local/bin/publish-morning-brief` (0755),
the `publish-morning-brief.service`/`.timer` units, enables+starts the timer,
and creates `/root/.config/rclone` (0700). It never writes
`/root/.config/rclone/rclone.conf` — that's credential material and must not
land in git (see below). If the file is missing the play logs a warning but
does not fail; the timer will simply error out on each run until the secret
is seeded.

## Seeding the rclone secret (manual — no ansible-vault precedent in kalmia)

`/root/.config/rclone/rclone.conf` holds the `[Google Drive]` OAuth remote.
The same refresh token also lives in `~/.config/rclone/rclone.conf` on the
ThinkPad — **rotate both together** if either is ever revoked.

1. Copy the known-good config from the ThinkPad (or wherever the current
   remote lives) to the container. pub runs no sshd, so stream it through the
   PVE host instead of scp — from the ThinkPad:
   ```bash
   ssh pve4 'lxc-attach -n 114 -- bash -c "umask 077; mkdir -p /root/.config/rclone; cat > /root/.config/rclone/rclone.conf"' \
     < ~/.config/rclone/rclone.conf
   ```
   (or `pct push 114 <file> /root/.config/rclone/rclone.conf` from pve4; run
   the play first if you want the directory pre-created with the right mode.)
2. Fix ownership/permissions if `scp` didn't preserve them:
   ```bash
   chmod 0600 /root/.config/rclone/rclone.conf
   ```
   (re-running the play also enforces 0600 on whatever's there, without ever
   touching the file's contents.)
3. Verify:
   ```bash
   sudo /usr/local/bin/publish-morning-brief   # should exit 0
   systemctl status publish-morning-brief.timer  # active
   ls /srv/www/brief/                            # populated, index.html present
   ```

If there's no existing config to copy, generate one with `rclone config` /
`rclone authorize` for a `Google Drive` remote scoped to the
`Hobbies/Claude-Code/morning-brief` folder, then follow steps 2-3.

## brasenia checkout and 15-minute update (#174)

The role clones the public brasenia repo (credential-free https) to
`pub_brasenia_checkout` (`/srv/brasenia`); the brasenia viewport services
(below) run from it.

- `/usr/local/bin/brasenia-update` does a `git pull --ff-only` of the
  checkout and, when that moves `HEAD`, runs `systemctl try-restart` of the
  four brasenia services. It is credential-free and best-effort: if GitHub is
  unreachable it logs and stays on the current commit.
- `brasenia-update.service` (oneshot) and its `.timer` run it every 15
  minutes (`pub_brasenia_update_oncalendar`, `*:0/15`), so a merge to brasenia
  `main` is running on pub within about 15 minutes. To deploy at once:
  `systemctl start brasenia-update`.

**Retired: Cast receiver publishing (#99).** pub used to publish brasenia's
Cast custom web receiver to `http://pub.lan/cast/` with `publish-cast-receiver`,
which also carried the pull above. The Cast client was retired on
2026-10-28 ([brasenia
ADR-0010](https://github.com/lentago/brasenia/blob/main/docs/adr/0010-roku-is-the-client-platform.md)).
The role now removes the publisher's units, script and env file and the
published `/srv/www/cast`.

## Family Brief document (#163, #471)

pub also publishes the Family Brief's document for the wall display. The
Family Brief is a claytonia scheduled job (claytonia ADR-0011) that runs at
about 06:47 `America/New_York` every day. Besides the email, it writes the
day's brief as one JSON file (schema 1) on the bullpen share,
`sources/family_brief.json`, renamed into place so it is never half written.
pub sees that file through its read-only mount of the share (`mp1`, below) and
copies it to `/srv/www/family-brief/`, so it serves at
**`http://pub.lan/family-brief/latest.json`**, and brasenia's family-brief
producer turns it into the `family-today` and `family-week` panes (see the
viewport runtime below). No Caddy change is involved; the existing
`file_server` on `/srv/www` serves the path.

Until 2026-12-16 a claude.ai routine delivered the same document through a
Google Drive folder. That routine is off, and nothing writes the folder now
(#471).

- `/usr/local/bin/publish-family-brief` copies the file named by
  `pub_family_brief_src` into a local staging directory, checks it the way the
  producer does (a JSON object with `schema` 1 and a `YYYY-MM-DD` `date`),
  then copies it to `latest.json.tmp` on the web share and `mv`s it into
  place, the same swap `publish-morning-brief` uses for `index.html`. The
  producer never sees a half-written file, and a malformed document leaves
  the previous one serving. Like the other publishers it skips cleanly
  (exit 0) when the web share is not mounted or the file isn't there yet.
  A source whose folder is missing is different: that is the bullpen share
  gone from pub, and it fails the unit, so a dropped mount shows up as a
  failed unit and not as a wall quietly going stale.
- **The file is not trusted.** Every bullpen job can write the share. The
  script opens the file once, refusing a link or anything that isn't a
  regular file, and reads at most 1 MiB (`FAMILY_BRIEF_MAX_BYTES`) from it,
  before the schema check. What
  it cannot check is whether the text is true: a job steered by a planted
  instruction could put a well-formed brief on the wall, as it could send one
  by email (claytonia ADR-0011, Consequences).
- `publish-family-brief.service` (oneshot) + its `.timer` run every 15
  minutes, every day (`pub_family_brief_timer_oncalendar`), so a late or
  repeated run of the job reaches the wall whatever the hour.
- Config is `/etc/default/publish-family-brief` (source + dest), rendered from
  role defaults. The Google Doc step below uses the same root
  `[Google Drive]` rclone remote as the Morning Brief, so there is no second
  secret to seed.
- **The file name is a pair.** `pub_family_brief_src` is
  `/srv/claude-jobs/sources/family_brief.json`; the job writes the same file
  as `/srv/jobs/sources/family_brief.json` (cpitzi/personal-matters,
  `tools/family-brief/publish_feed.py`). Change both together. A source that
  doesn't start with `/` is read as the rclone path of a folder holding
  `latest.json`, the form the Drive folder used.
  Toggle: `pub_family_brief_enabled`.

Check, after the morning run:

```bash
curl -s http://pub.lan/family-brief/latest.json | python3 -c 'import json,sys; print(json.load(sys.stdin)["date"])'
journalctl -u publish-family-brief --since today
```

**The Google Doc (#186, brasenia#90).** The same run also keeps the brief as
a Google Doc, for reading on a phone away from home, which `pub.lan` can't
offer. When the published `latest.json` differs from the one the Doc last
showed (`/var/lib/publish-family-brief/doc.sha256`), the script renders
brasenia's document rendition (`python3 -m family_brief_producer.doc`) as the
unprivileged `brasenia` user, then imports it with `rclone copyto
--drive-import-formats html --drive-export-formats html` to
`pub_family_brief_doc_dest`: the Google Doc **Family Brief** in the **Family
Brief** subfolder of the family-brief folder. The import updates that one
file in place, so its link never changes. A failed render or upload fails
the run and is retried on the next one (every 15 minutes in the morning
window, or `systemctl start publish-family-brief`). Setting `pub_family_brief_doc_dest`
to an empty string turns the Doc off.

The **Family Brief** folder is shared with Rachel as a **commenter** from
Chris's Drive, and anything in the folder inherits that. The share is live
Drive state, made once on 2026-10-29, and not something this role sets. Her
address is kept out of this repo. Change it from the folder's Share dialog in
Drive. Commenters, not editors: the next morning's import replaces the Doc's
text, so edits would be lost, and a comment can lose its anchor when the text
it was on goes.

```bash
journalctl -u publish-family-brief --since today | grep -i doc
```

## Photo inbox mirror (#473)

A phone uploads its camera roll to one Google Drive folder. A claytonia
scheduled job files the photos that are records (cpitzi/personal-matters,
`memory/routines/photo-inbox.txt`). A worker cannot open Drive files: its
Google credential reads file metadata only (claytonia ADR-0010). pub already
holds a Drive credential, root's rclone remote, so pub does the Drive side.
The maintainer chose this on 2026-12-18 over a Drive credential on the
workers.

- `/usr/local/bin/photo-inbox-mirror` lists the Drive folder, downloads
  photos it has not seen yet to pub's own disk, writes each into
  `/srv/photo-inbox/new/`, and records them in
  `/var/lib/photo-inbox-mirror/seen`. The job reads that folder (as
  `/srv/jobs/sources/photo-inbox/new/`) and deletes each photo once it has
  dealt with it. A deleted photo is not copied again. A file is known by its
  Drive id, so a new photo that reuses an old name is still handed over; it
  is copied by name, so of two files with one name in the folder at the same
  moment, one is handed over. A photo is never written over one of the same
  name that is still waiting on the share: it waits until that one is gone.
- It copies images only (`.jpg`, `.jpeg`, `.png`, `.webp`), at most 60 a
  run and 400 MiB a run, each under 40 MiB. A video, an odd name or an oversized file is passed
  over once and not looked at again. A photo nobody dealt with leaves the
  share after 7 days. The original always stays in Drive.
- **Copy requests.** The job may leave `requests/<name>.json` holding
  `{"file": "<photo name>", "to": "<key>"}`. The mirror copies that photo
  from the Drive folder into the Drive folder the key names, then moves the
  request to `requests/done/`. A request is refused, and moved to
  `requests/refused/` with a reason, unless the photo is one the mirror has
  seen in the source folder and the key is in the targets file. A request
  names no path and no Drive id, and a refused request's own text is never
  repeated in its result. At most 20 are carried out a run. A copy
  that fails is tried again on the next run, and refused once the request is
  a day old.
- **Nothing in Drive is moved, changed or deleted.** The source folder is
  only read, and a request makes a copy.
- **Heartbeat.** Every run that reaches the share ends by writing
  `status.json` there: `{"at": …, "ok": true|false, "ok_at": …}`, where
  `ok_at` is the UTC time of the last run that went well. The filing job
  starts only when a photo is waiting, so it cannot notice that photos have
  stopped arriving. The Family Brief job reads this file each morning and
  says so when `ok_at` is more than a day old. A run that is not seeded or
  not mounted writes nothing, so the file goes stale.
- `photo-inbox-mirror.service` (oneshot) + its `.timer` run every 10
  minutes. The filing job's own schedule fires only when a photo is waiting
  (claytonia#265).
- Config is `/etc/default/photo-inbox-mirror`, rendered from
  `pub_photo_inbox_*` in `roles/pub/defaults/main.yml`.

**What it exposes.** Every bullpen job can read and write the share, so any
job can read the photos waiting in `new/`, and any job can leave a request.
A request can only copy a photo already in the inbox folder into one of the
folders in the targets file. The share holds photos only between a sync and
the next filing run, 7 days at most.

The script runs as root and the share is writable by every job, so it trusts
nothing there to be what its name says. It opens each folder without
following a link, reaches every file through that opened folder, and has
rclone download to pub's own disk instead of the share. A link or a file
planted where one of its folders belongs fails the unit ("is not a plain
folder") and is never followed, so a job cannot aim the script's writes or
its pruning at another path on pub.

The manual steps below go in this order: the share mount, then the play
(`pub.yml`, which installs the script, its settings file and the timer), then
the targets file, then the seed. The timer starts with the play, and until
the seed is written each run copies nothing and exits 2, so the unit shows as
failed for those few minutes. That is expected.

**The share mount (manual, once).** Like `mp1`, a bind mount is root@pam-only.
`terraform/containers.tf` declares it and ignores `mount_point`. Make the
folder on the share first, then attach it; it hotplugs into the running
container:

```bash
ssh pve4 'mkdir -p /mnt/neptune-lentago/claude-jobs/sources/photo-inbox &&
  pct set 114 -mp2 /mnt/neptune-lentago/claude-jobs/sources/photo-inbox,mp=/srv/photo-inbox'
```

Without the mount the script copies nothing and the unit fails ("is not a
mount"), so a lost mount shows as a failed unit, not as photos filling pub's
own disk.

**The targets file (manual).** `/etc/photo-inbox-mirror/targets`, root-only
(`0600`), one `key=<rclone path of a folder>` a line. The role creates the
directory and never writes the file: it names household folders, and this
repository is public. A key is lowercase letters, digits, `/`, `_` and `-`.
To name a folder by its Drive id, use rclone's connection-string form:

```text
someone/records=Google Drive,root_folder_id=<folder id>:
```

With no targets file every request is refused; the mirroring still runs.

**Seeding (manual, once the play has run, and again after a rebuild).** With
no record of what it has seen, a run copies nothing and exits 2. Otherwise a lost record
would put the whole camera roll on the share. Seed it:

```bash
set -a; . /etc/default/photo-inbox-mirror; set +a
photo-inbox-mirror --seed                              # everything there now is seen
photo-inbox-mirror --seed --before 2026-12-17T20:00:00-05:00   # or: only files modified before then
```

A bare `--seed` marks every file in the folder as seen, including photos
uploaded since the last run that were never handed over, and those are then
never handed over. Use it only when nothing is waiting to be filed. After a
rebuild, seed with `--before` set to the time the mirror last ran well
(`ok_at` in `status.json` on the share, which outlives pub), so the photos
taken since are handed over.

`--before` compares each file's modified time in Drive. A phone upload keeps
the photo's own time there, so in practice it is when the photo was taken.

Check it:

```bash
systemctl list-timers photo-inbox-mirror.timer
journalctl -u photo-inbox-mirror --since today
ls /srv/photo-inbox/new /srv/photo-inbox/requests
```

## Workflow starter (#483)

GitHub's own `schedule` trigger can start a run many hours late, or not at
all, on a day when its status page shows nothing wrong. A run started through
the API begins within a minute. So each morning `start-workflows.timer` starts
a list of workflows that somebody waits for, such as a daily check that raises
an alarm.

A listed workflow may keep a `schedule` of its own, as a spare. GitHub's timer
does not know about this one, so on a day when both fire the workflow runs twice.
A start that is tried again can also make a second run, when GitHub took the
first and the answer was lost. List only workflows that may run twice.

- `/usr/local/bin/start-workflows` starts each workflow on the list, in order.
  One that fails does not stop the others. It tries again when GitHub cannot be
  reached or has an error, and not when GitHub refuses.
- The time is `pub_start_workflows_timer_oncalendar`. If pub was down then, the
  run comes when it is back up.
- The service runs as a throwaway user and reads two files through systemd,
  and no other secret on pub.
- Toggle: `pub_start_workflows_enabled`. Setting it to `false` stops the role
  managing it. To stop the timer: `systemctl disable --now start-workflows.timer`.

The role makes `/etc/start-workflows` (`0700`) and never writes the files in
it. The list names private repositories, and this repository is public. Until
both files are there each run is skipped.

**The list (manual).** One workflow a line, on `main` unless a branch is named.
Each must have a `workflow_dispatch` trigger:

```bash
ssh pve4 'pct exec 114 -- sh -c "umask 077; cat > /etc/start-workflows/targets"' <<'LIST'
<owner>/<repo> <file>.yml
LIST
```

**The token (manual; rotate every year).** A fine-grained personal access
token of its own, not the one the viewport producers share. Resource owner:
the account that owns the repositories. Repository access: **only select
repositories**, the ones on the list. Permissions: **Actions, read and
write**, and nothing else (GitHub adds Metadata, read). Name `start-workflows
pub`, expiry **one year**. From your own terminal, not through an agent:

```bash
read -rsp 'GitHub token: ' T && echo && printf '%s' "$T" | ssh pve4 \
  'pct exec 114 -- sh -c "umask 077; cat > /etc/start-workflows/github-token"' ; unset T
```

Check both. This starts nothing, and prints when the token expires:

```bash
ssh pve4 'pct exec 114 -- /usr/local/bin/start-workflows --check'
```

Then start them once. Only this shows that the token may start a workflow:

```bash
ssh pve4 'pct exec 114 -- systemctl start start-workflows'
ssh pve4 'pct exec 114 -- journalctl -u start-workflows -n 20 --no-pager'
```

Rotation record. Add a row each time:

| Seeded | Expires |
|---|---|
| 2026-12-27 | 2027-12-27 05:00 UTC |

**What the token could do if it leaked:** on the listed repositories only, it
could start, cancel and re-run workflows, switch one off, and read or delete run logs
and artifacts. It cannot read or change code, issues or settings. Revoke it
under GitHub → Settings → Developer settings → Fine-grained tokens.

**When it stops.** The unit is marked failed, and nothing on pub says so
anywhere else. A listed workflow with a `schedule` of its own still runs, late.
One without does not run until something else starts it. So if one of the listed
workflows checks on the others, leave it a `schedule` of its own: it can then
still report, late, that they have stopped. Look here when a listed workflow has
gone quiet, and when you rotate the token:

```bash
ssh pve4 'pct exec 114 -- systemctl status start-workflows.service start-workflows.timer'
```

## brasenia viewport runtime (#140)

pub also runs brasenia's long-running viewport programs
([brasenia#26](https://github.com/lentago/brasenia/issues/26) Phase 2) from
the same role-managed `/srv/brasenia` checkout. All are stdlib Python 3.11+
(Debian 12 ships 3.11). All but two are credential-free: their only inputs
are the share, the public GitHub API, and (for the fleet producer) a
read-only mount of the job queue. The home producer holds a Home Assistant
token (brasenia ADR-0014) and the grafana producer a Grafana Cloud Viewer
token (brasenia ADR-0017). They write only under `/srv/www/viewport`, which
is why they run here and not on LXC 118 (no NAS mount, by design).

- `brasenia-compositor.service` ranks the pane bus every second and writes
  `viewport/current.json` (`python3 -m compositor`, WorkingDirectory
  `/srv/brasenia`).
- `brasenia-focus.service` turns session beacons in `viewport/focus/` into
  open-PR panes every 30 s (`python3 -m focus_producer`, WorkingDirectory
  `/srv/brasenia/producers/focus`). It shares the GitHub token with
  `brasenia-prs`: `LoadCredential=github-token:/etc/brasenia/github-token`
  (brasenia ADR-0021, #280). The role creates that file empty and root-only
  the first time, because systemd won't start a unit whose credential path is
  missing, and never writes it again. Empty, the producer reads anonymously.
  Seed it as below.
- `brasenia-pipeline.service` (#148, brasenia#36) reads
  `http://pub.lan/viewport/pipeline.json` every 15 s and keeps
  `viewport/panes/change-pipeline/` up while a change is in flight
  (`python3 -m pipeline_producer`, WorkingDirectory
  `/srv/brasenia/producers/pipeline`). While the document is a 502 (drosera's
  producer not yet deployed on LXC 105) it logs "unreadable" and writes
  nothing.
- `brasenia-family-brief.service` (#163, brasenia#48) reads
  `http://pub.lan/family-brief/latest.json` every 60 s
  (`pub_viewport_family_brief_interval`) and keeps
  `viewport/panes/family-today/` up as an `ambient` pane while the brief is
  dated today or yesterday (`python3 -m family_brief_producer`,
  WorkingDirectory `/srv/brasenia/producers/family-brief`). An older brief
  removes the pane; an unreachable document leaves it to its 30-minute TTL.
  The unit needs brasenia#48 on `main`: until then the module is missing and
  the unit restarts every 10 s, then comes up on its own once the next pull
  brings the producer in.
- `brasenia-home.service` (#180, brasenia#86) reads Home Assistant's REST API
  (`pub_viewport_home_ha_url`, default `http://homeassistant.lan:8123`) every
  60 s and keeps `viewport/panes/home/` and `viewport/panes/weather/` up as
  `ambient` panes (`python3 -m home_producer`, WorkingDirectory
  `/srv/brasenia/producers/home`). Its token is a systemd credential:
  `LoadCredential=ha-token:/etc/brasenia/ha-token` hands it to this unit
  alone, and `ConditionPathExists=` skips the unit until the file exists.
  The role creates `/etc/brasenia/` (0700 root) and never writes the token;
  seed it as below. `pub_viewport_home_hide` lists entity ids to keep off the
  pane. `pub_viewport_home_lights` and `pub_viewport_home_blocks` name
  switches as `ENTITY_ID=NAME`: a light is counted under Lights on, a block
  shows on the Blocks card as Blocked or Allowed (brasenia#171).
  `pub_viewport_home_homework` (default `todo.homework`) names the
  to-do list for the kid-facing homework pane; the producer also reads
  `signals/homework.jsonl` every 3 s and applies the Roku remote's ticks to
  that list with `todo.update_item`, its one Home Assistant write
  (brasenia ADR-0025). Set it empty to turn both off.
- `brasenia-fleet.service` (#180, brasenia#86) reads the claytonia job queue
  at `/srv/claude-jobs` (the read-only `mp1` mount below) every 60 s and keeps
  `viewport/panes/fleet/` up as an `ambient` pane (`python3 -m
  fleet_producer`, WorkingDirectory `/srv/brasenia/producers/fleet`). It
  carries `ExecStartPre=/usr/bin/mountpoint -q` for both mounts. It opens heartbeats,
  claim records and run `.meta` files, never a prompt or a log.
- `brasenia-prs.service` (#278, brasenia#134) reads GitHub's search API and
  keeps `viewport/panes/prs/` up as an `ambient` pane: the `lentago` org's
  pull requests, newest event first, with each one's merge status (`python3 -m
  prs_producer`, WorkingDirectory `/srv/brasenia/producers/prs`). It cycles
  every 60 s (`pub_viewport_prs_interval`) and refreshes from search every 2
  minutes. It loads the same GitHub token as `brasenia-focus` (above), and
  needs no mount beyond the share.
- `brasenia-links.service` (brasenia#97, brasenia ADR-0018) keeps the
  household's standing slots on the bus. A standing slot is a web page the
  household keeps on the wall as a resting pane, saved in
  `viewport/configure.html` as a `link.<pane-id>` rubric setting.
  - **What it does:** every `pub_viewport_links_interval` seconds (30) it reads
    the validated slots from `viewport/rubric.json`. It keeps one
    manifest-only link pane per slot under `viewport/panes/`: a pane that
    names a web page instead of shipping `pane.html` (brasenia ADR-0016).
  - **How it runs:** `python3 -m links_producer`, WorkingDirectory
    `/srv/brasenia/producers/links`. It needs no credential and no mount
    beyond the share.
  - **Before brasenia#104 is in pub's checkout:** the module is missing, so
    systemd restarts the unit every 10 s until `brasenia-update` (or this
    play) brings it in.
  - **On screen:** its panes show only once the compositor runs with
    `--link-panes` and LXC 118's renderer can show web pages (#205). Until
    then the rubric board lists them as `off`.
- `brasenia-grafana.service` (#202, brasenia#98, brasenia ADR-0017) renders
  Grafana Cloud dashboards through the stack's render API and keeps one
  `ambient` pane per dashboard under `viewport/panes/` (`dashboard.png` and a
  `pane.html` that frames it). Grafana needs a login, so a dashboard can't be
  a link pane; pub holds the token instead and LXC 118 stays credential-free.
  - **What it renders:** `pub_viewport_grafana_slots`, one pane per slot
    (default: `grafana-infra`, the `firewalla-infra-health` dashboard). The
    role writes them to `/etc/brasenia-viewport/grafana-slots.json` (0644: not
    secret, and outside the root-only `/etc/brasenia/` so the `brasenia` user
    can read it), validating the file with the producer's own parser first,
    and restarts this unit alone when it changes. Slot keys and defaults are in
    brasenia's `producers/grafana/README.md`. Each slot re-renders every
    `refresh_s` (300 s), and a failure backs off up to an hour.
  - **How it runs:** `python3 -m grafana_producer --grafana-url
    https://lentago.grafana.net`, WorkingDirectory
    `/srv/brasenia/producers/grafana`. Its token is a systemd credential:
    `LoadCredential=grafana-token:/etc/brasenia/grafana-token` hands it to this
    unit alone, and `ConditionPathExists=` skips the unit until the file
    exists. The role never writes the token; seed it as below.
    `RestartPreventExitStatus=2` stops it restarting on a refused slot file or
    stack URL; it fails and stays down until the config is fixed.
  - **On first run:** `crop_px` (default 40) cuts Grafana's "Powered by"
    footer off the render, and it is an estimate. Look at the first
    `http://pub.lan/viewport/panes/grafana-infra/pane.html` at 1280×720; if
    the footer still shows at the frame's bottom edge, raise `crop_px` for
    that slot.

**The job-queue mount (manual, once).** Bind mounts are root@pam-only (the
terraform API token gets HTTP 403), so `mp1` is attached on pve4 by hand.
`terraform/containers.tf` declares it and ignores `mount_point`. It
hotplugs into the running container:

```bash
ssh pve4 'pct set 114 -mp1 /mnt/neptune-lentago/claude-jobs,mp=/srv/claude-jobs,ro=1'
```

Attached 2026-10-28. `ro=1` is the point: the viewport can read the queue
but never submit to it.

**The Home Assistant token (manual, once; rotate the same way).** Make a
dedicated, non-admin Home Assistant user (`brasenia`, "Can only log in from
the local network"), log in as it, and create a long-lived access token
under its Profile → Security. Then, from your own terminal (not through an
agent: the token must not land in a transcript or a shell history). The
prompt doesn't echo: paste the token and press Enter.

```bash
read -rsp 'Home Assistant token: ' T && echo && printf '%s' "$T" | ssh pve4 \
  'pct exec 114 -- sh -c "umask 077; cat > /etc/brasenia/ha-token"' ; unset T
ssh pve4 'pct exec 114 -- systemctl restart brasenia-home'
```

Home Assistant has no read-only role, so this token could operate the
house: if pub is ever suspect, delete it from the brasenia user's profile.

**The Grafana token (manual, once; rotate the same way).** The
`brasenia-viewer` service account (role Viewer) is defined in drosera
([drosera#287](https://github.com/lentago/drosera/issues/287)); don't create it
by hand. Its token is minted by hand so it stays out of Terraform state. In
the stack, **Administration → Users and access → Service accounts**, open
`brasenia-viewer`, **Add service account token**, name it `brasenia pub`, and
copy it. Then, from your own terminal (not through an agent), paste it at the
prompt, which doesn't echo:

```bash
read -rsp 'Grafana token: ' T && echo && printf '%s' "$T" | ssh pve4 \
  'pct exec 114 -- sh -c "umask 077; cat > /etc/brasenia/grafana-token"' ; unset T
ssh pve4 'pct exec 114 -- systemctl restart brasenia-grafana'
```

A Viewer token can only read dashboards. To revoke it, delete the token from
the service account in the stack; the grafana panes then leave the bus at
their TTL. `journalctl -u brasenia-grafana` stays quiet after the first
render. "redirected to a login" or "rejected the token" means the token is
missing, revoked, or not `brasenia-viewer`'s.

**The GitHub token (manual; rotate every 90 days).** `brasenia-prs` and
`brasenia-focus` share one token (brasenia ADR-0021). It's a fine-grained
personal access token on the `cpitzi` account: resource owner `cpitzi`,
repository access **public repositories**, no repository or account
permissions, expiry **90 days**, name `brasenia pub`. Mint it under GitHub →
Settings → Developer settings → Fine-grained tokens. Then, from your own
terminal (not through an agent), paste it at the prompt, which doesn't echo.
Both units restart, because `LoadCredential=` copies the file only when a
unit starts:

```bash
read -rsp 'GitHub token: ' T && echo && printf '%s' "$T" | ssh pve4 \
  'pct exec 114 -- sh -c "umask 077; cat > /etc/brasenia/github-token"' ; unset T
ssh pve4 'pct exec 114 -- systemctl restart brasenia-prs brasenia-focus'
```

Then run the check. It reads the token on pub and prints the results but
never the token:

```bash
ssh pve4 'pct exec 114 -- /usr/local/sbin/brasenia-github-token-check'
```

- `token accepted: core limit 5000` means GitHub took the token. `token
  expires:` gives the date for the record below.
- `check runs readable` (exit 0) settles ADR-0021's open question: the focus
  producer can read `GET …/commits/{ref}/check-runs` with this token.
- `check runs refused` (exit 2) means GitHub won't let a fine-grained token
  read check runs. The focus producer then needs the ADR's fallback (GraphQL
  `statusCheckRollup`, or check runs read without the token); raise it on
  brasenia#31.
- `token rejected` or `empty` (exit 1) means the seed didn't land. Run the
  `read -rsp` step again.

Rotation record. Add a row at each seed; the next rotation is due before the
expiry:

| Seeded | Expires | Check runs |
|---|---|---|
| 2026-11-04 | 2027-02-02 19:19 UTC | readable |

A leaked token can only read what anyone can read, but it spends your
personal rate limit and acts as you. To revoke it, delete it under
Fine-grained tokens. To pause it without revoking, empty the file (`: >
/etc/brasenia/github-token` on pub) and restart both units. Don't delete the
file: a missing credential path stops both units from starting. Under
ADR-0021 a producer falls back to anonymous reads on a 401 or an empty file.
That takes effect once the producers read the token (brasenia#137 for the PRs
pane, brasenia#31 for focus). Until then both read anonymously whatever the
file holds.

All are `Type=simple`, `Restart=always`, and run as the unprivileged
`brasenia` system user in the `webdrop` group. The share is a CIFS mount that
forces every file to uid/gid 1000 at mode 0770, so gid-1000 membership is
what grants writes (Caddy sits in the same group for reads); the role ensures
the group and the user. It creates `/srv/www/viewport/{panes,focus,state}`
(only when `/srv/www` is mounted) and leaves their ownership and mode to the
share. Each unit carries `RequiresMountsFor=/srv/www`, so it orders after the
share's mount unit, and `ExecStartPre=/usr/bin/mountpoint -q /srv/www`, so it fails
rather than writing to the container rootfs when the share is missing. A
failed start is retried by `Restart=always` every 10 s, and
`StartLimitIntervalSec=0` removes the start-rate limit, so a unit waits out
any outage and starts on its own when the mount returns. The trade-off: a
share that is missing for good (or the hand-attached `mp1` jobs mount for
`brasenia-fleet`) is a retry loop every 10 s with the unit in `activating
(auto-restart)`, not a quiet skip, and failed-unit monitoring sees it. The
check tests only that a mount is present, not that the NAS answers; a hung
mount passes it. In
this container the share is an LXC bind mount (`mp0`) present before init
starts, so the check only ever bites on a mount blip or a misconfigured rebuild; the
compositor also creates the three directories itself on start. Toggle:
`pub_viewport_enabled`.

**How new code goes live.** `brasenia-update` (above) pulls `/srv/brasenia`
every 15 minutes and restarts the brasenia services when the pull moves `HEAD`, so
a merge to brasenia `main` is running on pub within about 15 minutes;
`systemctl start brasenia-update` deploys at once. Re-running the play also
restarts the services if the checkout or a unit file changed.

**Health check:**

```bash
systemctl status brasenia-compositor brasenia-focus brasenia-pipeline brasenia-family-brief brasenia-home brasenia-fleet brasenia-prs brasenia-links brasenia-grafana && curl -s http://pub.lan/viewport/current.json
```

All nine units should be `active (running)`, except `brasenia-home` and
`brasenia-grafana` before their tokens are seeded (inactive, "start condition
unmet"). With an empty bus, `current.json`
points at the briefing (`http://pub.lan/brief/…`). Logs:
`journalctl -u brasenia-compositor -u brasenia-focus -u brasenia-pipeline -u brasenia-family-brief -u brasenia-home -u brasenia-fleet -u brasenia-prs -u brasenia-links -u brasenia-grafana`.
A live family-brief producer logs `family-today: brief of <date> rendered for
<date>`, and `/srv/www/viewport/panes/family-today/manifest.json` reads
`"class": "ambient"`.

## Signal sink (#165)

Everything else pub serves is static. `pub-signals` is the one write path: a
page served here can record a checkbox ticked or cleared, and whatever acts on
it reads the log back later. It is stdlib Python and credential-free, like the
viewport programs, and runs as the `pub-signals` system user in the share's
gid-1000 `webdrop` group, the same write path they use.

- **Route.** Caddy proxies `/api/signals*` to `127.0.0.1:8620`
  (`pub_signals_port`; the Caddyfile hard-codes the port, so change both
  together). The service binds localhost only, so the route is the only way in.
- **Write.** `POST /api/signals/<namespace>` with a JSON object `{"id",
  "action", "label"}` appends one line to
  `/srv/www/signals/<namespace>.jsonl` (`ts` in UTC, `id`, `action`, `label`
  when given, and `client` from `X-Forwarded-For`). `label` is optional
  context for whoever reads the log.
- **Read.** `GET /api/signals/<namespace>` returns `{"namespace", "state"}`,
  the latest action per id, which is what a page needs to show which boxes are
  already ticked. `GET /api/signals` lists the allowed namespaces and actions.
  The raw log is also served statically at `http://pub.lan/signals/`, and the
  workstation reads it at `/mnt/lentago/web/signals/`.
- **Clients.** `pe-wiki`, a private wiki's checklist and its triage page
  (`dismiss`, `undo`, `pursue`, `dismiss-company`),
  and `rubric`, brasenia's viewport configurator at
  `http://pub.lan/viewport/configure.html`. That page records `set` with the
  new value in `label`, or `undo` to return a setting to its default. The
  brasenia compositor reads `signals/rubric.jsonl` and applies the latest
  action per setting (lentago/brasenia ADR-0011). And `homework`, the
  brasenia Roku app's homework checklist: `done` ticks an item and `undo`
  unticks it, with the item's uid as `id`; brasenia's home producer applies
  them to the Home Assistant list (lentago/brasenia ADR-0025).
- **Limits.** Namespaces (`pub_signals_namespaces`, first client `pe-wiki`)
  and actions (`pub_signals_actions`: `dismiss`, `undo`, `set`, `pursue`,
  `dismiss-company`, `done`; one list shared by every namespace, so each
  reader ignores the actions it doesn't use) are
  allowlists; any
  other value answers 404 or 400. Bodies over 4 KiB answer 413, ids are capped
  at 300 characters and labels at 500. A LAN client can append bounded lines to
  known files and nothing else.
- **No acknowledgements.** The sink never rewrites a log. The consumer works
  out what is still pending by comparing the log with its own state (an id
  whose latest action is `dismiss` and that it still shows), so applying a
  signal twice is harmless and nothing has to be marked done here.

The unit carries the same `RequiresMountsFor` / `ExecStartPre=mountpoint -q`
pair as the viewport units, so it fails and retries rather than writing to the container
rootfs when the share is missing. Toggle: `pub_signals_enabled`. Adding a
client is a namespace in the defaults and a re-run of the play.

**Health check:**

```bash
systemctl status pub-signals && curl -s http://pub.lan/api/signals
curl -s -X POST http://pub.lan/api/signals/pe-wiki -d '{"id":"healthcheck","action":"undo"}'
```

The first call lists the namespaces and actions; the POST answers
`{"ok": true, ...}` and appends a line (an `undo` for an id nothing shows is a
no-op for any consumer). Logs: `journalctl -u pub-signals`.

## Rebuild flow

1. `terraform apply` (recreates LXC 114 per `terraform/containers.tf`).
2. Run the play (above) against the fresh container.
3. Seed the rclone secret (above).
   Write the workflow starter's list and token again ([above](#workflow-starter-483)).
4. Confirm per the acceptance criteria in kalmia#54: the timer is active and
   a manual run exits 0 and populates `/srv/www/brief/`.
5. Run the viewport health check (above): both brasenia services active and
   `http://pub.lan/viewport/current.json` present.
