#!/usr/bin/env python3
"""Set the datacenter tag-style: PUT /api2/json/cluster/options (#384).

Called by terraform_data.cluster_tag_style's local-exec during the CI apply,
with PVE_ENDPOINT, PVE_CA_FILE and TAG_STYLE in the environment, and the
apply job's PROXMOX_VE_API_TOKEN inherited from it. The token is sent only in
the Authorization header: never printed, never on a command line.

TLS is verified against the committed PVE Cluster Manager CA
(pve-root-ca.pem), the CA the provider trusts (providers.tf, insecure =
false), including the hostname check. Any non-2xx response fails the apply.
See README.md § Datacenter tag-style.
"""
import os
import ssl
import sys
import urllib.error
import urllib.parse
import urllib.request


def fail(msg):
    print(f"cluster-options: {msg}", file=sys.stderr)
    sys.exit(1)


endpoint = os.environ.get("PVE_ENDPOINT", "").rstrip("/")
ca_file = os.environ.get("PVE_CA_FILE", "")
tag_style = os.environ.get("TAG_STYLE", "")
token = os.environ.get("PROXMOX_VE_API_TOKEN", "")
if not (endpoint and ca_file and tag_style):
    fail("PVE_ENDPOINT, PVE_CA_FILE and TAG_STYLE must all be set")
if not token:
    fail("PROXMOX_VE_API_TOKEN is unset or empty; the CI apply job sets it from the repository secret")

context = ssl.create_default_context(cafile=ca_file)
request = urllib.request.Request(
    f"{endpoint}/api2/json/cluster/options",
    data=urllib.parse.urlencode({"tag-style": tag_style}).encode(),
    method="PUT",
    headers={
        "Authorization": f"PVEAPIToken={token}",
        "Content-Type": "application/x-www-form-urlencoded",
    },
)

try:
    with urllib.request.urlopen(request, context=context, timeout=30) as response:
        status = response.status
except urllib.error.HTTPError as e:
    # PVE puts the reason (e.g. a parameter verification error) in the status
    # line and the JSON body; neither carries the token.
    body = e.read(2000).decode("utf-8", "replace")
    fail(f"PUT /cluster/options returned HTTP {e.code} {e.reason}: {body}")
except (urllib.error.URLError, OSError) as e:
    fail(f"PUT /cluster/options failed: {e}")

if not 200 <= status < 300:
    fail(f"PUT /cluster/options returned HTTP {status}")
print(f"cluster-options: tag-style set (HTTP {status})")
