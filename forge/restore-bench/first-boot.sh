#!/bin/bash
# First boot of the restore bench (kalmia#449), run by the Proxmox installer's
# first-boot hook before networking starts (answer.toml, [first-boot]).
#
# The installer bridges the NIC into vmbr0 and puts the management address on
# the bridge. This moves the address onto the NIC itself (lan0, pinned by MAC in
# answer.toml) and leaves vmbr0 with no ports and no address, IPv6 link-local
# included, so a restored guest can reach neither the LAN nor the host. Restored
# guests attach to vmbr0, so no bridge on this host has a path to the LAN.
#
# On anything unexpected it changes nothing and exits non-zero: the box stays
# reachable on the installer's layout, and the drill refuses to run while any
# bridge has a physical member. The restore_bench role (#453) templates the
# same file afterwards (its templates/interfaces.j2), so keep the two identical.
set -euo pipefail

# proxmox-first-boot passes the stage as $1 (before-network, network-online,
# fully-up). An absolute path, for testing, names another file. Anything else
# is refused, so a mistyped test path never reaches the live file.
case ${1:-} in
  ''|before-network|network-online|fully-up) f=/etc/network/interfaces ;;
  /*) f=$1 ;;
  *) echo "first-boot: unexpected argument '$1': a stage name or an absolute path" >&2; exit 2 ;;
esac

if grep -q '^iface lan0 inet static' "$f"; then
  echo "first-boot: $f already has the bench layout"
  exit 0
fi

addr=$(awk '$1 == "address" { print $2; exit }' "$f")
gw=$(awk '$1 == "gateway" { print $2; exit }' "$f")
port=$(awk '$1 == "bridge-ports" { print $2; exit }' "$f")

if [ -z "$addr" ] || [ -z "$gw" ] || [ "$port" != lan0 ]; then
  echo "first-boot: unexpected installer layout in $f (address='$addr' gateway='$gw' bridge-ports='$port'); leaving it" >&2
  exit 1
fi

cp -a "$f" "$f.installer"
tmp=$(mktemp "$f.XXXXXX")
cat >"$tmp" <<EOF
# Managed by kalmia (kalmia#449): written on first boot by
# forge/restore-bench/first-boot.sh. The restore bench's management address
# sits on the NIC itself, and vmbr0, where restored guests attach, has no
# ports and no address. No bridge on this host reaches the LAN.

auto lo
iface lo inet loopback

auto lan0
iface lan0 inet static
	address $addr
	gateway $gw

auto vmbr0
iface vmbr0 inet manual
	bridge-ports none
	bridge-stp off
	bridge-fd 0
	post-up echo 1 > /proc/sys/net/ipv6/conf/vmbr0/disable_ipv6
EOF
chmod 644 "$tmp"
mv "$tmp" "$f"
echo "first-boot: management address $addr moved to lan0; vmbr0 has no ports"
