#!/usr/bin/env bash
# Build a card image on this machine, with no Pi: run a playbook against a copy
# of a base image, in a chroot under ARM emulation (forge/pi/README.md).
#
#   forge/pi/card-build.sh [--size <GiB>] [--hook <script>]... <base.img.zst> <image-name> \
#       -- <ansible-playbook arguments, with --limit for one host>
#
# The base may be raw, .zst, .xz or .gz and needs the raw image's hash beside it
# (<base>.img.sha256), as card-capture.sh writes it. It must hold Raspberry Pi
# OS. --size grows the image and its root first: a stock download has no room
# for a browser. The result goes to CARD_DIR
# (default ~/pi-images), mode 0600. It holds whatever secrets the base held.
#
# The playbook runs with ansible_connection=community.general.chroot, so a
# play skips what needs a running system by testing `ansible_is_chroot`.
# Each --hook then runs with the image mounted: use one to check the result or
# to refuse an image that holds a key it shouldn't.
#
# Needs: qemu-user-binfmt, ansible with community.general, zstd, sudo.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=forge/pi/lib.sh
. "$here/lib.sh"
usage="usage: $0 [--size <GiB>] [--hook <script>]... <base.img.zst> <image-name> -- <ansible-playbook arguments>"

hooks=() grow=""
while [ $# -gt 0 ]; do
  case "$1" in
    --size) grow=${2:?$usage}; shift 2 ;;
    --hook) hooks+=("$(realpath "${2:?$usage}")"); shift 2 ;;
    *) break ;;
  esac
done
[[ "$grow" =~ ^([1-9][0-9]{0,2})?$ ]] || die "bad --size: $grow" 2
[ $# -ge 4 ] && [ "$3" = -- ] || die "$usage" 2
base=$1 image=$2
shift 3
[[ "$image" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "bad image name: $image" 2
check_hooks "${hooks[@]}"
dir=${CARD_DIR:-$HOME/pi-images}
img="$dir/$image.img"
umask 077
install -d -m 0700 "$dir"
for f in "$img" "$img.zst"; do [ ! -e "$f" ] || die "$f exists; pick another name" 2; done
sum="${base%.img*}.img.sha256"
[ -r "$base" ] && [ -r "$sum" ] || die "need $base and its hash, $sum" 2
# F: the emulator is loaded once, up front, so it also works inside a chroot.
grep -qs '^flags:.*F' /proc/sys/fs/binfmt_misc/qemu-aarch64 || die "install qemu-user-binfmt first" 2

loop="" root=$(mktemp -d)
cleanup() {
  sudo umount -R "$root" 2>/dev/null || true
  rmdir "$root" 2>/dev/null || true
  [ -z "$loop" ] || sudo losetup -d "$loop" 2>/dev/null || true
  rm -f "$img" # a finished build has already become .img.zst
}
trap cleanup EXIT

echo "unpacking $(basename "$base") at $(date +%T)"
image_cat "$base" | dd of="$img" conv=sparse bs=4M iflag=fullblock status=none
truncate -s "$(image_size "$base")" "$img"
[ "$(sha256sum "$img" | cut -c1-64)" = "$(cut -c1-64 "$sum")" ] || die "$base does not match its sha256" 1
if [ -n "$grow" ]; then
  [ $((grow * 1024 ** 3)) -gt "$(stat -c %s "$img")" ] || die "--size $grow is not larger than the base" 2
  truncate -s "${grow}G" "$img"
  echo ',+' | sudo sfdisk -q -N 2 --no-reread --no-tell-kernel "$img"
fi
loop=$(sudo losetup -f --show -P "$img")
if [ -n "$grow" ]; then
  sudo e2fsck -fy "${loop}p2" >/dev/null 2>&1 || [ $? -le 1 ] || die "e2fsck failed" 1
  sudo resize2fs "${loop}p2" 2>&1 | tail -1
fi
sudo mount "${loop}p2" "$root"
boot="$root/boot/firmware"
sudo mount "${loop}p1" "$boot"
is_pi_os "$root" || die "no Raspberry Pi OS root in the image"
# Private, so mounting and unmounting here never reaches this machine's own.
for m in proc sys dev dev/pts; do
  sudo mount --bind "/$m" "$root/$m"
  sudo mount --make-private "$root/$m"
done
sudo mount -t tmpfs tmpfs "$root/run"
sudo mkdir -p "$root/run/systemd/resolve" "$root/run/sshd" # sshd -t wants the second
# DNS for apt inside the chroot: a mount over the image's file, gone after.
resolv=$(sudo chroot "$root" readlink -m /etc/resolv.conf)
sudo mkdir -p "$root$(dirname "$resolv")"
sudo test -e "$root$resolv" || sudo touch "$root$resolv"
sudo mount --bind "$(readlink -f /etc/resolv.conf)" "$root$resolv"

echo "running the playbook at $(date +%T)"
# Its own umask: the 077 above is for the image file, and would leave what the
# play creates inside unreadable to the image's own users.
sudo env ANSIBLE_PIPELINING=1 ${ANSIBLE_CONFIG:+ANSIBLE_CONFIG="$ANSIBLE_CONFIG"} \
  sh -c 'umask 022; exec ansible-playbook "$@"' sh "$@" \
  -e ansible_connection=community.general.chroot -e ansible_host="$root" \
  -e ansible_user=root -e ansible_become=false -e ansible_python_interpreter=/usr/bin/python3

name=$(sudo cat "$root/etc/hostname")
run_hooks "$boot" "$root" "$name" "${hooks[@]}" || die "a hook failed; the image was deleted" 1
# Start the clock at today, not at the base image's date, until NTP answers:
# timesyncd starts from this file's time.
sudo touch "$root/var/lib/systemd/timesync/clock"

sudo umount -R "$root"
sudo e2fsck -fy "${loop}p2" >/dev/null 2>&1 || [ $? -le 1 ] || die "e2fsck failed" 1
sudo e2fsck -fn "${loop}p2" 2>&1 | tail -1
# A captured image's boot partition was mounted at the time, so its dirty flag
# is set: clear it (-a exits 1 for that), then it must check clean.
sudo fsck.vfat -a "${loop}p1" >/dev/null || [ $? -le 1 ] || die "fsck.vfat failed" 1
sudo fsck.vfat -n "${loop}p1" | tail -1
sudo losetup -d "$loop"
loop=""
sha256sum "$img" | sed "s#  .*#  $image.img#" >"$dir/$image.img.sha256"
zstd -3 -T0 -q "$img" -o "$img.zst"
echo "built $img.zst for $name at $(date +%T)"
