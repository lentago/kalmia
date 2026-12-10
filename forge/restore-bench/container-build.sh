#!/bin/bash
# Runs inside a debian:trixie container started by build-iso.sh. Expects in /w:
# src.iso, answer.toml, first-boot.sh, keyring.gpg. Writes /w/out.iso.
#
# The root password is random, lives only in this shell, and is never printed
# or written: only its yescrypt hash reaches the rendered answer file.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

apt-get update -qq
apt-get install -y -qq --no-install-recommends ca-certificates whois >/dev/null

install -m 644 /w/keyring.gpg /usr/share/keyrings/proxmox-archive-keyring.gpg
cat >/etc/apt/sources.list.d/pve.sources <<'EOF'
Types: deb
URIs: http://download.proxmox.com/debian/pve
Suites: trixie
Components: pve-no-subscription
Signed-By: /usr/share/keyrings/proxmox-archive-keyring.gpg
EOF
apt-get update -qq
apt-get install -y -qq --no-install-recommends proxmox-auto-install-assistant xorriso >/dev/null
echo "build: $(dpkg-query -W -f '${Package} ${Version}' proxmox-auto-install-assistant)"

umask 077
pw=$(head -c 48 /dev/urandom | base64 -w0)
hash=$(printf '%s' "$pw" | mkpasswd -m yescrypt --stdin)
unset pw
sed "s|@ROOT_PASSWORD_HASHED@|${hash}|" /w/answer.toml >/w/answer.rendered.toml
unset hash
if grep -q '@ROOT_PASSWORD_HASHED@' /w/answer.rendered.toml; then
  echo "build: the password placeholder was not replaced" >&2
  exit 1
fi

proxmox-auto-install-assistant validate-answer /w/answer.rendered.toml
proxmox-auto-install-assistant prepare-iso /w/src.iso \
  --fetch-from iso \
  --answer-file /w/answer.rendered.toml \
  --on-first-boot /w/first-boot.sh \
  --output /w/out.iso
rm -f /w/answer.rendered.toml
