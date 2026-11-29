# osmunda k3s node pool — the new Kubernetes platform (C01 phase 1,
# lentago/.github#119). The first guests this layer stands up for the k8s work.
# This layer owns only the two containers' *existence and shape*. The in-guest
# k3s install, the host-side LXC accommodations below, and the cluster join
# were done by hand at install time and are in no repository yet; #231
# (decided 2026-10-30) codifies them here in kalmia, not in osmunda.
#
# Placement: k3s-1 on pve5, k3s-2 on pve4 — deliberately split across two PVE
# hosts so losing a single node can't take the whole pair down at once.
#
# VMIDs 119 and 122 — the next two free IDs ascending (118 `brasenia` is the
# current top LXC; 120/121 are the `*-test` testbed VMs, 116/117 are the
# claytonia-owned bullpen pool). See README.md § Guest inventory.
#
# Unprivileged + nesting: precedent is the n8n Docker LXC (113 in
# containers.tf), which runs a containerized workload unprivileged with
# nesting + keyctl. k3s needs those same two features. The tradeoff of staying
# unprivileged (vs. a privileged LXC): the guest is UID-shifted with no direct
# host-root escape — safer on shared infra — but a handful of privileged
# operations (loading kernel modules, certain sysctls, exposing /dev/kmsg) must
# be arranged on the *host* rather than from inside the guest. That's
# acceptable: k3s ships its own userspace networking and those host-side tweaks
# are applied at install time (documented below), so this stays the repo's
# default posture — every kalmia-owned LXC is unprivileged.
#
# ─── k3s-in-LXC requirements (load-bearing; NOT expressible by this layer) ───
# Running k3s inside an unprivileged LXC needs host-side accommodations the
# bpg/proxmox provider cannot express — they are raw `lxc.*` config / host-node
# changes, not container-resource attributes. They are applied at k3s install
# time by the osmunda provisioning; recorded here so the dependency is visible
# from the guest definition itself:
#
#   * /dev/kmsg — kubelet/containerd expect this device, but an unprivileged
#     LXC has none. Provisioning creates it (commonly a boot unit doing
#     `ln -s /dev/console /dev/kmsg`, or an `lxc.mount.entry`).
#   * cgroup v2 controllers — the container must see the cpu/cpuset/memory
#     controllers delegated to it. The cluster is unified cgroup2 already and
#     k3s runs with the systemd cgroup driver; controller delegation into an
#     unprivileged guest is a host-side `lxc.cgroup2.*` / systemd-delegation
#     step done at install time.
#   * swap accounting / swap off — kubelet wants swap disabled (or explicit
#     NodeSwap config). These containers set `swap = 0` for that reason; memory
#     cgroup swap accounting on the host is assumed enabled.
#   * nesting + keyctl (set BELOW) — the only two pieces this layer *can*
#     express: nesting lets runc/containerd run nested, keyctl grants the
#     kernel keyring containerd's snapshotter needs.
#
# Any further `lxc.mount.entry` / apparmor tweaks a later add-on needs (e.g. a
# Longhorn/CSI storage driver) are likewise install-time host concerns, out of
# scope for this file.

locals {
  k3s_nodes = {
    # mac = live net0 hwaddr (pct config, 2026-11-29); must match exactly or the
    # provider changes network_interface and reboots the node.
    "k3s-1" = { vm_id = 119, node_name = "pve5", mac = "BC:24:11:CB:69:A2" }
    "k3s-2" = { vm_id = 122, node_name = "pve4", mac = "BC:24:11:96:57:55" }
  }
}

resource "proxmox_virtual_environment_container" "k3s" {
  for_each = local.k3s_nodes

  node_name     = each.value.node_name
  vm_id         = each.value.vm_id
  description   = local.guest_notes[each.key]
  tags          = local.guest_tags[each.key]
  unprivileged  = local.guest_profiles.k8s_node.unprivileged
  started       = true
  start_on_boot = local.guest_profiles.k8s_node.start_on_boot

  features {
    nesting = local.guest_profiles.k8s_node.features_nesting
    keyctl  = local.guest_profiles.k8s_node.features_keyctl
  }

  cpu {
    cores = 4
    units = local.guest_profiles.k8s_node.cpu_units
  }

  memory {
    dedicated = 6144
    swap      = local.guest_profiles.k8s_node.swap
  }

  disk {
    datastore_id = "local-lvm"
    size         = 24
  }

  network_interface {
    name   = "eth0"
    bridge = "vmbr0"
    # Pinned so a rebuild keeps its lease and Firewalla device identity.
    mac_address = each.value.mac
  }

  initialization {
    hostname = each.key

    user_account {
      keys = [local.xubuntu_ws_ssh_public_key]
    }

    dns {
      domain  = "local"
      servers = ["192.168.139.1"]
    }

    # DHCP on the LAN, with a Firewalla DHCP reservation per node (operator
    # decision, #376, written 2026-11-28 to the hosts2 file and the redis
    # policy:mac ipAllocation, per the firewalla-dhcp-reservation runbook):
    #   k3s-1 (CT 119)  BC:24:11:CB:69:A2  192.168.139.25
    #   k3s-2 (CT 122)  BC:24:11:96:57:55  192.168.139.136
    # Each is the node's current lease, so no address changes. Keep the MACs
    # above and the reservations in step: change one, change the other.
    ip_config {
      ipv4 {
        address = "dhcp"
      }
    }
  }

  operating_system {
    template_file_id = "local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst"
    type             = "debian"
  }

  lifecycle {
    # Import-only in practice: keyctl is root@pam-only (see README § Rails), so the
    # token cannot recreate these; guarded.
    prevent_destroy = true
    # template_file_id is create-only and cannot be reconciled later — same
    # guard the other created/imported containers carry (see brasenia, 118).
    ignore_changes = [operating_system, initialization[0].user_account]
  }
}
