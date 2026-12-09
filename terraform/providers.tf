# The cluster API endpoint (pve4; pve and pve2 retired 2026-12-09), shared with the tag-style setter (cluster-options.tf).
locals {
  pve_endpoint = "https://192.168.139.210:8006/"
}

provider "proxmox" {
  endpoint = local.pve_endpoint

  # Auth: PROXMOX_VE_API_TOKEN env var (terraform@pve!kalmia token) — never
  # in code, tfvars, or CI logs. Creation commands: README.md § Auth.

  # The cluster serves a self-signed cert issued by the PVE Cluster Manager
  # CA. Rather than skip verification, both run contexts trust that CA out of
  # band (the provider has no CA-file argument): SSL_CERT_FILE points Go at
  # the committed pve-root-ca.pem while SSL_CERT_DIR keeps the system roots.
  # The node cert's SANs already cover the IP endpoint. See README.md § Auth.
  insecure = false
}
