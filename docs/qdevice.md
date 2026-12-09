# QDevice (corosync-qnetd on neptune)

`homelab-cluster` has three nodes (pve3, pve4, pve5) and a corosync QDevice
on **neptune** (the Ugreen NAS, `192.168.139.6`, UGOS on Debian 12). pve and
pve2 were removed on 2026-12-09. The setup is recorded in
[#445](https://github.com/lentago/kalmia/issues/445#issuecomment-7561879556);
codified in the `neptune` role by #447.

## Topology and votes

| Voter | Votes |
|---|---|
| pve3, pve4, pve5 | 1 each |
| QDevice (neptune, `corosync-qnetd`) | 2 (LMS algorithm) |

Expected votes 5, total votes 5, **quorum 3**. Tie-breaker: lowest node ID.
`pvecm status` shows `Flags: Quorate Qdevice`; on neptune,
`corosync-qnetd-tool -l` lists the three nodes voting ACK.

## Failure tolerance

> While qnetd is up, any **2 of the 3 nodes** can fail. While it is down, all 3
> nodes must stay up (3 of 5 votes).

A node cannot be added or removed while the QDevice is configured. Run
`pvecm qdevice remove` first.

## What the role manages

`neptune.yml` (tag `qnetd`) ensures `corosync-qnetd` is installed and
`corosync-qnetd.service` is enabled and running. Push-only, like the rest of
the role; the operator runs it:

```bash
ansible-playbook -i neptune.local, -u cpitzi neptune.yml --tags qnetd --check --diff
ansible-playbook -i neptune.local, -u cpitzi neptune.yml --tags qnetd
```

Two UGOS quirks shape it:

- **No `apt` install.** UGOS installs its own qemu, picom, vim and ctdb without
  their Debian dependencies, so apt treats the system as broken, and
  `apt --fix-broken` would pull in Debian's `qemu-system-x86` and upgrade
  `qemu-block-extra` underneath UGOS. When `dpkg-query` shows the package
  missing, the role runs `apt-get download corosync-qnetd libnss3-tools` into a
  temp directory and `dpkg -i` both; all their other dependencies were already
  installed, and neither package overwrites an existing file. In `--check`
  mode that install is skipped, not simulated.
- **The service doesn't start itself.** UGOS ships `/usr/sbin/policy-rc.d` with
  `exit 101`, so a package install neither enables nor starts qnetd. The role
  does it with `ansible.builtin.systemd`.

The role never touches `/etc/corosync/qnetd/nssdb`. It holds the cluster's CA
and signed certificate (the postinst creates it on install).

## UGOS firmware-update risk and recovery

A UGOS firmware update may reset neptune's root filesystem, removing qnetd and
its certificates. To recover:

1. Re-run the `neptune` role (`--tags qnetd`): it reinstalls the package and
   starts the service.
2. On a cluster node, `pvecm qdevice remove`, then
   `pvecm qdevice setup 192.168.139.6 --force`. This needs the temporary root
   SSH and the scp workaround below.

## Setup prerequisites (`pvecm qdevice setup`)

neptune has no direct root login (`PermitRootLogin no`), and the role does not
change that. `pvecm qdevice setup` needs root SSH from the node you run it on,
for the length of the setup only:

- **Temporary key-only root SSH on neptune:** an sshd drop-in
  (`00-qdevice-temp.conf`, `PermitRootLogin prohibit-password`) and the node's
  key in root's `authorized_keys`, restricted with
  `from="<that node's IP>"`. Remove both afterwards and confirm
  `sshd -T` reports `permitrootlogin no` again. On 2026-12-09 this was pve4
  (`192.168.139.210`).
- **Legacy scp.** UGOS forces every SSH session through
  `ForceCommand /etc/ssh/force_command.sh`, and SFTP-mode `scp` (the OpenSSH
  default) returned "No such file or directory" for a file that exists; legacy
  `scp -O` works. pvecm resets PATH to `/sbin:/bin:/usr/sbin:/usr/bin`, so for
  the length of the setup only, put a wrapper at `/usr/sbin/scp` on the node
  (`exec /usr/bin/scp -O "$@"`; no package owns that path) and remove it right
  after.
- The node's root `known_hosts` should pin neptune's host key (checked against
  neptune's own key, not trusted on first use).
