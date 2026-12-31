#!/usr/bin/env bash
# The first start's settings, run on a PC: the built image's own programs under
# qemu-arm-static, with two made-up radios. It has no real radio and no real
# network, so it only shows that the settings come out right.
#
#   tests/first-boot.sh [<rootfs.squashfs>]    default: the one in dist/
#
# No root needed: the kernel is told about ARM programs in a user namespace only
# (Linux 6.7 or later).
set -euo pipefail
cd "$(dirname "$0")/.."
img=${1:-$(ls dist/*-rootfs.squashfs)}
qemu=$(command -v qemu-arm-static) || { echo "needs qemu-arm-static" >&2; exit 2; }
t=$(mktemp -d)
trap 'chmod -R u+rwX "$t"; rm -rf "$t"' EXIT
fail=0
unsquashfs -q -n -no-xattrs -ignore-errors -d "$t/rom" "$img" >/dev/null 2>&1 || true
[ -x "$t/rom/bin/busybox" ] || { echo "cannot unpack $img" >&2; exit 2; }
r=$t/router
cp -a "$t/rom" "$r"
mkdir -p "$r/tmp/sysinfo" "$r/tmp/lock"
echo gxgroup,mt41p >"$r/tmp/sysinfo/board_name"
echo "GX Group MT41P" >"$r/tmp/sysinfo/model"

export magic=':arm:M::\x7fELF\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x28\x00:\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff:'
inside() {
	# shellcheck disable=SC2016
	unshare -rm sh -c 'mount -t binfmt_misc none /proc/sys/fs/binfmt_misc &&
		printf "%s\n" "$magic$2:F" >/proc/sys/fs/binfmt_misc/register &&
		for d in null urandom; do : >"$1/dev/$d" && mount --bind "/dev/$d" "$1/dev/$d" || exit 1; done &&
		mount --rbind /proc "$1/proc" &&
		exec chroot "$1" /bin/sh -c "export PATH=/usr/sbin:/usr/bin:/sbin:/bin; $3"' sh "$r" "$qemu" "$1"
}
inside true || { echo "cannot run ARM programs here: needs Linux 6.7 or later" >&2; exit 2; }

is() { # what, wanted, option
	local v
	v=$(inside "uci -q get $3" || true)
	if [ "$v" = "$2" ]; then echo "ok    $1"; else echo "BAD   $1: $3 is '$v', not '$2'"; fail=1; fi
}

# What the drivers would report. "wifi config" starts from board-base.json each
# time and finds no radio on a PC, so they go in there.
he='"ht": true, "vht": true, "he": true'
cat >"$r/tmp/radios" <<J
{ "phy0": { "path": "a", "info": { "antenna_rx": 3, "antenna_tx": 3, "bands": { "2G": { $he, "max_width": 40, "default_channel": 1 } }, "radios": [] } },
"phy1": { "path": "a+1", "info": { "antenna_rx": 3, "antenna_tx": 3, "bands": { "5G": { $he, "max_width": 160, "default_channel": 36 } }, "radios": [] } } }
J
plug='ucode -e '\''let fs = require("fs"); let p = "/etc/board-base.json"; let b = json(fs.readfile(p)); b.wlan ??= {}; for (let k, v in json(fs.readfile("/tmp/radios"))) b.wlan[k] = v; fs.writefile(p, sprintf("%J", b));'\'
defaults='cd /etc/uci-defaults; for f in *; do ( . ./$f ); done'

inside "/bin/config_generate; $plug; /sbin/wifi config; $defaults" >/dev/null 2>&1 || true
lan=$(sed -n 's/^CONFIG_TARGET_PREINIT_IP="\(.*\)"$/\1/p' device/diffconfig)
is "LAN address" "$lan/24" network.lan.ipaddr
is "the setup page opens" "" cortex.setup.done
is "spanning tree off" 0 network.@device[0].stp
is "DHCP server on" server dhcp.lan.dhcpv4
is "updates from our own repository" dtechterminal/dttos-mt41p cortex-update.settings.repo
is "flow offload" 1 firewall.@defaults[0].flow_offloading
is "hardware NAT" 1 firewall.@defaults[0].flow_offloading_hw
for x in 0 1; do is "WiFi $x is off" 1 wireless.default_radio$x.disabled; done
is "2.4 GHz speaks WiFi 6" HE20 wireless.radio0.htmode
is "5 GHz speaks WiFi 6" HE80 wireless.radio1.htmode

inside "uci set network.lan.ipaddr=192.168.77.1/24; uci set cortex.setup.country=IN; uci commit; $defaults" >/dev/null 2>&1 || true
is "own address kept after an upgrade" 192.168.77.1/24 network.lan.ipaddr
for x in 0 1; do is "the country goes to radio $x" IN wireless.radio$x.country; done

# "Software" in the web UI deletes the option and leaves the marker
inside "uci -q delete firewall.@defaults[0].flow_offloading_hw; uci commit; $defaults" >/dev/null 2>&1 || true
is "hardware NAT stays off when chosen so" "" firewall.@defaults[0].flow_offloading_hw

# The WLAN button, with the parent's script. The default networks are open: nobody has
# given them a password, and this router has no factory record to take one from.
press="ACTION=released SEEN=0 /etc/rc.button/rfkill; ACTION=add /etc/hotplug.d/ieee80211/20-g2425g-wifi"
is "no mark for WiFi on by default" "" system.@system[0].g2425g_wifi
inside "$press; $press" >/dev/null 2>&1 || true
for x in 0 1; do
	is "WLAN button on a new router: open network $x stays off" 1 wireless.default_radio$x.disabled
	is "and is still OpenWrt's own" OpenWrt wireless.default_radio$x.ssid
done
inside "for x in 0 1; do uci set wireless.default_radio\$x.encryption=sae-mixed; uci set wireless.default_radio\$x.key=a-made-up-one; uci -q delete wireless.default_radio\$x.disabled; uci -q delete wireless.radio\$x.disabled; done; uci commit; ACTION=released /etc/rc.button/rfkill" >/dev/null 2>&1 || true
for x in 0 1; do is "WLAN button, WiFi set up: radio $x goes off" 1 wireless.radio$x.disabled; done
inside "ACTION=released /etc/rc.button/rfkill" >/dev/null 2>&1 || true
for x in 0 1; do
	is "pressed again: radio $x comes back" "" wireless.radio$x.disabled
	is "with its password" "sae-mixed" wireless.default_radio$x.encryption
done

[ $fail = 0 ] && echo "All passed."
exit $fail
