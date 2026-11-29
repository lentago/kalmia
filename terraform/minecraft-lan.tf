# LXC 125 — minecraft-lan: a Bedrock Dedicated Server on the LAN (#297). Bedrock
# tablets join it as an added server (Play → Servers), so worlds reach them without
# importing .mcworld files (Android's Files app often won't hand those to the
# game). The world it serves is announced on pub.lan by the cpitzi/minecraft-builds
# publisher (minecraft/lan.json); a sync timer in the guest downloads it. In-guest
# provisioning: minecraft-lan.yml, docs/minecraft-lan.md.
#
# Its one bind mount comes from the mount hook, as for minecraft-runner; see
# README.md § Bind mounts — the mount hook.

locals {
  # Must equal its line in the node's allowlist (pve_host_mount_hook_allow).
  minecraft_lan_mounts = {
    # The staged Bedrock Dedicated Server zip, read-only: it can't be fetched by
    # script, so the role unpacks it from here (same file and pin as the runner).
    mp0 = "/mnt/neptune-lentago/cpitzi/minecraft-ci,mp=/srv/minecraft-ci,ro=1"
  }
}

resource "proxmox_virtual_environment_container" "minecraft_lan" {
  node_name     = "pve4"
  vm_id         = 125
  description   = local.guest_notes["minecraft_lan"]
  tags          = local.guest_tags["minecraft_lan"]
  unprivileged  = local.guest_profiles.service.unprivileged
  started       = true
  start_on_boot = local.guest_profiles.service.start_on_boot

  features {
    nesting = local.guest_profiles.service.features_nesting
  }

  cpu {
    cores = 2
    units = local.guest_profiles.service.cpu_units
  }

  memory {
    # A handful of players in a creative world; the server itself idles under 1 GiB.
    dedicated = 4096
    swap      = 512
  }

  disk {
    datastore_id = "local-lvm"
    size         = 16
  }

  network_interface {
    name   = "eth0"
    bridge = "vmbr0"
    # Pinned so a rebuild keeps its Firewalla device identity (a new MAC is
    # a new device to the Firewalla, which classifies it afresh, and the
    # server needs the WAN for Xbox Live sign-in; see README.md, Firewalla
    # gotcha).
    mac_address = "BC:24:11:43:56:F5"
  }

  initialization {
    hostname = "minecraft-lan"

    user_account {
      keys = [local.xubuntu_ws_ssh_public_key]
    }

    dns {
      domain  = "local"
      servers = ["192.168.139.1"]
    }

    ip_config {
      ipv4 {
        # Below the Firewalla DHCP pool (.10-.254), so no reservation needed.
        address = "192.168.139.2/24"
        gateway = "192.168.139.1"
      }
    }
  }

  operating_system {
    template_file_id = "local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst"
    type             = "debian"
  }

  lifecycle {
    # operating_system: create-only. mount_point: attached by the mount hook.
    ignore_changes = [operating_system, mount_point, initialization[0].user_account]
  }
}

resource "terraform_data" "minecraft_lan_mounts" {
  for_each = local.minecraft_lan_mounts

  triggers_replace = [proxmox_virtual_environment_container.minecraft_lan.vm_id, each.key, each.value]

  provisioner "local-exec" {
    command = "${path.module}/mount-hook.sh"
    environment = {
      HOOK_HOST = "192.168.139.210" # pve4
      VMID      = proxmox_virtual_environment_container.minecraft_lan.vm_id
      MP        = each.key
      SPEC      = each.value
    }
  }

  lifecycle {
    replace_triggered_by = [proxmox_virtual_environment_container.minecraft_lan]
  }
}
