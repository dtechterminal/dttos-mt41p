#!/usr/bin/env bash
# An update never moves the LAN address. Only a first install and a factory reset
# give the one of device/diffconfig. Runs every first-start script of the image
# (uci-defaults: also after each update) in its order, on made-up settings. No
# router and no image is needed.
#
#   tests/lan-address.sh [<parent> [<luci-cortex>]]
#
#   <parent>       a checkout of DTTOS-wrt-main (default ./parent): its scripts
#   OWN            an address that somebody chose
#   <luci-cortex>  a checkout of it: its scripts, too. Without one they are left out
#
# What OpenWrt itself does (read in its config_generate): with the settings kept it
# ends before it writes any. With none it gives the LAN 192.168.1.1/24. Needs bwrap.
. "$(dirname "$0")/apart.sh"
set -u
TOP=$(cd "$(dirname "$0")/.." && pwd)
PARENT=$(realpath "${1:-$TOP/parent}") CORTEX=${2:+$(realpath "$2")}
[ -d "$PARENT/configs/files/etc/uci-defaults" ] || { echo "no parent at $PARENT" >&2; exit 2; }
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
IP=$(sed -n 's/^CONFIG_TARGET_PREINIT_IP="\(.*\)"$/\1/p' "$TOP/device/diffconfig")
FAILED=0 OWN=${OWN:-192.168.77.254}
is() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "WRONG $1: '$2', not '$3'"; FAILED=1; fi; }

# --- the image's scripts -------------------------------------------------------
mkdir -p "$T"/{defaults,bin,lib/functions,lib/preinit,etc/config}
cp "$PARENT"/configs/files/etc/uci-defaults/* "$T/defaults/"
grep '^etc/uci-defaults/' "$TOP/device/files.drop" | while read -r f; do rm "$T/defaults/${f##*/}"; done
[ -z "$CORTEX" ] || cp "$CORTEX"/packages/*/root/etc/uci-defaults/* "$T/defaults/"
cp "$TOP"/device/files/etc/uci-defaults/* "$T/defaults/"
echo "pi_ip=\"$IP\"" >"$T/lib/preinit/00_preinit.conf"
echo ':' >"$T/lib/functions.sh"
echo 'get_mac_label() { echo 02:00:00:00:00:01; }' >"$T/lib/functions/system.sh"
# uci over one file with lines "config.section.option=value", a list on one line
cat >"$T/bin/uci" <<'END'
#!/bin/sh
DB=/r/db
while [ "$1" = -q ]; do shift; done
c=$1 k=${2%%=*}
drop() { awk -v k="$k" 'index($0, k "=") != 1 && index($0, k ".") != 1' $DB >$DB.n; cat $DB.n >$DB; }
val() { awk -v k="$k" 'index($0, k "=") == 1 { print substr($0, length(k) + 2); f = 1 } END { exit !f }' $DB; }
case $c in
get) val ;;
show) grep "^$k[.=]" $DB ;;
delete) drop ;;
set) v=${2#*=}; awk -v k="$k" 'index($0, k "=") != 1' $DB >$DB.n; { cat $DB.n; echo "$k=$v"; } >$DB ;;
add_list) old=$(val); v=${2#*=}; awk -v k="$k" 'index($0, k "=") != 1' $DB >$DB.n; { cat $DB.n; echo "$k=${old:+$old }$v"; } >$DB ;;
esac
END
chmod +x "$T/bin/uci"

# start: what the first start of an image does with the settings in $T/db
start() {
	bwrap --unshare-all --die-with-parent --ro-bind /usr /usr --symlink usr/bin /bin --symlink usr/bin /sbin --symlink usr/lib64 /lib64 \
		--bind "$T" /r --bind "$T/lib" /lib --bind "$T/etc" /etc --tmpfs /tmp --proc /proc --dev /dev --setenv PATH /r/bin:/usr/bin \
		sh -c 'for f in /r/defaults/*; do ( . $f ); done' >"$T/out" 2>&1
}
got() { sed -n 's/^network\.lan\.ipaddr=//p' "$T/db"; }
# settings LINE...: a router with these, and what OpenWrt writes with them
settings() {
	: >"$T/etc/config/cortex"
	printf '%s\n' system.@system[0]=system network.lan=interface network.lan.proto=static network.lan.ip6assign=60 network.@device[0]=device wireless.radio0=wifi-device "$@" >"$T/db"
}
MARK=system.@system[0].g2425g_defaults=1

settings network.lan.ipaddr=192.168.1.1/24; start
is "a first install, or a factory reset" "$(got)" "$IP/24"
is "and it is marked as done" "$(grep -cxF "$MARK" "$T/db")" 1
[ -z "$CORTEX" ] || is "and the setup page opens by itself" "$(grep -c '^cortex.setup.done=1' "$T/db")" 0
start; is "the next start" "$(got)" "$IP/24"
for a in $OWN 192.168.201.1 192.168.1.1 10.0.0.1; do
	settings "$MARK" "network.lan.ipaddr=$a/24"; start; start
	is "an update, twice: $a stays" "$(got)" "$a/24"
	settings "$MARK" "network.lan.ipaddr=$a" network.lan.netmask=255.255.255.0; start
	is "an update, written with a netmask: $a stays" "$(got) $(sed -n 's/^network\.lan\.netmask=//p' "$T/db")" "$a 255.255.255.0"
done
for a in $OWN 192.168.201.1; do
	settings "network.lan.ipaddr=$a/24"; start
	is "settings without the mark, as from a backup: $a stays" "$(got)" "$a/24"
done
want=; for f in "$T"/defaults/*; do want+="${f##*/} "; done
echo "      scripts: $want"
[ $FAILED = 0 ] && echo "An update keeps the address."
exit $FAILED
