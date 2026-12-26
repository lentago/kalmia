#!/usr/bin/env bash
# The card flasher's checks (forge/pi/lib.sh, #477): a write can never be
# pointed at a system disk or at anything that isn't a card, and an image's
# size is right whatever it is compressed with. Needs no root and no card: the
# machine's disks are stood in for by the functions below.
#
#   tests/pi-cards.sh
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=forge/pi/lib.sh
. forge/pi/lib.sh
fails=0
check() { # <what> <want> <got>
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want '$2', got '$3'"; fails=$((fails + 1)); fi
}

# --- a stand-in machine: root on LVM on LUKS on nvme0n1, swap on sda, a card
# at mmcblk0 whose partition the desktop mounted, and a big USB drive at sdc.
declare -A tran=([nvme0n1]=nvme [sda]=usb [mmcblk0]=mmc [sdb]=sata [sdc]=usb [sdd]=usb)
declare -A size=([nvme0n1]=500000000000 [sda]=64000000000 [mmcblk0]=32000000000 [sdb]=32000000000 [sdc]=2000000000000 [sdd]=64000000000)
findmnt() { printf '%s\n' '/dev/mapper/vg-root /' '/dev/nvme0n1p1 /boot/efi' 'tmpfs /tmp' '/dev/mmcblk0p1 /media/me/bootfs' '/dev/sdd1 /srv/media'; }
swapon() { echo /dev/sda2; }
lsblk() {
  local dev=${!#} base; base=$(basename "$dev")
  case "$*" in
    *PATH,TYPE*)
      case "$base" in
        vg-root) printf '%s\n' "$dev lvm" '/dev/mapper/crypt crypt' '/dev/nvme0n1p3 part' '/dev/nvme0n1 disk' ;;
        nvme0n1p*) printf '%s\n' "$dev part" '/dev/nvme0n1 disk' ;;
        sd??) printf '%s\n' "$dev part" "/dev/${base:0:3} disk" ;;
        mmcblk0p*) printf '%s\n' "$dev part" '/dev/mmcblk0 disk' ;;
      esac ;;
    *TRAN*) echo "${tran[$base]:-}" ;;
    *SIZE*) echo "${size[$base]:-0}" ;;
    *TYPE*) if [[ "$base" == *p1 || "$base" == sd?1 ]]; then echo part; else echo disk; fi ;;
  esac
}
readlink() { echo "/dev/${2##*/by-id/}"; }
is_block() { true; }

try() { local out rc=0; out=$(card_device "$1" 2>&1) || rc=$?; echo "$rc $out"; }
id=/dev/disk/by-id
check "the card is accepted, though the desktop mounted it" "0 /dev/mmcblk0" "$(try $id/mmcblk0)"
check "a plain device name" "2 give the device as /dev/disk/by-id/..." "$(try /dev/mmcblk0)"
check "the root disk, under LVM and LUKS" "9 refusing: /dev/nvme0n1 holds a mounted filesystem or swap" "$(try $id/nvme0n1)"
check "a USB disk holding swap" "9 refusing: /dev/sda holds a mounted filesystem or swap" "$(try $id/sda)"
check "a USB disk mounted under /srv/media" "9 refusing: /dev/sdd holds a mounted filesystem or swap" "$(try $id/sdd)"
check "an internal SATA disk" "9 refusing: /dev/sdb is not an SD card or USB reader" "$(try $id/sdb)"
check "a 2 TB USB drive" "9 refusing: /dev/sdc is over 300 GB, not a card" "$(try $id/sdc)"
check "a partition" "9 refusing: /dev/mmcblk0p1 is not a whole disk" "$(try $id/mmcblk0p1)"
unset -f findmnt swapon lsblk readlink

for h in kiosk-5 a; do valid_host "$h" && r=yes || r=no; check "hostname '$h'" yes "$r"; done
for h in "" 5pi Pi "a b" "x;reboot" "a/b"; do valid_host "$h" && r=yes || r=no; check "hostname '$h' refused" no "$r"; done

t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
head -c 3000001 /dev/zero >"$t/a.img"
zstd -q "$t/a.img" -o "$t/b.img.zst"; zstd -qc <"$t/a.img" >"$t/streamed.img.zst"
xz -k "$t/a.img"; gzip -k "$t/a.img"
for f in a.img b.img.zst streamed.img.zst a.img.xz a.img.gz; do
  check "size of $f" 3000001 "$(image_size "$t/$f")"
  check "contents of $f" same "$(image_cat "$t/$f" | cmp -s - "$t/a.img" && echo same || echo differ)"
done

# shellcheck disable=SC2016 # the hook expands these, not this script
printf '#!/bin/sh\necho "$CARD_BOOT|$CARD_ROOT|$CARD_HOST" > "%s/hook"\n' "$t" >"$t/good"; printf '#!/bin/sh\nexit 3\n' >"$t/bad"
chmod +x "$t/good" "$t/bad"
run_hooks /b /r pi-1 "$t/good" >/dev/null; check "a hook gets the card's paths and name" "/b|/r|pi-1" "$(cat "$t/hook")"
run_hooks /b /r pi-1 "$t/good" "$t/bad" >/dev/null && r=passed || r=failed; check "a failing hook fails the run" failed "$r"
run_hooks /b /r pi-1 && r=passed || r=failed; check "no hooks is fine" passed "$r"
(check_hooks "$t/none") 2>/dev/null && r=passed || r=refused; check "a missing hook is refused up front" refused "$r"

[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
