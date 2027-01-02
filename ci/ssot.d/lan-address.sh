#!/bin/sh
# The router's LAN address has one home, CONFIG_TARGET_PREINIT_IP in
# device/diffconfig. Links and ssh commands on the pages are compared with it by
# the parent's ci/ssot.d/child. Here: the rest of the network settings, and that
# only pages name the address, or the one of the stock firmware (192.168.201.1,
# DTTOS had it, too, up to v2027.1.2). Scripts read it. Runs from the top.
bad=0
no() { echo "$*"; bad=1; }
get() { sed -n "s/^CONFIG_TARGET_PREINIT_$1=\"\(.*\)\"\$/\1/p" device/diffconfig; }

ip=$(get IP)
[ -n "$ip" ] || no "device/diffconfig has no CONFIG_TARGET_PREINIT_IP"
[ "$(get BROADCAST)" = "${ip%.*}.255" ] || no "device/diffconfig: the broadcast address is not the one of $ip"
for f in README.md device/release.md; do
	grep -qF "http://$ip" "$f" || no "$f does not say that the router is at http://$ip"
done
p=$(echo "$ip" | sed 's/\./\\./g')
left=$(grep -rnE "(^|[^0-9.])($p|192\.168\.201\.[0-9]+)([^0-9]|\$)" build.sh device tools tests |
	grep -vE '^(device/diffconfig|device/release\.md|tests/lan-address\.sh):')
[ -z "$left" ] || no "the LAN address is in device/diffconfig, read it there:
$left"
exit $bad
