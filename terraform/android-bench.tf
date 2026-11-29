# LXC 129 — android-bench: a disposable bench for one headless Android
# emulator, for the two SMS spikes in lentago/epigaea (#607: Android's RCS
# archival interface with a non-partner app; #608: a two-way SMS/MMS copy with
# RCS off). The emulator needs KVM. xubuntu-ws (VM 102) has none: its CPU
# model is a named one without vmx, and it is the #601 soak host, so the bench
# gets its own guest (#379).
#
# kalmia owns only the guest's existence and shape. What runs inside it (the
# Android SDK pieces, the emulator image and the probe app) is the spike's
# runbook, kept with the spike and not in a role here: the bench is retired
# when the spikes report, and #381 tracks that removal.
#
# An LXC, not a VM: a container uses the node's KVM directly, with no nested
# virtualisation, and the token pipeline has created a dozen of this shape.
# Every VM here was imported; none has been created by the token.
#
# /dev/kvm is the one thing the token can't give it. PVE lets only root@pam
# configure device passthrough (`dev0`), like a bind mount, so after the apply
# creates the guest the operator runs, once:
#
#   ssh root@pve4.local 'pct set 129 --dev0 /dev/kvm && pct reboot 129'
#
# The resource declares no `device_passthrough` and ignores it, so that line
# stays live-only state, as imported guests' bind mounts are. A rebuild comes
# back without it and needs the same command again.
#
# Disposable: no bind mounts, no keyctl, nothing in the guest that the runbook
# can't download again, so it is pipeline-recreatable and carries no
# prevent_destroy.

resource "proxmox_virtual_environment_container" "android_bench" {
  node_name     = "pve4"
  vm_id         = 129
  description   = "android-bench: disposable bench for one headless Android emulator, for the SMS spikes lentago/epigaea#607 and #608. /dev/kvm is passed through by hand as root@pam (dev0); see terraform/android-bench.tf. Retire when the spikes report (#381).\n"
  unprivileged  = true
  started       = true
  start_on_boot = true

  features {
    nesting = true # systemd in an unprivileged Debian 12 guest
  }

  cpu {
    cores = 4
    # Batch work, as for the CI runners: an emulator boot yields to pve4's
    # services, runners and k3s-2 when the node's 6 cores are contended.
    units = 50
  }

  memory {
    # One emulator with 4 GiB of guest RAM plus its own overhead. A cgroup
    # cap, not a reservation. It takes pve4's LXC caps from 60.5 to 66.5 GiB
    # (2.14 x RAM), over the proposed 2 x rule in docs/guest-profiles.md,
    # until the bench is retired.
    dedicated = 6144
    swap      = 512
  }

  disk {
    datastore_id = "local-lvm"
    # Emulator, platform tools, one unpacked system image and one AVD's
    # userdata, with room to spare.
    size = 24
  }

  network_interface {
    name   = "eth0"
    bridge = "vmbr0"
    # Pinned so a rebuild keeps its Firewalla device identity and quarantine
    # approval (a new MAC starts quarantined, WAN-blocked).
    mac_address = "BC:24:11:80:DA:61"
  }

  initialization {
    hostname = "android-bench"

    user_account {
      keys = [local.xubuntu_ws_ssh_public_key]
    }

    dns {
      domain  = "local"
      servers = ["192.168.139.1"]
    }

    # DHCP, as for the k3s nodes: nothing addresses this guest by IP, nothing
    # is free below the Firewalla pool, and a static address picked inside
    # the pool without a reservation could collide with a lease (#350).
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
    # operating_system: create-only. user_account: see guest-ssh-key.tf.
    # device_passthrough: /dev/kvm is set by root@pam (header above); a
    # token-driven edit of it gets HTTP 403.
    ignore_changes = [operating_system, initialization[0].user_account, device_passthrough]
  }
}
