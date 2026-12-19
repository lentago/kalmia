# pve4 LXC fleet — imported brownfield (phase 1, #23). Source of truth for
# these values at import time: `pct config <vmid>` on pve4.

# The bullpen runner pool (claude-runner 1–5, VMIDs 110–112/116–117) was
# RELEASED from this layer on 2026-07-07 (#37): products own their capacity,
# so the pool's guest lifecycle now lives in lentago/claytonia `terraform/`
# (adoption: lentago/claytonia#51). kalmia keeps every other guest — including
# LXC 115 (`runner.tf`): shared CI substrate deliberately does not depend on
# claytonia's own workers.

# CT 113 is created out-of-band by root@pam and imported here. Docker-capable
# LXCs need keyctl (and any bind mount) — both root@pam-only — so an API-token
# CI apply cannot create this container; it can only manage it post-import. It
# was rebuilt this way on 2026-07-12 after a mount-driven recreate destroyed it.
import {
  to = proxmox_virtual_environment_container.n8n
  id = "pve4/113"
}

resource "proxmox_virtual_environment_container" "n8n" {
  node_name     = "pve4"
  vm_id         = 113
  description   = local.guest_notes["n8n"]
  tags          = local.guest_tags["n8n"]
  unprivileged  = local.guest_profiles.service.unprivileged
  started       = true
  start_on_boot = local.guest_profiles.service.start_on_boot

  features {
    nesting = local.guest_profiles.service.features_nesting
    keyctl  = true # Docker-in-LXC: beyond the service profile, this guest only
  }

  cpu {
    cores = 2
    units = local.guest_profiles.service.cpu_units
  }

  memory {
    dedicated = 2048
    swap      = 512
  }

  disk {
    datastore_id = "local-lvm"
    size         = 12
  }

  # NAS bind-mount intentionally NOT declared here: Proxmox forbids bind mounts
  # via API token (root@pam only), so Terraform/CI cannot create one. Harvester
  # NAS-raw output is handled outside this resource. See cpitzi/music-curator
  # harvest/ (the repo left the lentago org on 2026-10-13).

  network_interface {
    name        = "eth0"
    bridge      = "vmbr0"
    mac_address = "BC:24:11:59:AD:93"
  }

  initialization {
    hostname = "n8n"

    user_account {
      keys = [local.xws_ssh_public_key]
    }

    dns {
      domain  = "local"
      servers = ["192.168.139.1"]
    }

    ip_config {
      ipv4 {
        address = "192.168.139.13/24"
        gateway = "192.168.139.1"
      }
    }
  }

  operating_system {
    # Create-only: the template these were built from. Ignored below —
    # it cannot be reconciled on imported guests.
    template_file_id = "local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst"
    type             = "debian"
  }

  lifecycle {
    # Import-only: root@pam-created (keyctl); the API token cannot recreate it. Retire via #124.
    prevent_destroy = true
    ignore_changes  = [operating_system, initialization[0].user_account]
  }
}

import {
  to = proxmox_virtual_environment_container.pub
  id = "pve4/114"
}

resource "proxmox_virtual_environment_container" "pub" {
  node_name     = "pve4"
  vm_id         = 114
  description   = local.guest_notes["pub"]
  tags          = local.guest_tags["pub"]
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
    dedicated = 1024
    swap      = 512
  }

  disk {
    datastore_id = "local-lvm"
    size         = 8
  }

  # NAS web drop folder — bind mount, Caddy serves /srv/www
  mount_point {
    volume = "/mnt/neptune-lentago/web"
    path   = "/srv/www"
  }

  # The claytonia job queue, read-only, for brasenia's fleet pane producer
  # (#180, brasenia#86). Attached host-side with `pct set 114 -mp1 ...,ro=1`
  # (docs/pub.md), like every bind mount: they are root@pam-only, and the
  # API token gets HTTP 403. Declared to record the live shape; ignored below.
  mount_point {
    volume    = "/mnt/neptune-lentago/claude-jobs"
    path      = "/srv/claude-jobs"
    read_only = true
  }

  # One folder of that share, read-write, for photo-inbox-mirror (#473): the
  # photos it hands to the filing job and the job's copy requests. Attached
  # host-side with `pct set 114 -mp2 ...` (docs/pub.md). The whole-share mount
  # above stays read-only, so pub still cannot submit a job.
  mount_point {
    volume = "/mnt/neptune-lentago/claude-jobs/sources/photo-inbox"
    path   = "/srv/photo-inbox"
  }

  network_interface {
    name        = "eth0"
    bridge      = "vmbr0"
    mac_address = "BC:24:11:AB:8D:D2"
  }

  initialization {
    hostname = "pub"

    user_account {
      keys = [local.xws_ssh_public_key]
    }

    dns {
      domain  = "local"
      servers = ["192.168.139.1"]
    }

    ip_config {
      ipv4 {
        address = "192.168.139.9/24"
        gateway = "192.168.139.1"
      }
    }
  }

  operating_system {
    # Create-only: the template these were built from. Ignored below —
    # it cannot be reconciled on imported guests.
    template_file_id = "local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst"
    type             = "debian"
  }

  lifecycle {
    # Import-only: NAS bind mount is root@pam-only; the API token cannot recreate it.
    prevent_destroy = true
    # mount_point: both bind mounts are attached by root@pam with `pct set`
    # (docs/pub.md); a token-driven edit of them would fail with HTTP 403,
    # so they are never reconciled here (the claytonia workers' pattern).
    ignore_changes = [operating_system, mount_point, initialization[0].user_account]
  }
}

# grafana-stack — the drosera Alloy shipper / Grafana Cloud stack (pve5).
# Note: no searchdomain in the live config, so the dns block sets servers only.
import {
  to = proxmox_virtual_environment_container.grafana_stack
  id = "pve5/105"
}

resource "proxmox_virtual_environment_container" "grafana_stack" {
  node_name     = "pve5"
  vm_id         = 105
  description   = local.guest_notes["grafana_stack"]
  tags          = local.guest_tags["grafana_stack"]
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
    dedicated = 2048
    swap      = 512
  }

  disk {
    datastore_id = "local-lvm"
    size         = 20
  }

  network_interface {
    name        = "eth0"
    bridge      = "vmbr0"
    mac_address = "BC:24:11:82:91:78"
  }

  initialization {
    hostname = "grafana-stack"

    user_account {
      keys = [local.xws_ssh_public_key]
    }

    dns {
      servers = ["192.168.139.1"]
    }

    ip_config {
      ipv4 {
        address = "192.168.139.20/24"
        gateway = "192.168.139.1"
      }
    }
  }

  operating_system {
    # Build template is gone from local storage; ignored after import.
    template_file_id = "local:vztmpl/ubuntu-24.04-standard_24.04-1_amd64.tar.zst"
    type             = "ubuntu"
  }

  lifecycle {
    # Import-only: build template is gone and state is unrebuildable; guarded.
    prevent_destroy = true
    ignore_changes  = [operating_system, initialization[0].user_account]
  }
}

# Changing this input rebuilds LXC 118 (destroy, then create from the
# template) through the container's replace_triggered_by. Terraform fires that
# trigger only when this resource is updated or replaced, never when it is
# first created, so it landed alone (#212) and the rename changed it (#63).
# If an apply records a new input but fails before the destroy, change the
# input again: CI applies take no -replace (docs/brasenia.md, Build / rebuild).
resource "terraform_data" "brasenia_rebuild" {
  input = "kalmia#63: rebuilt as brasenia"
}

# LXC 118 — brasenia, the wall display's renderer and streamer (concept:
# http://pub.lan/brasenia/concept.md; runbook: docs/brasenia.md). Renders the
# viewport's panes (a sandboxed chromium, 3x scale) into a 4K HEVC HLS stream
# (:8080) that the office Roku's sideloaded dev channel plays. Credential-free:
# pub owns the Drive leg. No bind mounts and no keyctl, so the API-token CI
# apply can create this container from scratch. 4 cores / 4 GB because the 4K
# HEVC encoder alone is ~1.4 cores and ~620 MB, beside the renderer (#167, #194).
# Named lunaria until its runtime rename (#63) rebuilt it: `moved` carries the
# state across, and the trigger above turns the rename into one
# destroy-then-create of VMID 118, never two resources racing for the ID.
moved {
  from = proxmox_virtual_environment_container.lunaria
  to   = proxmox_virtual_environment_container.brasenia
}

resource "proxmox_virtual_environment_container" "brasenia" {
  node_name     = "pve4"
  vm_id         = 118
  description   = local.guest_notes["brasenia"]
  tags          = local.guest_tags["brasenia"]
  unprivileged  = local.guest_profiles.service.unprivileged
  started       = true
  start_on_boot = local.guest_profiles.service.start_on_boot

  # nesting gives the container user namespaces, which Chromium's sandbox
  # needs before the renderer may show a site other than pub.lan (#194). The
  # token can create it: on create the provider sends nesting=1 alone, which
  # PVE allows with VM.Allocate. Changing features later is a root@pam step
  # (README "Rails": on update the provider sends every flag).
  features {
    nesting = local.guest_profiles.service.features_nesting
  }

  cpu {
    cores = 4
    units = local.guest_profiles.service.cpu_units
  }

  memory {
    dedicated = 4096
    swap      = 512
  }

  disk {
    datastore_id = "local-lvm"
    size         = 10
  }

  network_interface {
    name        = "eth0"
    bridge      = "vmbr0"
    mac_address = "BC:24:11:8D:F9:C8" # the same device to the Firewalla across rebuilds
  }

  initialization {
    hostname = "brasenia"

    user_account {
      keys = [local.xws_ssh_public_key]
    }

    dns {
      domain  = "local"
      servers = ["192.168.139.1"]
    }

    ip_config {
      ipv4 {
        address = "192.168.139.19/24"
        gateway = "192.168.139.1"
      }
    }
  }

  operating_system {
    template_file_id = "local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst"
    type             = "debian"
  }

  lifecycle {
    # Pipeline-recreatable (token-created, no keyctl/bind mount): not destroy-guarded. Only operating_system and the seeded SSH key (user_account) are excluded from drift.
    ignore_changes       = [operating_system, initialization[0].user_account]
    replace_triggered_by = [terraform_data.brasenia_rebuild]
  }
}
