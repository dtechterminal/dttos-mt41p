#!/bin/bash
# The first boot of an image as far as the LAN goes, on a PC: which addresses
# do the bridge, its ports and a WAN on one of them get? Runs the image's own
# programs (qemu-user) in a network of its own, with a made-up address.
#
#   tests/lan.sh openwrt/build_dir/target-*/root-airoha [NETIFD]
#
# NETIFD: what tests/build-netifd.sh made. qemu-user cannot pass on what netifd
# does to a bridge, so without it only the written settings are checked.
#
# Needs qemu-arm-static and a kernel that lets a user register an emulator in
# a namespace of his own (6.7 or later). Changes nothing on the PC.
set -euo pipefail

if [ "${3:-}" != inside ]; then
	# an empty first argument would copy all of this PC
	[ -x "${1:-}/bin/busybox" ] && [ ! "$1" -ef / ] || { sed -n '6p' "$0" >&2; exit 2; }
	root=$(mktemp -d)
	trap 'chmod -R u+w "$root"; rm -rf "$root"' EXIT
	cp -a "$1/." "$root/"
	cp "$(dirname "$0")/../device/files/etc/uci-defaults/98_mt41p-lan" "$root/98"
	unshare -Urnmpf "$0" "$root" "${2:-}" inside
	exit
fi

root=$1 native=$2
mount -t proc none "$root/proc"
mount -t binfmt_misc none /proc/sys/fs/binfmt_misc
echo ':arm:M::\x7fELF\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x28\x00:\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff:'"$(command -v qemu-arm-static)"':F' \
	> /proc/sys/fs/binfmt_misc/register
in_root() { PATH=/usr/sbin:/usr/bin:/sbin:/bin chroot "$root" "$@"; }

# the router as preinit leaves it: every port has the base address
base=00:00:5e:00:53:10
wan=00:00:5e:00:53:11
ip link set lo up
for dev in eth0 lan1 lan2 lan3 lan4; do
	ip link add $dev type dummy
	ip link set $dev address $base
done
# the /sys of this network. Where the kernel allows no new one (a sandbox with a
# read-only /sys), a folder with the addresses has to do: the image's scripts
# read them there, everything else here goes over netlink.
if ! mount -t sysfs none /sys 2>/dev/null; then
	mount -t tmpfs none /sys
	for dev in eth0 lan1 lan2 lan3 lan4; do
		mkdir -p /sys/class/net/$dev
		echo $base > /sys/class/net/$dev/address
		echo 3 > /sys/class/net/$dev/addr_assign_type	# set by hand, as above
	done
	echo "note: no /sys of its own, a stand-in with the addresses only"
fi
mount --bind /sys "$root/sys"
mount -t tmpfs none "$root/tmp"
mkdir -p "$root/tmp/sysinfo" "$root/tmp/run" "$root/tmp/lock" "$root/tmp/state" "$root/dev" "$root/lib/preinit"
mount -t tmpfs -o mode=755 none "$root/dev"
for n in null zero urandom random; do touch "$root/dev/$n"; mount --bind /dev/$n "$root/dev/$n"; done
echo gxgroup,mt41p > "$root/tmp/sysinfo/board_name"
echo "GX Group MT41P" > "$root/tmp/sysinfo/model"
echo pi_ip=192.0.2.1 > "$root/lib/preinit/00_preinit.conf"

in_root /bin/board_detect
in_root /bin/config_generate
in_root /bin/sh /98

fail=0
is() {	# what, got, want
	if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "BAD  $1: '$2', want '$3'"; fail=1; fi
}
get() { in_root uci -q get "network.$1" || true; }
mac() { ip -o link show dev "$1" 2>/dev/null | sed -n 's,.*link/ether \([^ ]*\).*,\1,p'; }

is "the LAN bridge is written with the base address" "$(get @device[0].name) $(get @device[0].macaddr)" "br-lan $base"
is "it has all four ports" "$(get @device[0].ports)" "lan1 lan2 lan3 lan4"
is "no port has an address in the settings" "$(get @device[1])" ""
is "the LAN address" "$(get lan.ipaddr)" 192.0.2.1/24

if [ -z "$native" ]; then
	echo "skipped: network restart, WAN and VLAN (they need NETIFD)"
	exit $fail
fi

# netifd brings the bridge up, twice: the second time it finds the ports as it
# left them the first time
# (a link into the router's /tmp)
cp --remove-destination "$root/tmp/sysinfo/board.json" "$root/etc/board.json"
mount --bind "$root/etc" /etc
export LD_LIBRARY_PATH=$native/lib
sock=$root/tmp/ubus.sock
"$native/sbin/ubusd" -s "$sock" &
sleep 1
"$native/sbin/netifd" -s "$sock" -p "$root/lib/netifd" -h /bin/true -r "$root/tmp/resolv.conf" -S > "$root/tmp/log" 2>&1 &
sleep 3
netifd() { "$native/bin/ubus" -s "$sock" call network "$1"; sleep 3; }
is "up: the bridge" "$(mac br-lan)" $base
netifd restart
is "after a network restart: the bridge" "$(mac br-lan)" $base

# lan4 leaves the bridge and gets the WAN, as the web UI does it
in_root uci -q del_list network.@device[0].ports=lan4
in_root uci -q batch <<-E
	set network.wan=interface
	set network.wan.device=lan4
	set network.wan.proto=static
	set network.wan.ipaddr=198.51.100.2/24
	commit network
E
netifd reload
is "WAN on lan4: its address" "$(mac lan4)" $wan
is "WAN on lan4: it is up" "$(ip -4 -o addr show lan4 | grep -c 198.51.100.2/24)" 1
is "WAN on lan4: out of the bridge" "$(ip -o link show master br-lan | sed 's/^[0-9]*: \([^:@]*\).*/\1/' | sort | xargs)" "lan1 lan2 lan3"
is "WAN on lan4: the bridge" "$(mac br-lan)" $base

# with a VLAN tag
in_root uci -q set network.wan.device=lan4.7
in_root uci commit network
netifd reload
is "WAN on VLAN 7 of lan4: its address" "$(mac lan4.7)" $wan

# an address the user typed in wins
in_root uci -q batch <<-E
	set network.wan.device=lan4
	add network device
	set network.@device[-1].name=lan4
	set network.@device[-1].macaddr=00:00:5e:00:53:77
	commit network
E
netifd reload
is "a copied address for lan4" "$(mac lan4)" 00:00:5e:00:53:77

[ $fail = 0 ] && echo "All passed."
exit $fail
