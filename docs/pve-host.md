# Proxmox VE node substrate — storage safety, the mount hook, Bluetooth and the console desktop

Every guest disk lives on its node's `local-lvm` thin pool, on a single SSD.
Guests are provisioned well past pool size on pve4 and pve5 (123% and 157% at
the 2026-10-25 audit), so a pool that fills takes every guest on that node
down with it. Three layers keep that from happening:

| Layer | Where | What |
|---|---|---|
| Autoextend | `pve-host.yml` → `pve_host` role | dmeventd grows `pve/data` by 10% at 80% full, from the VG's ~16 GiB free |
| Trim | `pve_host` role | `pve-lxc-fstrim.timer` runs `pct fstrim` on every running CT nightly at 04:30; VMs use `discard = "on"` (Terraform) plus the guest's own `fstrim.timer` |
| Alert | [drosera](https://github.com/lentago/drosera) | `lvm_thin_pool_*_percent` textfile metrics and the thin pool and root filesystem rules in its "On-prem availability" alert group |

## Apply

PVE nodes have no Ansible, so the play is pushed from a workstation whose
SSH key root accepts:

```bash
ansible-playbook -i pve3,pve4,pve5, -u root pve-host.yml --check --diff
ansible-playbook -i pve3,pve4,pve5, -u root pve-host.yml
```

## Autoextend headroom

Each node's VG has about 16 GiB unallocated. 10% of a 141 GiB pool (14 GiB)
fits that once; after one extension the VG is spent and the alert is the only
remaining guard.

## `local` holds no guest disks

`local` is a directory on each node's root filesystem. A VM disk there can
fill the hypervisor's `/` (xws did, at 32 of 68 GiB, until it moved to
`local-lvm` on 2026-10-24). Its content types exclude `images` and `rootdir`
so new disks can't land there. `storage.cfg` is cluster-wide and not managed
by Terraform; set it once from any node:

```bash
pvesm set local --content import,backup,vztmpl,snippets,iso
```

## Guest agents

All five VMs set `agent { enabled = true }` and their images carry
`qemu-guest-agent` (HAOS ships it). LXCs have no agent; PVE reaches them
directly with `pct exec`.

## Mount hook

Bind mount points are root@pam-only (PVE rejects any non-volume `mpN` from an
API token), so the token-driven Terraform pipeline cannot give a guest a NAS
bind mount on its own. The mount hook lets it, without handing CI root (#190).
On each node in `pve_host_mount_hook_nodes` (pve3 and pve4) the `pve_host` role
installs:

| Piece | What it allows |
|---|---|
| `kalmia-mounts` user, `/var/lib/kalmia-mounts/.ssh/authorized_keys` | One key, the public half of kalmia's `PVE_MOUNT_HOOK_SSH_KEY` secret: `restrict`, accepted only `from=` LXC 115 (the apply runner), forced command |
| `/etc/sudoers.d/kalmia-mount-hook` | That user may sudo `/usr/local/sbin/kalmia-mount-attach` and nothing else |
| `/usr/local/sbin/kalmia-mount-attach` | Takes `attach <vmid> <mpN> <spec>` and runs `pct set` only when that exact triple is a line of the allowlist; a no-op if already attached |
| `/etc/kalmia/mount-hook.allow` | The allowlist, from `pve_host_mount_hook_allow` in `roles/pve_host/defaults/main.yml` |

So a leaked key can re-attach approved mounts to their approved guests and do
nothing else. It is strictly weaker than the API token CI already holds.
Every refusal is logged (`journalctl -t kalmia-mount-attach`).

**Adding a mount:** add it to `pve_host_mount_hook_allow` *and* to the
guest's mount map in `terraform/`, character for character, in one PR. Push
this play to the node **before merging**: the merge's apply calls the hook,
and a mount missing from the node's allowlist fails the apply. Pushing the
play is the root approval step. CI can never widen the allowlist itself.

```bash
ansible-playbook -i pve3,pve4, -u root pve-host.yml --check --diff
ansible-playbook -i pve3,pve4, -u root pve-host.yml
```

Every hook node gets the same allowlist. A line for a guest on another node
does nothing there: `pct set` only acts on the node's own guests.

**Adding a node:** the role installs the hook but not what the mounts need.
By hand, as root on the node, before the first guest's apply:

1. Mount the NAS share at `/mnt/neptune-lentago`: copy pve4's `/etc/fstab`
   line and its `/etc/credentials/neptune-smb.cred` (mode 0600, node to node,
   never through a repo or a workstation file).
2. Fetch the guest's container template (`pveam download local <template>`);
   `local` is per node.
3. Add the node to `pve_host_mount_hook_nodes`, pin its
   `/etc/ssh/ssh_host_ed25519_key.pub` in `terraform/pve-known-hosts`, and
   push this play to it.

**Rotating the key:** `ssh-keygen -t ed25519 -N '' -C kalmia-ci-mount-hook`,
set the private half as repo secret `PVE_MOUNT_HOOK_SSH_KEY`, put the public
half in `pve_host_mount_hook_pubkey`, push the play, then shred the local
private key.

## Bluetooth

No node currently has it: `pve_host_bluetooth_nodes` is empty because pve
and pve2, the NUCs with an Intel Wi-Fi/Bluetooth combo card (7265 and 8260,
both BT 4.2) that carried it, were retired on 2026-12-09. The capability
stays in the role. On the nodes in `pve_host_bluetooth_nodes` the role
installs `bluez` and enables `bluetooth.service`, so a Logitech keyboard and
mouse can pair to the node's console. BlueZ powers the adapter on at boot
(`AutoEnable` defaults to true) and reconnects trusted devices.

Pairing is host state, not role state: it is done once per device and kept in
`/var/lib/bluetooth`. With the device in pairing mode:

```bash
bluetoothctl --agent NoInputNoOutput
# then, inside bluetoothctl:
scan on                 # wait for the device's MAC to appear
pair <MAC>
trust <MAC>
connect <MAC>
```

`NoInputNoOutput` gives "just works" pairing, so a keyboard needs no passkey
typed blind on a headless console. Apply only this part with
`--tags bluetooth`.

## Desktop

No node currently has it: `pve_host_desktop_nodes` is empty because pve and
pve2, which carried it, were retired on 2026-12-09. The capability stays in
the role.

The nodes in `pve_host_desktop_nodes` boot to an XFCE desktop
on their console through LightDM, for the Bluetooth keyboard and mouse above.
Chromium reaches the node's own web UI at `https://localhost:8006`. The role:

| Piece | Why |
|---|---|
| `xfce4`, `xfce4-terminal`, `lightdm`, `chromium` | The desktop, about 300 MB with recommends |
| `/etc/apt/preferences.d/kalmia-pve-desktop` | Pins `network-manager`, `modemmanager`, `connman` and `avahi-daemon` to -1, so no desktop recommends can put a second network stack on a node whose bridges belong to ifupdown2 |
| `pve_host_desktop_user` (`cpitzi`), unprivileged | Debian's LightDM PAM stack refuses root. Use `su -` in a terminal for root work |
| `sleep`/`suspend`/`hibernate` targets masked | A desktop idle policy must never suspend a node: it would drop its quorum vote |
| `graphical.target` default, `lightdm` enabled | Boots to the greeter |

The login user's password is set by hand, never by the role; the account
stays locked until it is:

```bash
ssh -t root@<node> passwd cpitzi
```

Apply only this part with `--tags desktop`.
