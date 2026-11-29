# Guest class profiles (ADR-0007, docs/guest-profiles.md): one entry per
# kalmia guest class, holding the attributes every guest of that class shares.
# Resources reference their class entry instead of repeating literals, so a
# profile change is a one-line edit here (#370, part of #367).
#
# Sizing stays in each resource, because it differs per guest: cores, memory,
# swap (except k8s_node), disk size, IP, MAC, mounts. Each entry holds only what
# is identical across the class today. An attribute that one guest of a class
# needs beyond the profile (keyctl on CT 113) stays a literal on that resource.
#
# The agent worker class (110 – 112, 116, 117) is owned by lentago/claytonia
# and codified there, so it has no entry here.

locals {
  guest_profiles = {
    # VMs 102 xubuntu-ws, 104 fedora-ws
    workstation = {
      machine       = "q35"
      scsi_hardware = "virtio-scsi-single"
      agent_enabled = true
      cpu_type      = "Broadwell-noTSX-IBRS"
      cpu_sockets   = 1
      cpu_flags     = ["+md-clear", "+ssbd"]
      disk          = { iothread = true, discard = "on", ssd = true }
      nic_firewall  = true
      os_type       = "l26"
    }

    # VM 100 haos
    appliance = {
      machine       = "q35"
      bios          = "ovmf"
      scsi_hardware = "virtio-scsi-single"
      tablet_device = false
      agent_enabled = true
      cpu_type      = "Broadwell-noTSX-IBRS"
      cpu_sockets   = 1
      cpu_flags     = ["+md-clear", "+ssbd"]
      disk          = { iothread = true, discard = "on", ssd = true }
      nic_firewall  = false
      os_type       = "l26"
      protection    = true
      tags          = ["class-appliance", "kalmia"]
      hotplug       = "network,disk,usb"
      startup_order = 1
      vga_type      = "std"
    }

    # VMs 120 xubuntu-test, 121 fedora-xfce-test. No cpu_flags, discard or
    # ssd yet: each lands with a re-taken `pristine` (#358).
    testbed = {
      machine       = "q35"
      scsi_hardware = "virtio-scsi-single"
      agent_enabled = true
      cpu_type      = "x86-64-v2-AES"
      cpu_sockets   = 1
      disk          = { iothread = true }
      nic_firewall  = true
      vga_type      = "std"
      os_type       = "l26"
    }

    # CTs 115 gha-runner, 123 pe-publish, 124/126/127 minecraft-runner{,-2,-3}
    ci_runner = {
      unprivileged     = true
      start_on_boot    = true
      features_nesting = true
    }

    # CTs 105 grafana-stack, 113 n8n, 114 pub, 118 brasenia,
    # 125 minecraft-lan, 128 kiosk-sim
    service = {
      unprivileged     = true
      start_on_boot    = true
      features_nesting = true
    }

    # CTs 119 k3s-1, 122 k3s-2
    k8s_node = {
      unprivileged     = true
      start_on_boot    = true
      features_nesting = true
      features_keyctl  = true # containerd keyring — see k3s-in-LXC notes in k3s.tf
      swap             = 0    # kubelet wants swap off — see k3s-in-LXC notes in k3s.tf
    }
  }
}
