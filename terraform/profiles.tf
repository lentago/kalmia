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
#
# Each class's `tags` holds its class and owner tags. The per-guest tag and
# Notes dimensions (tier, area, backup, flags, purpose, …) live in
# `guest_meta` below, and `guest_tags` / `guest_notes` build each resource's
# `tags` and `description` from the two (#384, docs/guest-profiles.md
# § Tags and Notes).

locals {
  guest_profiles = {
    # VM 102 xws (104 fedora-ws retired 2026-12-05)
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
      protection    = true
      tags          = ["class-workstation", "kalmia"]
      hotplug       = "network,disk,usb"
      vga_type      = "std"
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
      tags          = ["class-testbed", "kalmia"]
    }

    # CTs 115 gha-runner, 123 pe-publish, 124/126/127 minecraft-runner{,-2,-3},
    # 130 pm-publish
    ci_runner = {
      unprivileged     = true
      start_on_boot    = true
      features_nesting = true
      cpu_units        = 50 # batch jobs yield to services, k3s and HAOS (#373)
      tags             = ["class-ci-runner", "kalmia"]
    }

    # CTs 105 grafana-stack, 113 n8n, 114 pub, 118 brasenia,
    # 125 minecraft-lan, 128 kiosk-sim
    service = {
      unprivileged     = true
      start_on_boot    = true
      features_nesting = true
      cpu_units        = 100 # PVE default, explicit so drift is visible (#374)
      tags             = ["class-service", "kalmia"]
    }

    # CTs 119 k3s-1, 122 k3s-2
    k8s_node = {
      unprivileged     = true
      start_on_boot    = true
      features_nesting = true
      features_keyctl  = true # containerd keyring — see k3s-in-LXC notes in k3s.tf
      swap             = 0    # kubelet wants swap off — see k3s-in-LXC notes in k3s.tf
      cpu_units        = 100  # PVE default, explicit so drift is visible (#375)
      tags             = ["class-k8s-node", "kalmia"]
    }
  }
}

# ─── Tags and Notes (#384) ───────────────────────────────────────────────────
# One entry per kalmia guest, keyed by resource name, or by the for_each key
# for the testbed and k3s pools. The taxonomy and its values are in
# docs/guest-profiles.md § Tags and Notes:
#
#   class    guest_profiles key; its `tags` give the class and owner tags
#   tier     critical | standard | disposable
#   area     home | dev | infra | observability | web | automation | agents |
#            k8s | minecraft | publishing
#   backup   4h | daily | weekly | none, mirroring backup-jobs.tf
#   flags    hard constraints, only where true: no-migrate, usb-passthrough
#
# The rest fills the Notes template. Everything here is published (public
# repo): no secrets, MACs or tokens, only what the repo's docs already say.
# `vm` picks the Notes ending: PVE strips trailing whitespace from a VM's
# description but keeps a CT's final newline, so a CT's Notes end in "\n".
#
# Tag order is class, owner, tier, area, backup, flags. bpg/proxmox v0.115.0
# sorts tags before it writes them (vmGetTagsString, containerGetTagsString)
# and ignores order in the diff, so PVE stores and shows them alphabetically
# whatever the datacenter tag-style `ordering` says (cluster-options.tf).
locals {
  backup_jobs = {
    "4h"   = "`haos-4h`, every 4 h to `neptune`"
    daily  = "`workstation-daily`, 02:00 to `neptune`"
    weekly = "`guests-weekly`, Sun 03:00 to `neptune`"
    none   = "none: excluded from `guests-weekly`, rebuildable"
  }

  guest_meta = {
    haos = {
      name       = "haos"
      class      = "appliance"
      vm         = true
      file       = "vms.tf"
      tier       = "critical"
      area       = "home"
      backup     = "4h"
      flags      = ["no-migrate", "usb-passthrough"]
      purpose    = "Home Assistant OS. USB-pinned to pve3 (radios 303a:831a, 303a:4001): never migrate."
      address    = "set in the guest (Terraform holds no address)"
      restart    = "cold restart only: `qm reboot 100` on pve3, just after a `haos-4h` backup. Pending config needs it; a reboot inside the guest won't apply it"
      docs       = "`docs/guest-profiles.md` § Appliance VM; #357"
      backup_job = null
    }
    xws = {
      name       = "xws"
      class      = "workstation"
      vm         = true
      file       = "vms.tf"
      tier       = "critical"
      area       = "dev"
      backup     = "daily"
      flags      = []
      purpose    = "primary persistent Claude workspace and dev host on pve5."
      address    = "set in the guest (Terraform holds no address)"
      restart    = "operator-driven power (`started` ignored). Hardware changes land as pending config and apply on a cold `qm reboot 102` on pve5"
      docs       = "`docs/guest-profiles.md` § Interactive workstation VM; #286"
      backup_job = null
    }
    "xubuntu-test" = {
      name       = "xubuntu-test"
      class      = "testbed"
      vm         = true
      file       = "vms.tf"
      tier       = "disposable"
      area       = "dev"
      backup     = "weekly"
      flags      = []
      purpose    = "Xubuntu 26.04 testbed for the `xubuntu` profile, reset to its `pristine` snapshot between provisioning runs."
      address    = "192.168.139.16 (DHCP, stable lease)"
      restart    = "power belongs to the test loop (`started` ignored); never stop it mid-run. Beside 102 at 24 GiB the pair exceeds pve5 RAM: check headroom first. A config change lands with a re-taken `pristine` (#358)"
      docs       = "`docs/testbed.md`"
      backup_job = null
    }
    "fedora-xfce-test" = {
      name       = "fedora-xfce-test"
      class      = "testbed"
      vm         = true
      file       = "vms.tf"
      tier       = "disposable"
      area       = "dev"
      backup     = "weekly"
      flags      = []
      purpose    = "Fedora 44 (XFCE) testbed for the `fedora` profile, reset to its `pristine` snapshot between provisioning runs."
      address    = "192.168.139.253 (DHCP, stable lease)"
      restart    = "power belongs to the test loop (`started` ignored); never stop it mid-run. Beside 102 at 24 GiB the pair exceeds pve5 RAM: check headroom first. A config change lands with a re-taken `pristine` (#358)"
      docs       = "`docs/testbed.md`"
      backup_job = null
    }
    grafana_stack = {
      name       = "grafana-stack"
      class      = "service"
      vm         = false
      file       = "containers.tf"
      tier       = "critical"
      area       = "observability"
      backup     = "weekly"
      flags      = []
      purpose    = "the drosera Alloy shipper / Grafana Cloud stack on pve5; drosera's pipeline producer listens on :8611."
      address    = "192.168.139.20 (static, in the DHCP pool; Firewalla reservation to verify, #350)"
      restart    = "`pct reboot 105` on pve5; metrics shipping pauses meanwhile. Import-only: never let a plan replace it"
      docs       = "`docs/pub.md`"
      backup_job = null
    }
    n8n = {
      name       = "n8n"
      class      = "service"
      vm         = false
      file       = "containers.tf"
      tier       = "standard"
      area       = "automation"
      backup     = "weekly"
      flags      = []
      purpose    = "n8n workflow automation (Docker). Editor at http://192.168.139.13:5678"
      address    = "192.168.139.13 (static, in the DHCP pool; Firewalla reservation to verify, #350)"
      restart    = "`pct reboot 113` on pve4. Import-only (keyctl, created by root@pam): never let a plan replace it"
      docs       = "`terraform/README.md` § Rails"
      backup_job = null
    }
    pub = {
      name       = "pub"
      class      = "service"
      vm         = false
      file       = "containers.tf"
      tier       = "standard"
      area       = "web"
      backup     = "weekly"
      flags      = []
      purpose    = "Caddy webserver (pub.lan, 192.168.139.9) replacing the retired web.lan. Serves NAS /volume1/lentago/web (bind-mounted to /srv/www) with directory browsing. Drop files via NAS share; room for a dynamic reverse_proxy backend later."
      address    = "192.168.139.9 (static, below the DHCP pool)"
      restart    = "`pct reboot 114` on pve4. Its bind mounts are root@pam-only (import-only guest)"
      docs       = "`docs/pub.md`"
      backup_job = null
    }
    gha_runner = {
      name       = "gha-runner"
      class      = "ci_runner"
      vm         = false
      file       = "runner.tf"
      tier       = "critical"
      area       = "infra"
      backup     = "weekly"
      flags      = []
      purpose    = "GitHub Actions self-hosted runner (LAN) — kalmia terraform plan/apply-on-merge. Agent in /opt/actions-runner, runs as user 'runner'."
      address    = "192.168.139.15 (static, in the DHCP pool; Firewalla reservation to verify, #350)"
      restart    = "`pct reboot 115` on pve4, only while no job runs: it runs kalmia's own apply, and a self-replace mid-apply needs manual recovery"
      docs       = "`terraform/README.md` § Runner notes"
      backup_job = null
    }
    brasenia = {
      name       = "brasenia"
      class      = "service"
      vm         = false
      file       = "containers.tf"
      tier       = "standard"
      area       = "home"
      backup     = "weekly"
      flags      = []
      purpose    = "the wall display's renderer and streamer (192.168.139.19). Renders the viewport's panes to 4K HEVC HLS :8080 for the office Roku dev channel. Provisioned by brasenia.yml (docs/brasenia.md)."
      address    = "192.168.139.19 (static, in the DHCP pool; Firewalla reservation missing, #350)"
      restart    = "`pct reboot 118` on pve4; the wall display drops until the stream is back. Rebuild per `docs/brasenia.md` § Build / rebuild"
      docs       = "`docs/brasenia.md`"
      backup_job = null
    }
    "k3s-1" = {
      name       = "k3s-1"
      class      = "k8s_node"
      vm         = false
      file       = "k3s.tf"
      tier       = "standard"
      area       = "k8s"
      backup     = "weekly"
      flags      = []
      purpose    = "osmunda k3s node (k3s-1) — Kubernetes platform, C01 phase 1 (lentago/.github#119). The in-guest k3s install/join was done by hand and is to be codified in this repo under #231; this layer owns only the container."
      address    = "192.168.139.25 (DHCP, Firewalla reservation)"
      restart    = "one node at a time, so the pair stays up: `pct reboot 119` on pve5. The lease is reserved on the Firewalla, so the address survives the reboot"
      docs       = "`terraform/k3s.tf`; lentago/.github#119"
      backup_job = null
    }
    "k3s-2" = {
      name       = "k3s-2"
      class      = "k8s_node"
      vm         = false
      file       = "k3s.tf"
      tier       = "standard"
      area       = "k8s"
      backup     = "weekly"
      flags      = []
      purpose    = "osmunda k3s node (k3s-2) — Kubernetes platform, C01 phase 1 (lentago/.github#119). The in-guest k3s install/join was done by hand and is to be codified in this repo under #231; this layer owns only the container."
      address    = "192.168.139.136 (DHCP, Firewalla reservation)"
      restart    = "one node at a time, so the pair stays up: `pct reboot 122` on pve4. The lease is reserved on the Firewalla, so the address survives the reboot"
      docs       = "`terraform/k3s.tf`; lentago/.github#119"
      backup_job = null
    }
    pe_publish = {
      name       = "pe-publish"
      class      = "ci_runner"
      vm         = false
      file       = "pe-publish.tf"
      tier       = "standard"
      area       = "publishing"
      backup     = "none"
      flags      = []
      purpose    = "GitHub Actions runner for cpitzi/professional-endeavors (label pe-publish): builds the wiki into pub.lan/wiki and renews its brasenia panes. NAS mounts attached by the kalmia mount hook (#190). Provisioned by pe-publish.yml."
      address    = "192.168.139.5 (static, below the DHCP pool)"
      restart    = "`pct reboot 123` on pve4, between jobs"
      docs       = "`docs/pe-publish.md`"
      backup_job = null
    }
    pm_publish = {
      name       = "pm-publish"
      class      = "ci_runner"
      vm         = false
      file       = "pm-publish.tf"
      tier       = "standard"
      area       = "publishing"
      backup     = "none"
      flags      = []
      purpose    = "GitHub Actions runner for cpitzi/personal-matters (label pm-publish): builds the wiki into pub.lan/personal. NAS mount attached by the kalmia mount hook (#391). Provisioned by pm-publish.yml."
      address    = "DHCP"
      restart    = "`pct reboot 130` on pve4, between jobs"
      docs       = "`docs/pm-publish.md`"
      backup_job = null
    }
    minecraft_runner = {
      name       = "minecraft-runner"
      class      = "ci_runner"
      vm         = false
      file       = "minecraft-runner.tf"
      tier       = "standard"
      area       = "minecraft"
      backup     = "none"
      flags      = []
      purpose    = "GitHub Actions runner for cpitzi/minecraft-builds (label minecraft): Chunker conversions checked on a Bedrock Dedicated Server, releases to pub.lan/minecraft. NAS mounts attached by the kalmia mount hook. Provisioned by minecraft-runner.yml (#293)."
      address    = "192.168.139.3 (static, below the DHCP pool)"
      restart    = "`pct reboot 124` on pve4, between jobs"
      docs       = "`docs/minecraft-runner.md`"
      backup_job = null
    }
    minecraft_runner_2 = {
      name       = "minecraft-runner-2"
      class      = "ci_runner"
      vm         = false
      file       = "minecraft-runner.tf"
      tier       = "standard"
      area       = "minecraft"
      backup     = "none"
      flags      = []
      purpose    = "second GitHub Actions runner for cpitzi/minecraft-builds (label minecraft), same shape and mounts as CT 124, so a release on one runner leaves the other for PR canaries. NAS mounts attached by the kalmia mount hook. Provisioned by minecraft-runner.yml (#318)."
      address    = "192.168.139.23 (static, in the DHCP pool, with a Firewalla reservation)"
      restart    = "`pct reboot 126` on pve4, between jobs"
      docs       = "`docs/minecraft-runner.md`"
      backup_job = null
    }
    minecraft_runner_3 = {
      name       = "minecraft-runner-3"
      class      = "ci_runner"
      vm         = false
      file       = "minecraft-runner.tf"
      tier       = "standard"
      area       = "minecraft"
      backup     = "none"
      flags      = []
      purpose    = "third GitHub Actions runner for cpitzi/minecraft-builds (label minecraft), same shape and mounts as CT 124 and 126, on pve3 so runner capacity is not all on pve4. NAS mounts attached by the kalmia mount hook. Provisioned by minecraft-runner.yml (#320)."
      address    = "192.168.139.26 (static, in the DHCP pool, with a Firewalla reservation)"
      restart    = "`pct reboot 127` on pve3, between jobs. It starts after HAOS on a pve3 boot"
      docs       = "`docs/minecraft-runner.md`"
      backup_job = null
    }
    minecraft_lan = {
      name       = "minecraft-lan"
      class      = "service"
      vm         = false
      file       = "minecraft-lan.tf"
      tier       = "standard"
      area       = "minecraft"
      backup     = "weekly"
      flags      = []
      purpose    = "Bedrock Dedicated Server for the LAN: clients join as an added server (Play → Servers, 192.168.139.2, port 19132). Serves the world pub.lan/minecraft/lan.json announces. NAS mount attached by the kalmia mount hook. Provisioned by minecraft-lan.yml (#297)."
      address    = "192.168.139.2 (static, below the DHCP pool)"
      restart    = "`pct reboot 125` on pve4, only while nobody is playing"
      docs       = "`docs/minecraft-lan.md`"
      backup_job = null
    }
    minecraft_java = {
      name       = "minecraft-java"
      class      = "service"
      vm         = false
      file       = "minecraft-java.tf"
      tier       = "standard"
      area       = "minecraft"
      backup     = "weekly"
      flags      = []
      purpose    = "Minecraft Java Edition server for the LAN: Java clients add it by address (Multiplayer → Add Server, 192.168.139.41, port 25565). It plays its own persistent world, kept in the guest, or a published world announced on pub.lan. Provisioned by minecraft-java.yml (#491, #494)."
      address    = "192.168.139.41 (static, in the DHCP pool, with a Firewalla reservation)"
      restart    = "`pct reboot 131` on pve3, only while nobody is playing"
      docs       = "`docs/minecraft-java.md`"
      backup_job = null
    }
    minecraft_java_2 = {
      name       = "minecraft-java-2"
      class      = "service"
      vm         = false
      file       = "minecraft-java.tf"
      tier       = "standard"
      area       = "minecraft"
      backup     = "weekly"
      flags      = []
      purpose    = "The second Minecraft Java Edition server for the LAN: Java clients add it by address (Multiplayer → Add Server, 192.168.139.40, port 25565). It plays its own persistent world, kept in the guest, or a published world announced on pub.lan. Provisioned by minecraft-java.yml (#494)."
      address    = "192.168.139.40 (static, in the DHCP pool, with a Firewalla reservation)"
      restart    = "`pct reboot 132` on pve3, only while nobody is playing"
      docs       = "`docs/minecraft-java.md`"
      backup_job = null
    }
    kiosk_sim = {
      name       = "kiosk-sim"
      class      = "service"
      vm         = false
      file       = "kiosk-sim.tf"
      tier       = "disposable"
      area       = "home"
      backup     = "weekly"
      flags      = []
      purpose    = "lab stand-in for a private kiosk product's hosting (Caddy + publisher timer). Contents provisioned by that product's repo, cpitzi/memory-aid lab/kiosk-sim.yml."
      address    = "192.168.139.48 (static, in the DHCP pool, with a Firewalla reservation)"
      restart    = "disposable: reboot or rebuild freely; the product's playbook restores the contents"
      docs       = "`terraform/kiosk-sim.tf`"
      backup_job = null
    }
  }

  # Ordered tag list per guest: class, owner, tier, area, backup, flags.
  guest_tags = {
    for k, g in local.guest_meta : k => concat(
      local.guest_profiles[g.class].tags,
      ["tier-${g.tier}", "area-${g.area}", "backup-${g.backup}"],
      g.flags,
    )
  }

  # Notes (PVE `description`, Markdown in the Summary panel) per guest.
  guest_notes = {
    for k, g in local.guest_meta : k => join("\n", concat([
      "**${g.name}**: ${g.purpose}",
      "",
      "- **Class / tier:** ${trimprefix(local.guest_profiles[g.class].tags[0], "class-")} · ${g.tier} · area ${g.area}",
      "- **Owner:** kalmia `terraform/${g.file}`. Don't edit this guest live.",
      "- **Address:** ${g.address}",
      "- **Backup:** ${coalesce(g.backup_job, local.backup_jobs[g.backup])}",
      "- **Restart:** ${g.restart}",
      "- **Docs:** ${g.docs}",
    ], g.vm ? [] : [""]))
  }
}
