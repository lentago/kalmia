# LAN GitHub Actions runner (phase 2, #25) — the first guest CREATED by this
# layer rather than imported. Runs plan/apply for this repo's terraform
# workflow so merges to main can reach the LAN-only PVE API. In-guest
# bootstrap (runner agent, systemd service) is documented in README.md § CI.

# Pipeline-recreatable (token-created, no keyctl/bind mount) — deliberately NOT
# prevent_destroy-guarded; see README.md § Destroy guards.
resource "proxmox_virtual_environment_container" "gha_runner" {
  node_name     = "pve4"
  vm_id         = 115
  description   = "GitHub Actions self-hosted runner (LAN) — kalmia terraform plan/apply-on-merge. Agent in /opt/actions-runner, runs as user 'runner'.\n"
  unprivileged  = local.guest_profiles.ci_runner.unprivileged
  started       = true
  start_on_boot = local.guest_profiles.ci_runner.start_on_boot

  features {
    nesting = local.guest_profiles.ci_runner.features_nesting
  }

  cpu {
    cores = 2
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
    name   = "eth0"
    bridge = "vmbr0"
  }

  initialization {
    hostname = "gha-runner"

    user_account {
      keys = [local.xubuntu_ws_ssh_public_key]
    }

    dns {
      domain  = "local"
      servers = ["192.168.139.1"]
    }

    ip_config {
      ipv4 {
        address = "192.168.139.15/24"
        gateway = "192.168.139.1"
      }
    }
  }

  operating_system {
    template_file_id = "local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst"
    type             = "debian"
  }

  lifecycle {
    # Existing guest: the key is seeded only into a newly created guest
    # (guest-ssh-key.tf), never applied by replacing this one (#337).
    ignore_changes = [initialization[0].user_account]
  }
}
