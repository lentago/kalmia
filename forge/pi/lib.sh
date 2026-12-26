# shellcheck shell=bash
# Shared by the forge/pi scripts: the target checks that keep a card write off
# the wrong disk, and reading images whatever they are compressed with.
# Sourced, never run. tests/pi-cards.sh covers it.

die() { echo "$1" >&2; exit "${2:-9}"; }

is_block() { [ -b "$1" ]; }

valid_host() { [[ "$1" =~ ^[a-z][a-z0-9-]{0,62}$ ]]; }

# The disks under this machine's own filesystems and swap, through LVM, LUKS
# or RAID: every one is off limits, not just the root's direct parent. A card
# the desktop auto-mounted under /media or /run/media doesn't count.
system_disks() {
  local src
  { findmnt -rn -o SOURCE,TARGET | awk '$2 !~ "^/(media|run/media)/" {print $1}'
    swapon --noheadings --show=NAME 2>/dev/null || true
  } | sed 's/\[.*//' | grep '^/dev/' | sort -u | while read -r src; do
    lsblk -sndo PATH,TYPE "$src" 2>/dev/null | awk '$2=="disk"{print $1}'
  done | sort -u
}

# card_device <by-id path>: prints the kernel device, or dies. The by-id path
# is required so a typo can't name a system disk.
card_device() {
  local dev
  [[ "$1" == /dev/disk/by-id/* ]] || die "give the device as /dev/disk/by-id/..." 2
  dev=$(readlink -f "$1")
  is_block "$dev" || die "$1 is not a block device" 2
  [ "$(lsblk -dn -o TYPE "$dev")" = disk ] || die "refusing: $dev is not a whole disk"
  if system_disks | grep -qxF "$dev"; then die "refusing: $dev holds a mounted filesystem or swap"; fi
  case "$(lsblk -dn -o TRAN "$dev")" in
    mmc | usb) ;;
    *) die "refusing: $dev is not an SD card or USB reader" ;;
  esac
  # Cards are 32-256 GB. Anything bigger is a drive, not a card.
  [ "$(lsblk -dn -b -o SIZE "$dev")" -le $((300 * 1000 ** 3)) ] || die "refusing: $dev is over 300 GB, not a card"
  echo "$dev"
}

# image_cat <image>: the raw image on stdout.
image_cat() {
  case "$1" in
    *.zst) zstd -dcq "$1" ;;
    *.xz) xz -dcq "$1" ;;
    *.gz) gzip -dcq "$1" ;;
    *) cat "$1" ;;
  esac
}

# image_size <image>: the raw image's size in bytes. A .gz records its size
# modulo 4 GiB, and a streamed .zst records none, so those are counted.
image_size() {
  local n=""
  case "$1" in
    *.zst) n=$(zstd -lv "$1" 2>/dev/null | awk '/Decompressed Size/ {gsub(/[(),]/,""); for(i=1;i<=NF;i++) if($i=="B") print $(i-1)}' | tail -1) ;;
    *.xz) n=$(xz --robot -l "$1" | awk '$1=="totals"{print $5}') ;;
    *.gz) ;;
    *) n=$(stat -c %s "$1") ;;
  esac
  [[ "$n" =~ ^[1-9][0-9]*$ ]] || n=$(image_cat "$1" | wc -c)
  [ "$n" -gt 0 ] || die "can't tell the size of $1"
  echo "$n"
}

# is_pi_os <root>: a Raspberry Pi OS root filesystem is mounted there.
is_pi_os() { sudo grep -qs 'Raspberry Pi reference' "$1/etc/rpi-issue"; }

# run_hooks <boot dir or ""> <root dir> <hostname> <hook>...: the first three
# reach each hook as CARD_BOOT, CARD_ROOT and CARD_HOST. A hook that fails
# fails the caller.
run_hooks() {
  local boot=$1 root=$2 host=$3 h
  shift 3
  for h in "$@"; do
    echo "hook: $(basename "$h")"
    CARD_BOOT="$boot" CARD_ROOT="$root" CARD_HOST="$host" "$h" || return 1
  done
}

# check_hooks <hook>...: refuse a missing one before any work is done.
check_hooks() { local h; for h in "$@"; do [ -x "$h" ] || die "hook $h is not an executable file" 2; done; }
