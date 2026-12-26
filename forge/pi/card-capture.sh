#!/usr/bin/env bash
# Capture a running Raspberry Pi's SD card as an image: shrunk to fit any
# "32 GB" card, compressed, hashed (forge/pi/README.md).
#
#   forge/pi/card-capture.sh [--jump <user@host>] [--hook <script>]... \
#       [--check <file>]... <user@pi> <image-name>
#
# The Pi stays up. Its root must be read-only under the overlay, so e2image
# copies a consistent root, file data and all, but only the used blocks. The
# boot partition is copied raw while mounted, so its FAT dirty bit comes along;
# card-build.sh clears it.
#
# AN IMAGE HOLDS THE PI'S SECRETS: saved wifi, SSH host keys and whatever keys
# the product put there. It is written mode 0600 to CARD_DIR (default
# ~/pi-images). CARD_NAS (user@host:/dir) also copies it to a private directory
# there, 0700, for a backup. Never put one on a shared folder, a web server or
# GitHub. A --hook removes what must not leave the
# card, such as a tunnel key; if one fails, the image is deleted.
#
# --check adds a file to the copy's spot-check. CARD_SSH_OPTS adds ssh options
# for the Pi, such as "-o HostKeyAlias=<name>".
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=forge/pi/lib.sh
. "$here/lib.sh"
usage="usage: $0 [--jump <user@host>] [--hook <script>]... [--check <file>]... <user@pi> <image-name>"

jump="" hooks=() files=(/usr/lib/aarch64-linux-gnu/libc.so.6 /etc/hostname /etc/passwd)
while [ $# -gt 0 ]; do
  case "$1" in
    --jump) jump=${2:?$usage}; shift 2 ;;
    --hook) hooks+=("${2:?$usage}"); shift 2 ;;
    --check) files+=("${2:?$usage}"); shift 2 ;;
    -*) die "$usage" 2 ;;
    *) break ;;
  esac
done
[ $# -eq 2 ] || die "$usage" 2
addr=$1 image=$2
[[ "$image" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "bad image name: $image" 2
for f in "${files[@]}"; do [[ "$f" =~ ^/[A-Za-z0-9/._-]+$ ]] || die "bad --check path: $f" 2; done
check_hooks "${hooks[@]}"
dir=${CARD_DIR:-$HOME/pi-images}
nas=${CARD_NAS:-}
total=$((28 * 1024 ** 3))
img="$dir/$image.img"
read -ra ssh_opts <<<"${CARD_SSH_OPTS:-}"

# Through the jump host when given (it holds the Pi's host key), else direct.
pi() {
  if [ -n "$jump" ]; then
    ssh -o BatchMode=yes "$jump" "ssh -o BatchMode=yes ${ssh_opts[*]} $addr $(printf %q "$1")"
  else
    # shellcheck disable=SC2029 # $1 is the remote command, expanded here on purpose
    ssh -o BatchMode=yes "${ssh_opts[@]}" "$addr" "$1"
  fi
}

umask 077
install -d -m 0700 "$dir"
for f in "$img" "$img.zst"; do [ ! -e "$f" ] || die "$f exists; pick another name" 2; done

loop="" root=""
cleanup() {
  [ -z "$root" ] || { sudo umount "$root" 2>/dev/null || true; rmdir "$root" 2>/dev/null || true; }
  [ -z "$loop" ] || sudo losetup -d "$loop" 2>/dev/null || true
  # Only a finished capture leaves an image: a half-made one may hold a key
  # its hook never got to.
  rm -f "$img"
}
trap cleanup EXIT
attach() { loop=$(sudo losetup -f --show "$@" -P "$img"); }
detach() { sudo losetup -d "$loop"; loop=""; }
fsck_root() { sudo e2fsck -fy "${loop}p2" >/dev/null 2>&1 || [ $? -le 1 ] || die "e2fsck failed" 1; }

name=$(pi hostname)
echo "== $image from $name ($addr) at $(date +%T)"
[ "$(pi 'findmnt -no FSTYPE /')" = overlay ] || die "the overlay is off: the root could change mid-copy"
layout=$(pi 'sudo sfdisk -d /dev/mmcblk0')
p2start=$(sed -n 's#^/dev/mmcblk0p2 : start= *\([0-9]*\),.*#\1#p' <<<"$layout")
if [ -z "$p2start" ] || grep -q '^/dev/mmcblk0p3' <<<"$layout"; then die "unexpected partition layout"; fi
used=$(pi 'sudo dumpe2fs -h /dev/mmcblk0p2 2>/dev/null' | awk -F: '/^Block count/{c=$2} /^Free blocks/{f=$2} END{printf "%d", (c-f)*4096}')
[ "$used" -lt $((total - p2start * 512 - 2 * 1024 ** 3)) ] || die "root uses $used bytes: too much for 28 GiB"
truncate -s "$(pi 'sudo blockdev --getsize64 /dev/mmcblk0')" "$img"
card=$(stat -c %s "$img")
head_bytes=$((p2start * 512))
pi sync

echo "1/5 partition table and boot partition"
pi "sudo head -c $head_bytes /dev/mmcblk0 | zstd -3 -T0 -q" | zstd -dq |
  dd of="$img" conv=notrunc,sparse bs=4M iflag=fullblock status=none
there=$(pi "sudo head -c $head_bytes /dev/mmcblk0 | sha256sum" | cut -c1-64)
if [ "$there" = "$(head -c "$head_bytes" "$img" | sha256sum | cut -c1-64)" ]; then
  echo "    matches the card"
else
  echo "    WARNING: changed during the copy (the boot partition is writable)"
fi

echo "2/5 root filesystem, used blocks with their data, at $(date +%T)"
pi 'sudo e2image -ra /dev/mmcblk0p2 - | zstd -3 -T0 -q' | zstd -dq |
  dd of="$img" seek="$head_bytes" oflag=seek_bytes conv=notrunc,sparse bs=4M iflag=fullblock status=none
truncate -s "$card" "$img"

echo "3/5 spot-check file hashes against the Pi"
root=$(mktemp -d)
attach -r
sudo mount -o ro,noload "${loop}p2" "$root"
ours=$(for f in "${files[@]}"; do sudo sha256sum "$root$f" | cut -c1-64; done)
sudo umount "$root"
detach
theirs=$(pi "for f in ${files[*]}; do sudo sha256sum /media/root-ro\$f | cut -c1-64; done")
[ "$ours" = "$theirs" ] || die "spot-check FAILED: the image's files differ from the Pi's" 1
echo "    ${#files[@]} files match"

echo "4/5 hooks, then shrink to 28 GiB, at $(date +%T)"
attach
fsck_root
if [ ${#hooks[@]} -gt 0 ]; then
  sudo mount "${loop}p2" "$root"
  run_hooks "" "$root" "$name" "${hooks[@]}" || die "a hook failed; the image was deleted" 1
  sudo umount "$root"
  fsck_root # resize2fs refuses a filesystem mounted since its last check
fi
p2sectors=$((total / 512 - p2start))
sudo resize2fs "${loop}p2" $((p2sectors / 8)) 2>&1 | tail -1
detach
echo ",$p2sectors" | sudo sfdisk -q -N 2 --no-reread --no-tell-kernel "$img"
truncate -s "$total" "$img"
attach -r
sudo e2fsck -fn "${loop}p2" 2>&1 | tail -1
detach

echo "5/5 compress and hash at $(date +%T)"
sha256sum "$img" | sed "s#  .*#  $image.img#" >"$dir/$image.img.sha256"
zstd -6 -T0 -q "$img" -o "$img.zst"
if [ -n "$nas" ]; then
  nas_host=${nas%%:*} nas_dir=${nas#*:}
  on_nas() { ssh -o BatchMode=yes "$nas_host" "$@"; }
  on_nas "install -d -m 0700 '$nas_dir'"
  for f in "$image.img.zst" "$image.img.sha256"; do
    # shellcheck disable=SC2094 # one is here, the other is on the NAS
    on_nas "umask 077; cat > '$nas_dir/$f.partial' && mv '$nas_dir/$f.partial' '$nas_dir/$f'" <"$dir/$f"
  done
  [ "$(on_nas "zstd -dc '$nas_dir/$image.img.zst' | sha256sum" | cut -c1-64)" = "$(cut -c1-64 "$dir/$image.img.sha256")" ] ||
    die "the NAS copy does not match; the local one is good: $img.zst" 1
  echo "    copied to $nas_host and verified there"
fi
echo "done at $(date +%T): $img.zst"
