# Datacenter tag-style (/cluster/options `tag-style`): the colours and shape
# of guest tags in the PVE tree, one colour per taxonomy dimension
# (docs/guest-profiles.md § Tags and Notes, #384).
#
# bpg/proxmox v0.115.0's proxmox_virtual_environment_cluster_options has no
# tag-style, so a terraform_data PUTs it through the API with the apply job's
# own token (PROXMOX_VE_API_TOKEN, inherited from the job environment;
# terraform@pve holds Sys.Modify on /). The setter runs only when the
# tag-style string changes: triggers_replace replaces the resource, and the
# create runs the provisioner again. A failed PUT fails the apply and taints
# the resource, so the next apply retries it. Plans never run provisioners.
#
# Only tag-style is written. registered-tags and user-tag-access stay at PVE's
# defaults (open). Removing this resource leaves the live setting in place.
# See README.md § Datacenter tag-style.
locals {
  # Background / text colour per tag. Tags not listed keep PVE's hashed
  # colours, so a new tag value needs an entry here.
  tag_colors = merge(
    {
      "tier-critical"   = "c62828:ffffff" # red
      "tier-standard"   = "546e7a:ffffff" # slate
      "tier-disposable" = "bdbdbd:000000" # light grey
      "no-migrate"      = "ef6c00:ffffff" # orange: a constraint
      "usb-passthrough" = "ef6c00:ffffff"
      "backup-none"     = "9e9e9e:000000" # grey
      "backup-4h"       = "2e7d32:ffffff" # green
      "backup-daily"    = "2e7d32:ffffff"
      "backup-weekly"   = "2e7d32:ffffff"
      "kalmia"          = "1565c0:ffffff" # blue
      "claytonia"       = "6a1b9a:ffffff" # purple
      # One distinct mid-tone per class (ADR-0007's seven).
      "class-workstation"  = "3949ab:ffffff" # indigo
      "class-appliance"    = "ad1457:ffffff" # raspberry
      "class-testbed"      = "8d6e63:ffffff" # brown
      "class-ci-runner"    = "f9a825:000000" # amber
      "class-service"      = "00acc1:000000" # cyan
      "class-k8s-node"     = "9e9d24:ffffff" # olive
      "class-agent-worker" = "ab47bc:ffffff" # orchid
    },
    # area-*: one teal; the value is the information.
    { for a in local.tag_areas : "area-${a}" => "00695c:ffffff" },
  )

  tag_areas = ["home", "dev", "infra", "observability", "web", "automation", "agents", "k8s", "minecraft", "publishing"]

  # ordering=config: PVE keeps tags in the order they are written instead of
  # re-sorting them. bpg/proxmox v0.115.0 sorts them before writing anyway
  # (profiles.tf § Tags and Notes), so today the tree shows them alphabetically.
  tag_style = "ordering=config,shape=full,color-map=${join(";", [for t, c in local.tag_colors : "${t}:${c}"])}"
}

resource "terraform_data" "cluster_tag_style" {
  triggers_replace = local.tag_style

  provisioner "local-exec" {
    command = "python3 -I ${path.module}/cluster-options.py"
    environment = {
      PVE_ENDPOINT = local.pve_endpoint
      PVE_CA_FILE  = "${path.module}/pve-root-ca.pem"
      TAG_STYLE    = local.tag_style
    }
  }
}
