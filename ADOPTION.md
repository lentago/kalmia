# Adoption runbook — a fresh machine to a working workstation

**What you're about to do:** take a machine with a fresh Linux desktop on it and
turn it into a configured cloud-infrastructure workstation, with one command:
Docker, the AWS CLI, Terraform, Kubernetes tools, Node, Go, Python, VS Code,
Claude Code and a tidy shell prompt. The tool that does it is
[Ansible](https://docs.ansible.com/), which reads a list of "roles" (each one a
small, repeatable setup recipe) and makes the machine match them. Run it twice
and the second run changes nothing.

**Why bother:** a donated or second-hand machine is only useful once somebody
has set it up, and "somebody" is usually you, at night, from memory. This runs
the same setup every time, and the last step proves the machine matches it.

**Time:** unrecorded, because the drill has not been run yet (see the status
line below). Most of the run is unattended package downloads, so your network
sets the pace. Once the drill is recorded, the elapsed time in its receipt is
the honest number.

> **Status: not yet run.** No one has timed this runbook start to finish on a
> pristine machine. The recorded drill will run on a bare-metal Intel NUC
> (NUC6i3SYB, i3-6100U, 8 GiB RAM, 120 GB M.2 SATA SSD; its firmware reports
> chassis type 3, "Desktop") with the `ubuntu_laptop` profile on Ubuntu Desktop
> 26.04 LTS. That is the only bare-metal profile, and
> its pristine first run is the one path nobody has proven
> ([#14](https://github.com/lentago/kalmia/issues/14)).
> **Receipt:** `RECEIPT-LINK-PENDING` — this line will link a file under
> `receipts/` once the drill is recorded
> ([#281](https://github.com/lentago/kalmia/issues/281)). Until then, treat
> every step below as written but unproven on this hardware.

The other four profiles (`xubuntu`, `fedora`, `crostini`, `baguette`) are
validated from a pristine box; see the [README status](README.md#status). This
runbook uses `ubuntu_laptop` as the worked path, and says where the others
differ.

## Before you start the clock

The clock runs from **"fresh OS installed, logged in at the desktop"** to
**"all the checks below are green."** Everything in this list happens before it.

- [ ] A supported OS is installed on the machine and you are logged in at the
      desktop as an ordinary user (not root). For the worked path that is
      **Ubuntu Desktop 26.04 LTS**; other profiles are in the
      [README table](README.md#targets-profiles).
- [ ] The machine is on a wired or reliable network. The run downloads several
      hundred megabytes from GitHub, Docker, Microsoft, AWS and others.
- [ ] You know your account's `sudo` password. The play installs system
      packages with `sudo`, and it will stop and ask.
- [ ] A terminal is open (on Ubuntu, press `Ctrl+Alt+T`).
- [ ] You have read the next three heads-ups. They say what the run changes
      on your machine beyond installing tools.

> **Heads up: the profile will not pick itself on a desktop PC.** The play
> works out your profile from the machine's facts. It picks `ubuntu_laptop`
> only when the firmware says the chassis is a laptop. A NUC, a mini PC or a
> tower reports "Desktop" or "Mini PC", so autodetect finds nothing and stops
> with "Could not autodetect the workstation profile." Name the profile
> yourself, as step 3 does. Skip this if your machine is a real laptop, but
> naming it anyway does no harm.

> **Heads up: repository cloning is on, and it points at Lentago Labs.** The
> `ubuntu_laptop` profile turns `clone_repos` on, and the org it clones from
> defaults to `lentago`. Without a signed-in GitHub CLI the run clones nothing
> and says so loudly; it does not fail. If you are not Lentago, you almost
> certainly want it off, so step 3 passes `-e clone_repos=false`. To clone your
> own org's repositories instead, see
> [Optional: clone your own repositories](#optional-clone-your-own-repositories).

> **Heads up: what else the `ubuntu_laptop` profile changes.** Besides the
> tools, the run:
>
> - installs and starts the **SSH server** (`openssh-server`), so the machine
>   accepts logins over the network on port 22. The play leaves its settings at
>   Ubuntu's defaults. If you do not want remote logins, stop it afterwards
>   with `sudo systemctl disable --now ssh`;
> - adds you to the **`docker` group**, which on Linux is as good as root:
>   anyone logged in as you can run any container as the machine's
>   administrator;
> - installs the **Dash to Panel** GNOME extension, which replaces the top bar
>   and the Ubuntu Dock with one panel at the bottom of each screen. Turn it
>   off in the Extensions app if you prefer the stock desktop;
> - **deletes `/etc/claude-code/managed-settings.json`** if it exists, a
>   leftover from a retired role that is being removed
>   ([#456](https://github.com/lentago/kalmia/issues/456)). If your
>   organisation puts Claude Code policy in that file, copy it somewhere safe
>   first and put it back after the run, or wait for #456.

## Your values

Fill these in once. Every step below that needs one is marked with the same
`‹…›` shape, so you cannot miss it.

| Placeholder | What to put there | Your value |
|---|---|---|
| `‹YOUR-USER›` | the login name you use on this machine (`whoami` prints it) | |
| `‹PROFILE›` | the profile for your machine; `ubuntu_laptop` on the worked path | |

There is no secret in this runbook and none goes in the repo. The only
credential the setup can use is a GitHub token for the optional cloning step,
and you type that into your own shell, never into a file here.

## The drill

Start the clock. Note the elapsed time at each step; the slowest one goes in
your receipt.

| # | Step | Check it's green |
|---|---|---|
| 1 | **Make sure `git` and `curl` exist, and refresh the package list.** `sudo apt update && sudo apt install -y git curl` | `git --version` and `curl --version` both print a version. |
| 2 | **Clone this repo and enter it.** `git clone https://github.com/lentago/kalmia.git && cd kalmia` | `ls bootstrap.sh site.yml` lists both files. |
| 3 | **Run the bootstrap with your profile named.** `WORKSTATION_PROFILE=‹PROFILE› ./bootstrap.sh -e clone_repos=false --ask-become-pass` (for the worked path: `WORKSTATION_PROFILE=ubuntu_laptop ./bootstrap.sh -e clone_repos=false --ask-become-pass`). It installs Ansible, the one Ansible collection the roles need, then runs the play. Type your `sudo` password when it asks. | The run ends with a play recap line for `localhost` showing **`failed=0`** and **`unreachable=0`**. |
| 4 | **Log out and back in.** The play adds you to the `docker` group, and a group change only reaches your shell at your next login. | You are at the desktop again, and `groups` includes `docker`. |
| 5 | **Open a new terminal and run the tool checks** from [the list below](#the-checks). | Every line prints a version or the expected output. |
| 6 | **Run the same command again.** `cd ~/kalmia && WORKSTATION_PROFILE=‹PROFILE› ./bootstrap.sh -e clone_repos=false --ask-become-pass` (adjust the path to wherever you cloned). A correct setup has nothing left to change. | The recap shows **`changed=0 failed=0`**. |

Stop the clock.

> **Heads up (step 3).** Pass `--ask-become-pass`, or the first `sudo` step can
> fail partway through a long run. The play's `ansible.cfg` sets
> `become_ask_pass = False`, so without the flag it relies on sudo having
> cached your password, and that cache expires after about fifteen minutes by
> default.

> **Heads up (step 3).** The first run upgrades every installed package
> (`base_system_upgrade` is on by default), so it can take much longer than
> later runs, and a new kernel may be waiting for a reboot afterwards. To
> install the toolchain without touching existing packages, add
> `-e base_system_upgrade=false`.

> **Heads up (step 3, the `ubuntu_laptop` profile on a non-laptop).** This
> profile also installs TLP, which is battery power management, and writes a
> ThinkPad-style battery charge limit (start 75%, stop 80%). TLP applies a
> limit only on hardware that supports one, and the play skips its read-back
> check when the battery files do not exist, so a NUC should pass. If step 3
> stops in the `power` role, note the message in your receipt and re-run with
> `-e enable_tlp=false` to skip the role.

## The checks

"Working" means all of these pass, from a fresh terminal, as your ordinary
user, after step 4. Each one is a tool a role installed (named in the second
column), so a failure points you at the role to look at.

| # | Run this | Expect | Role |
|---|---|---|---|
| C1 | `docker run --rm hello-world` | prints "Hello from Docker!" with no `sudo` | `containers` |
| C2 | `docker compose version` | prints a version | `containers` |
| C3 | `aws --version` | `aws-cli/2.…` | `cloud_tools` |
| C4 | `terraform version` | `Terraform v…` | `cloud_tools` (via `tfswitch`) |
| C5 | `kubectl version --client` | prints a client version | `cloud_tools` |
| C6 | `helm version --short` | prints a version | `cloud_tools` |
| C7 | `node --version` and `go version` | a Node LTS version; `go1.23.6` | `languages` |
| C8 | `python3 --version` | `Python 3.…` | `languages` |
| C9 | `claude --version` | prints a version | `editors` |
| C10 | `code --version` | prints a version | `editors` |
| C11 | `command -v starship jq yq fzf rg tmux direnv` | all seven paths print | `cli_tools` |
| C12 | Open a new terminal window and look at the prompt. | The two-line [Starship](https://starship.rs/) prompt, not the plain `user@host:~$` one | `shell` |
| C13 | `systemctl is-active tlp docker` | `active` twice | `power`, `containers` |
| C14 | Step 6's re-run | `changed=0 failed=0` | all |

> **Heads up (C4).** Terraform comes from a step that is allowed to fail
> quietly: if the download hiccups the play carries on, and C4 is where you find
> out. Run step 3 again: it retries the download, and that run will report the
> Terraform task as changed. Then do step 6, which should now report
> `changed=0`. Skip this if C4 passed.

> **Heads up (C7, C9, C12).** `node`, `claude` and the prompt come from your
> shell's startup file, which the play edits. A terminal that was already open
> during step 3 will not see them. That is why step 5 says "new terminal."

**How you know it worked:** C1 to C14 all pass, and step 6 reported
`changed=0`. Write the time on the clock into the receipt below.

## If a step goes red

- **Step 3 stops with "Could not autodetect the workstation profile."** You did
  not pass `WORKSTATION_PROFILE`. Pass it, as written.
- **Step 3 stops on one task.** Read the line that starts `fatal:`; it names
  the task and the role. Re-run step 3 once, since a flaky download is the
  usual cause. If it fails the same way twice, note the task name and open an
  issue on [lentago/kalmia](https://github.com/lentago/kalmia/issues) with the
  task name and the last twenty lines of output.
- **C1 says "permission denied" on the Docker socket.** You skipped step 4.
  Log out and back in.
- **Step 6 reports `changed` above zero.** Run it once more. If the same tasks
  still change, that is a real finding: record which tasks in the receipt.

## Optional: clone your own repositories

Skip this if you do not want repositories cloned onto the machine.

The `repos` role installs the GitHub CLI and clones your personal repos and one
organization's repos into `~/repos/<owner>/<name>`. It needs you signed in to
GitHub first.

1. Run `gh auth login` and follow the prompts (or `export GH_TOKEN=‹YOUR-TOKEN›`
   for the current shell only). **Never write the token into a file, a
   command you save, or this repo.**
2. Name your organization: `export GITHUB_ORG=‹YOUR-ORG›`. Always set it. If
   you leave it alone it stays `lentago`, and the role would clone Lentago
   Labs' repositories onto your machine.
3. Re-run step 3 without `-e clone_repos=false`, adding `--tags repos` to run
   only this role.

**Check it's green:** `ls ~/repos/` lists a folder for your GitHub user and one
for `‹YOUR-ORG›`.

## Receipt

Copy this table into a new file under `receipts/` named
`<date>-<operator>-<profile>.md`, in the shape of
[monarda's receipt](https://github.com/lentago/monarda/blob/main/receipts/2026-10-12-agent-run.md),
and link it from the status line at the top of this file.

| Field | Value |
|---|---|
| Date of drill | |
| Operator | |
| kalmia version tested (commit) | |
| Target machine and profile | |
| OS and version | |
| **Total elapsed time** | |
| All checks green? (Y/N) | |
| Slowest step (bottleneck) | |
| Notes and follow-ups | |

## What this runbook does not cover

- **The Proxmox layer** (`terraform/`) and the machine images (`forge/`). They
  are separate units with their own docs.
- **The k3s role.** It records its own timed drill, in
  [#231](https://github.com/lentago/kalmia/issues/231).
- **Hosts that get extras by name.** The `dev_host` and `claude_transcripts`
  roles switch on for specific Lentago hostnames only, so on your machine they
  stay off.

> 🌱 **Lentago Labs** is a pro-bono operations practice for organizations that
> run on volunteers, donations, and one overworked tech person. Everything here
> is free to take, and we practice what we publish: our own estate runs this
> way, in the open. Start at the [org profile](https://github.com/lentago).
