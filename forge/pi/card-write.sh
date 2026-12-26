#!/usr/bin/env bash
# Write an image to an SD card, verify it byte for byte, and give the card its
# own identity (forge/pi/README.md).
#
#   forge/pi/card-write.sh [--hook <script>]... <image> /dev/disk/by-id/<card> [hostname]
#
# <image> may be raw, .zst, .xz or .gz. The card is overwritten without asking:
# check its name with `ls -l /dev/disk/by-id/ | grep -v part` first.
#
# With a hostname, the image must hold Raspberry Pi OS. The card then gets that
# hostname and new SSH host keys, so two cards written from one image never
# answer as each other, and each --hook runs with the card mounted.
# Without one, the image is only written and verified: that is for vendor
# images such as Batocera, which set themselves up at first boot.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=forge/pi/lib.sh
. "$here/lib.sh"
usage="usage: $0 [--hook <script>]... <image> /dev/disk/by-id/<card> [hostname]"

hooks=()
while [ "${1:-}" = --hook ]; do hooks+=("${2:?$usage}"); shift 2; done
[ $# -ge 2 ] && [ $# -le 3 ] || die "$usage" 2
img=$1 byid=$2 name=${3:-}
[ -z "$name" ] || valid_host "$name" || die "bad hostname: $name" 2
[ -n "$name" ] || [ ${#hooks[@]} -eq 0 ] || die "--hook needs a hostname: without one the card is never mounted" 2
check_hooks "${hooks[@]}"
[ -r "$img" ] || die "no image at $img" 2

dev=$(card_device "$byid")
echo "target: $dev, $(lsblk -dn -o MODEL,SIZE,TRAN "$dev" | tr -s ' ')"
size=$(image_size "$img")
devsize=$(lsblk -dn -b -o SIZE "$dev")
[ "$size" -le "$devsize" ] || die "image ($size bytes) is larger than the card ($devsize)"

unmount_card() {
  local p
  for p in $(lsblk -ln -o PATH "$dev" | tail -n +2); do
    if findmnt -n "$p" >/dev/null; then udisksctl unmount -b "$p" >/dev/null 2>&1 || sudo umount "$p"; fi
  done
}

unmount_card
echo "writing $(basename "$img") ($size bytes) to $dev at $(date +%T)"
image_cat "$img" | sudo dd of="$dev" bs=4M iflag=fullblock oflag=direct conv=fsync status=none
sync
echo 3 | sudo tee /proc/sys/vm/drop_caches >/dev/null
echo "verifying at $(date +%T)"
image_cat "$img" | sudo cmp -n "$size" - "$dev"
echo "verified: the card matches the image"
[ -n "$name" ] || { echo "done at $(date +%T): written as is, no identity set"; exit 0; }

sudo partprobe "$dev" 2>/dev/null || true
sudo udevadm settle || true
sleep 2
unmount_card # a desktop may have mounted it again
boot=$(mktemp -d) root=$(mktemp -d)
cleanup() {
  sync
  sudo umount "$boot" 2>/dev/null || true
  sudo umount "$root" 2>/dev/null || true
  rmdir "$boot" "$root" 2>/dev/null || true
}
trap cleanup EXIT
sudo mount "$(lsblk -ln -o PATH "$dev" | sed -n 2p)" "$boot"
sudo mount "$(lsblk -ln -o PATH "$dev" | sed -n 3p)" "$root"
is_pi_os "$root" || die "no Raspberry Pi OS on this card, so it has no new identity. For a vendor image, leave the hostname out"

old=$(cat "$root/etc/hostname")
valid_host "$old" || die "the image's hostname '$old' looks wrong"
echo "$name" | sudo tee "$root/etc/hostname" >/dev/null
sudo sed -i -E "s/^127\.0\.1\.1[[:space:]].*/127.0.1.1\t$name/" "$root/etc/hosts"
# cloud-init has usually run in the image already; this keeps its file honest.
if [ -f "$boot/user-data" ]; then
  sudo sed -i -E "s/^hostname: .*/hostname: $name/; s/\b$old\b/$name/g" "$boot/user-data"
fi

sudo rm -f "$root"/etc/ssh/ssh_host_*
sudo ssh-keygen -A -f "$root" >/dev/null
for k in "$root"/etc/ssh/ssh_host_*.pub; do
  sudo sed -i -E "s/ [^ ]+@[^ ]+\$/ root@$name/" "$k" # not this machine's name
  echo "host key: $(sudo ssh-keygen -lf "$k")"
done

run_hooks "$boot" "$root" "$name" "${hooks[@]}" || die "a hook failed: don't use this card" 1
cleanup
trap - EXIT
echo "done at $(date +%T): $old -> $name"
