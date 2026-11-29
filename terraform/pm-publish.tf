# LXC 130 — pm-publish: self-hosted GitHub Actions runner for the personal
# cpitzi/personal-matters repo (label `pm-publish`, #391). On every push to
# its main it builds the MkDocs site from wiki/ into the pub.lan web share,
# served at http://pub.lan/personal/. The same model as LXC 123 pe-publish
# (pe-publish.tf), in its own guest so neither repo's jobs share a runner,
# a filesystem or a mount with the other's; and not LXC 115, for the reason
# pe-publish.tf gives. In-guest provisioning (runner agent, packages, job
# guard): pm-publish.yml with the pe_publish role, docs/pm-publish.md.
#
# Its bind mount is attached by the mount hook below, not by this resource,
# as for pe-publish; see README.md § Bind mounts — the mount hook.

locals {
  # The one grant the job needs: the site's directory, writable. Not the rest
  # of the share, and not /srv/www itself. The value must equal its line in
  # the node's allowlist (pve_host_mount_hook_allow) or the hook refuses it.
  # The share is CIFS forced to uid/gid 101000 (container 1000), mode 0770 —
  # writes need the gid-1000 `webdrop` group in the guest, as on pe-publish.
  pm_publish_mounts = {
    mp0 = "/mnt/neptune-lentago/web/personal,mp=/srv/www/personal"
  }
}

resource "proxmox_virtual_environment_container" "pm_publish" {
  node_name     = "pve4"
  vm_id         = 130
  description   = local.guest_notes["pm_publish"]
  tags          = local.guest_tags["pm_publish"]
  unprivileged  = local.guest_profiles.ci_runner.unprivileged
  started       = true
  start_on_boot = local.guest_profiles.ci_runner.start_on_boot

  features {
    nesting = local.guest_profiles.ci_runner.features_nesting
  }

  cpu {
    cores = 2
    units = local.guest_profiles.ci_runner.cpu_units
  }

  memory {
    dedicated = 1024
    swap      = 512
  }

  disk {
    datastore_id = "local-lvm"
    size         = 8
  }

  network_interface {
    name   = "eth0"
    bridge = "vmbr0"
    # Pinned so a rebuild keeps its Firewalla device identity and any DHCP
    # reservation for it. New-device quarantine is off, so no approval is needed.
    mac_address = "BC:24:11:7A:83:75"
  }

  initialization {
    hostname = "pm-publish"

    user_account {
      keys = [local.xubuntu_ws_ssh_public_key]
    }

    dns {
      domain  = "local"
      servers = ["192.168.139.1"]
    }

    ip_config {
      ipv4 {
        # Nothing is free below the Firewalla DHCP pool (.10-.254), and the
        # runner only dials out, so it needs no fixed address.
        address = "dhcp"
      }
    }
  }

  operating_system {
    template_file_id = "local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst"
    type             = "debian"
  }

  lifecycle {
    # operating_system: create-only. mount_point: attached by the mount hook
    # (below); a token-driven edit of a bind mount gets HTTP 403.
    ignore_changes = [operating_system, mount_point, initialization[0].user_account]
  }
}

# One hook call per mount, re-run whenever the container is created, replaced
# or updated (the hook is a no-op for a mount already in place).
resource "terraform_data" "pm_publish_mounts" {
  for_each = local.pm_publish_mounts

  triggers_replace = [proxmox_virtual_environment_container.pm_publish.vm_id, each.key, each.value]

  provisioner "local-exec" {
    command = "${path.module}/mount-hook.sh"
    environment = {
      HOOK_HOST = "192.168.139.210" # pve4
      VMID      = proxmox_virtual_environment_container.pm_publish.vm_id
      MP        = each.key
      SPEC      = each.value
    }
  }

  lifecycle {
    replace_triggered_by = [proxmox_virtual_environment_container.pm_publish]
  }
}
