# Resource pools per purpose (#387, docs/guest-profiles.md § Pools): the PVE
# tree's Pool View shows one folder per pool. Tags filter, pools group. A
# guest is in at most one pool. The `claytonia` pool and its workers (110 –
# 112, 116, 117) belong to lentago/claytonia and are left alone.
#
# NEVER set `pool_id` on a VM or container resource. On a container it is
# ForceNew (bpg/proxmox v0.115.0) and would destroy and recreate the guest.
# Membership lives only in the `proxmox_pool_membership` resources below; it
# is stored in PVE's user.cfg, not in the guest config, so no guest diffs.

locals {
  pools = {
    home      = "Household: Home Assistant, the wall display, the kiosk"
    dev       = "Workstations, testbeds and benches"
    platform  = "Shared services: observability, web, automation"
    ci        = "GitHub Actions runners"
    k8s       = "k3s cluster nodes"
    minecraft = "The LAN Minecraft servers"
  }

  # Rule: class ci_runner goes to `ci`; otherwise the pool comes from `area`.
  # No default: an area missing here (e.g. `agents`) fails the plan.
  pool_by_area = {
    home          = "home"
    dev           = "dev"
    infra         = "platform"
    observability = "platform"
    web           = "platform"
    automation    = "platform"
    publishing    = "platform"
    k8s           = "k8s"
    minecraft     = "minecraft"
  }

  guest_pool = {
    for k, g in local.guest_meta : k => g.class == "ci_runner" ? "ci" : local.pool_by_area[g.area]
  }

  # VMID per guest_meta key. Indexed without a default below, so a guest added
  # to guest_meta without an entry here fails the plan.
  guest_vm_ids = {
    haos               = proxmox_virtual_environment_vm.haos.vm_id
    xws                = proxmox_virtual_environment_vm.xws.vm_id
    "xubuntu-test"     = proxmox_virtual_environment_vm.testbed["xubuntu-test"].vm_id
    "fedora-xfce-test" = proxmox_virtual_environment_vm.testbed["fedora-xfce-test"].vm_id
    grafana_stack      = proxmox_virtual_environment_container.grafana_stack.vm_id
    n8n                = proxmox_virtual_environment_container.n8n.vm_id
    pub                = proxmox_virtual_environment_container.pub.vm_id
    gha_runner         = proxmox_virtual_environment_container.gha_runner.vm_id
    brasenia           = proxmox_virtual_environment_container.brasenia.vm_id
    "k3s-1"            = proxmox_virtual_environment_container.k3s["k3s-1"].vm_id
    "k3s-2"            = proxmox_virtual_environment_container.k3s["k3s-2"].vm_id
    pe_publish         = proxmox_virtual_environment_container.pe_publish.vm_id
    minecraft_runner   = proxmox_virtual_environment_container.minecraft_runner.vm_id
    minecraft_runner_2 = proxmox_virtual_environment_container.minecraft_runner_2.vm_id
    minecraft_runner_3 = proxmox_virtual_environment_container.minecraft_runner_3.vm_id
    minecraft_lan      = proxmox_virtual_environment_container.minecraft_lan.vm_id
    minecraft_java     = proxmox_virtual_environment_container.minecraft_java.vm_id
    minecraft_java_2   = proxmox_virtual_environment_container.minecraft_java_2.vm_id
    kiosk_sim          = proxmox_virtual_environment_container.kiosk_sim.vm_id
    pm_publish         = proxmox_virtual_environment_container.pm_publish.vm_id
  }
}

# bpg/proxmox v0.115.0 has no `proxmox_pool` rename: this is the current name.
resource "proxmox_virtual_environment_pool" "this" {
  for_each = local.pools

  pool_id = each.key
  comment = each.value
}

# guest_meta key renamed with the host (#439): keeps VM 102 in its pool.
moved {
  from = proxmox_pool_membership.guest["xubuntu_ws"]
  to   = proxmox_pool_membership.guest["xws"]
}

resource "proxmox_pool_membership" "guest" {
  for_each = local.guest_pool

  pool_id = proxmox_virtual_environment_pool.this[each.value].pool_id
  vm_id   = local.guest_vm_ids[each.key]

  lifecycle {
    precondition {
      condition     = length(setsubtract(keys(local.guest_vm_ids), keys(local.guest_meta))) == 0
      error_message = "guest_vm_ids in pools.tf has a key that isn't in local.guest_meta."
    }
  }
}
