#!/bin/bash
# Build the restore bench's automated-install ISO (kalmia#449).
#
#   forge/restore-bench/build-iso.sh [OUT_DIR]
#
# OUT_DIR defaults to ~/restore-bench-iso and is made mode 0700. The Proxmox VE
# source ISO is downloaded there once and checked against the pinned sha256.
# The result is OUT_DIR/restore-bench-<pve iso>-<UTC date>.iso, mode 0600.
#
# The ISO embeds the hash of a random root password that is generated inside
# the build container and discarded, so the ISO is no key to anything. It is
# still never copied to pub.lan or anywhere world-readable. Write it to a USB
# stick and delete it once the bench is installed.
#
# Needs docker, curl and sha256sum. Files go in and out with `docker cp`, so
# OUT_DIR need not be visible to the docker daemon. See docs/restore-bench.md.
set -euo pipefail

PVE_ISO=proxmox-ve_9.3-1.iso
PVE_ISO_SHA256=cc4fc97b9ac3a5712ad5b665195753571923a18e11f5c2ebb113fdc29a50bd36
PVE_ISO_URL=https://enterprise.proxmox.com/iso/$PVE_ISO
# Proxmox's trixie archive keyring, byte-identical to the one PVE 9 nodes carry.
KEYRING_URL=https://enterprise.proxmox.com/debian/proxmox-archive-keyring-trixie.gpg
KEYRING_SHA256=136673be77aba35dcce385b28737689ad64fd785a797e57897589aed08db6e45
IMAGE=debian:trixie

here=$(cd "$(dirname "$0")" && pwd)
out=${1:-$HOME/restore-bench-iso}
umask 077
mkdir -p "$out"
chmod 700 "$out"
out=$(cd "$out" && pwd)

fetch() { # url dest sha256
  if [ ! -f "$2" ] || ! echo "$3  $2" | sha256sum -c --status; then
    echo "build-iso: downloading $1"
    curl -fsSL --retry 3 -o "$2.part" "$1"
    mv "$2.part" "$2"
  fi
  echo "$3  $2" | sha256sum -c --quiet
}

fetch "$PVE_ISO_URL" "$out/$PVE_ISO" "$PVE_ISO_SHA256"
fetch "$KEYRING_URL" "$out/proxmox-archive-keyring-trixie.gpg" "$KEYRING_SHA256"

result="$out/restore-bench-${PVE_ISO%.iso}-$(date -u +%Y%m%d).iso"
cid=""
stage=$(mktemp -d "$out/stage.XXXXXX")
trap 'if [ -n "$cid" ]; then docker rm -f "$cid" >/dev/null 2>&1 || true; fi; rm -rf "$stage"' EXIT
cid=$(docker create "$IMAGE" bash /w/container-build.sh)

cp "$here/answer.toml" "$here/first-boot.sh" "$here/container-build.sh" "$stage/"
ln "$out/$PVE_ISO" "$stage/src.iso" 2>/dev/null || cp "$out/$PVE_ISO" "$stage/src.iso"
cp "$out/proxmox-archive-keyring-trixie.gpg" "$stage/keyring.gpg"
chmod 755 "$stage/first-boot.sh" "$stage/container-build.sh"

docker cp "$stage/." "$cid:/w"
docker start -a "$cid"
docker cp "$cid:/w/out.iso" "$result"
chmod 600 "$result"

echo "build-iso: $result"
sha256sum "$result"
