# LXC 131 and 132 — minecraft-java and minecraft-java-2: the Minecraft Java
# Edition servers on the LAN (#491, #494). Java clients add one by address
# (Multiplayer → Add Server, 192.168.139.41 or .40). Bedrock clients can't join
# a Java server and keep using minecraft-lan (125). A vanilla server plays one
# world at a time, so two worlds take two servers. Each holds a persistent
# world of its own, kept in the guest, and can play a published world announced
# on pub.lan instead. In-guest provisioning: minecraft-java.yml,
# docs/minecraft-java.md.
#
# On pve3, not beside minecraft-lan on pve4: the server's tick loop is one
# thread and lags when it waits for a core, and pve4's cores are the busy ones
# (the stream encoder, the agent workers, two CI runners). No bind mount: the
# server jar and the Java runtime download by script, pinned by hash in the role.

resource "proxmox_virtual_environment_container" "minecraft_java" {
  node_name     = "pve3"
  vm_id         = 131
  description   = local.guest_notes["minecraft_java"]
  tags          = local.guest_tags["minecraft_java"]
  unprivileged  = local.guest_profiles.service.unprivileged
  started       = true
  start_on_boot = local.guest_profiles.service.start_on_boot

  features {
    nesting = local.guest_profiles.service.features_nesting # systemd in an unprivileged Debian 12 guest
  }

  cpu {
    # One core carries the tick loop; the rest take world generation, chunk I/O
    # and garbage collection. A cap, not a reservation: pve3 has six, and HAOS
    # (VM 100) keeps its share through cpu_units.
    cores = 4
    units = local.guest_profiles.service.cpu_units
  }

  memory {
    # The role gives the JVM a 4 GiB heap (minecraft_java_heap_max); the rest is
    # the JVM's own overhead and the page cache for region files.
    dedicated = 6144
    swap      = 512
  }

  disk {
    datastore_id = "local-lvm"
    # A world grows with every chunk players visit.
    size = 24
  }

  network_interface {
    name   = "eth0"
    bridge = "vmbr0"
    # Pinned so a rebuild keeps its Firewalla device identity and reservation.
    # New-device quarantine is off, so a new MAC reaches the internet at once
    # (the role downloads the server, and online mode checks each player's
    # account with Mojang).
    mac_address = "BC:24:11:9B:FF:32"
  }

  initialization {
    hostname = "minecraft-java"

    user_account {
      keys = [local.xws_ssh_public_key]
    }

    dns {
      domain  = "local"
      servers = ["192.168.139.1"]
    }

    ip_config {
      ipv4 {
        # Inside the Firewalla DHCP pool (.10-.254): the addresses below it
        # (.2-.9) are all taken. The MAC above is reserved to this address on
        # the Firewalla (hosts2 file + redis policy:mac ipAllocation, per the
        # firewalla-dhcp-reservation runbook), set 2026-12-31. Keep the two in
        # step: change one, change both.
        address = "192.168.139.41/24"
        gateway = "192.168.139.1"
      }
    }
  }

  operating_system {
    template_file_id = "local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst"
    type             = "debian"
  }

  lifecycle {
    # The token pipeline can recreate the guest but not the world in it, which
    # exists nowhere else between weekly backups. A plan that would replace
    # this guest fails here instead (README.md § Destroy guards).
    prevent_destroy = true
    # operating_system: create-only. user_account: see guest-ssh-key.tf.
    ignore_changes = [operating_system, initialization[0].user_account]
  }
}

# The second server (#494): the same shape and the same role, on pve3 for the
# reason above. The two caps add up to more than pve3's six cores. That is what
# a cap allows: HAOS keeps its share through cpu_units, and two servers for one
# household are rarely both busy.
resource "proxmox_virtual_environment_container" "minecraft_java_2" {
  node_name     = "pve3"
  vm_id         = 132
  description   = local.guest_notes["minecraft_java_2"]
  tags          = local.guest_tags["minecraft_java_2"]
  unprivileged  = local.guest_profiles.service.unprivileged
  started       = true
  start_on_boot = local.guest_profiles.service.start_on_boot

  features {
    nesting = local.guest_profiles.service.features_nesting # systemd in an unprivileged Debian 12 guest
  }

  cpu {
    cores = 4
    units = local.guest_profiles.service.cpu_units
  }

  memory {
    # As 131: a 4 GiB heap (minecraft_java_heap_max) and room beyond it.
    dedicated = 6144
    swap      = 512
  }

  disk {
    datastore_id = "local-lvm"
    # Every published copy the server has played is kept, beside its own world.
    size = 24
  }

  network_interface {
    name   = "eth0"
    bridge = "vmbr0"
    # Pinned so a rebuild keeps its Firewalla device identity and reservation.
    mac_address = "BC:24:11:5E:C7:A2"
  }

  initialization {
    hostname = "minecraft-java-2"

    user_account {
      keys = [local.xws_ssh_public_key]
    }

    dns {
      domain  = "local"
      servers = ["192.168.139.1"]
    }

    ip_config {
      ipv4 {
        # Inside the Firewalla DHCP pool, as 131 is. The MAC above is reserved
        # to this address on the Firewalla (hosts2 file + redis policy:mac
        # ipAllocation), set 2026-12-31. Keep the two in step.
        address = "192.168.139.40/24"
        gateway = "192.168.139.1"
      }
    }
  }

  operating_system {
    template_file_id = "local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst"
    type             = "debian"
  }

  lifecycle {
    # What players build in a world it plays exists nowhere else between weekly
    # backups, as on 131 (README.md § Destroy guards).
    prevent_destroy = true
    # operating_system: create-only. user_account: see guest-ssh-key.tf.
    ignore_changes = [operating_system, initialization[0].user_account]
  }
}
