#!/bin/sh
# The router's part of tools/nat-test.sh, which puts it into the router's /tmp.
#
# Nothing here writes to the flash. A copy of /etc/config in RAM lies over the real
# one ("mount --bind") while the test runs, and has its settings in it. What anybody
# saves meanwhile goes there too and is gone afterwards: some of our own services save
# something when a WAN comes up. "back" takes the copy away. It comes by itself when
# tools/nat-test.sh has not been heard of for 8 minutes, and a restart of the router
# does the same. The test's settings are written to the copy by its own path, never to
# /etc/config: if the copy does not lie there, the real files still stay as they are.
#
# Must stay below the 15 minutes after which the watchdog for the hardware NAT
# (g2425g-ppe-watchdog) takes a provider that is gone for a fault, switches the
# hardware NAT off for good and restarts the router.
ALONE=${NAT_TEST_ALONE:-480}
D=${NAT_TEST_DIR:-/tmp/nat-test}
PPE=${NAT_TEST_PPE:-/sys/kernel/debug/ppe}
SWITCHES=/sys/module/airoha_eth/parameters
DOH=/etc/init.d/https-dns-proxy
# not saved changes stay there, too: /tmp/.uci is the one of the real settings
u() { uci -q -c $D/config -t $D/changes "$@"; }
die() { echo "STOP: $*"; exit 1; }
now() { cut -d. -f1 /proc/uptime; }
# Does the copy lie over /etc/config? The folder $D does not say so: a "back" that died
# after its umount leaves it behind.
mounted() { grep -q '^[^ ]* /etc/config ' /proc/mounts; }
on_the_way() { p=$(cat $D/back 2>/dev/null); [ -n "$p" ] && [ -d "/proc/$p" ]; }

case $1 in
facts)	# what there is, only read
	echo "board=$(cat /tmp/sysinfo/board_name)"
	[ -d /sys/module/airoha_eth ] && echo "driver=yes"
	[ -e $PPE/bind ] && echo "table=yes"
	[ -e $PPE/mtu ] && echo "mtu=yes"
	echo "switch=$(cat $SWITCHES/ppe 2>/dev/null)"
	echo "lan4=$(uci -q get network.lan.ipaddr | cut -d' ' -f1 | cut -d/ -f1)"
	echo "lan=$(uci -q get network.lan.device)"
	for p in lan1 lan2 lan3 lan4; do
		[ "$(cat /sys/class/net/$p/carrier 2>/dev/null)" = 1 ] && echo "cable=$p"
	done
	[ -z "$(uci changes)" ] || echo "unsaved=yes"
	[ -e /tmp/boot-guard.keep ] || ! pgrep -f 'boot-guard run' >/dev/null || echo "trial=yes"
	;;
wan)	# <device> <static|pppoe>: the test's provider becomes the WAN
	now > /tmp/nat-test.heard
	# the end of a "back" that died
	[ ! -d $D ] || mounted || { sh "$0" back >/dev/null; now > /tmp/nat-test.heard; }
	! on_the_way || die "the real settings are on the way back. Once more in half a minute"
	mounted || {
		mkdir -p $D/real && cp -a /etc/config $D/config &&
			cp $D/config/network $D/config/firewall $D/real/ &&
			mount --bind $D/config /etc/config || {
			rm -rf $D
			die "cannot lay a copy over /etc/config"
		}
		ubus call service list '{ "name": "https-dns-proxy" }' | grep -q '"running": true' && : > $D/doh
		# waits outside of this SSH connection
		setsid sh "$0" wait </dev/null >/dev/null 2>&1 &
	}
	cp $D/real/* $D/config/
	lan=$(u get network.lan.device)
	for s in $(u show network | sed -n "s/^network\.\([^.]*\)\.name='$lan'$/\1/p"); do
		u del_list "network.$s.ports=$2"
	done
	u delete network.wan
	u delete network.wan6
	u batch <<-E
		set network.wan=interface
		set network.wan.device='$2'
		set network.wan.proto='$3'
		set network.wan6=interface
		set network.wan6.device='@wan'
		set network.wan6.proto='static'
		set network.wan6.ip6addr='2001:db8:ff::2/64'
		set network.wan6.ip6gw='2001:db8:ff::1'
		set network.nattest=interface
		set network.nattest.device='@lan'
		set network.nattest.proto='static'
		set network.nattest.ip6addr='2001:db8:1::1/128'
		set network.nattest_pc=route6
		set network.nattest_pc.interface='nattest'
		set network.nattest_pc.target='2001:db8:1::10/128'
		set firewall.@defaults[0].flow_offloading='1'
		set firewall.@defaults[0].flow_offloading_hw='1'
	E
	if [ "$3" = pppoe ]; then
		u set network.wan.username=test
		u set network.wan.password=test
		u set network.wan.ipv6=1
	else
		u set network.wan.ipaddr=198.51.100.2/24
		u set network.wan.gateway=198.51.100.1
	fi
	u commit network
	u commit firewall
	/etc/init.d/network reload >/dev/null 2>&1
	n=0
	until [ "$(ifstatus wan | jsonfilter -e '@.up')$(ifstatus wan6 | jsonfilter -e '@.up')" = truetrue ] &&
		ifstatus wan | grep -q "\"device\": \"$2\""; do
		n=$((n + 1))
		[ $n -lt 40 ] || die "the WAN does not come up: $(logread | grep -E 'pppd|netifd: wan' | tail -n 4)"
		sleep 1
	done
	sleep 2		# the firewall follows by itself, too
	/etc/init.d/firewall reload >/dev/null 2>&1
	echo "Fast path:" $(nft list flowtable inet fw4 ft | sed -n 's/^\t*\(devices.*\|flags.*\)/\1/p' | tr -d '";')
	;;
look)	# <seconds> <4|6> <outer tag> <inner tag> <session> <LAN address of the PC>
	now > /tmp/nat-test.heard
	stat() { awk '/^cpu/ { b = $2 + $3 + $4 + $6 + $7 + $8 + $9; print b, b + $5 }' /proc/stat; }
	packets() { n=0; while read -r a _; do n=$((n + 0x$a)); done < /proc/net/softnet_stat; echo $n; }
	table() { grep "orig=.*$far" $PPE/bind 2>/dev/null; }
	far=203.0.113.9
	[ "$3" = 4 ] || far=2001:0db8:00fa:0000:0000:0000:0000:0009
	table > $D/table1
	stat > $D/cpu; p=$(packets)
	sleep "$2"
	stat >> $D/cpu; p=$(($(packets) - p))
	table > $D/table2
	awk '{ b[NR] = $1; t[NR] = $2 }
		END { n = NR / 2; for (i = 1; i <= n; i++) printf "%s%d", i == 1 ? "cpu " : " ",
			(b[n + i] - b[i]) * 100 / (t[n + i] - t[i] + 0.001); print "" }' $D/cpu
	echo "packets $((p / $2))"
	[ -e $PPE/bind ] || { echo "table none"; exit 0; }
	# Every entry has to have the right way out. "used": the hardware has renewed
	# its time stamp meanwhile, so it has sent packets by it.
	awk -v far="$far" -v tags="vlan=$4,$5" -v sid="pppoe=$6" -v pc="$7" -v wan=198.51.100.2 '
	{
		o = nw = e = v = s = stamp = ""
		for (i = 1; i <= NF; i++) {
			if ($i ~ /^orig=/) o = substr($i, 6)
			if ($i ~ /^new=/) nw = substr($i, 5)
			if ($i ~ /^eth=/) e = substr($i, 5)
			if ($i ~ /^vlan=/) v = $i
			if ($i ~ /^pppoe=/) s = $i
			if ($i ~ /^ib1=/) stamp = $i
		}
		if (FILENAME ~ /table1$/) { old[$1 o] = stamp; next }
		split(o, at, "->"); split(nw, to, "->"); split(e, m, "->")
		up = index(at[2], far ":") == 1
		if (up) {
			ok = v == tags && s == sid && m[2] == "02:00:5e:10:00:02"
			if (nw != "") ok = ok && index(to[1], wan ":") == 1 && to[2] == at[2]
		} else {
			ok = v == "vlan=0,0" && s == "pppoe=0" && m[2] == "02:00:5e:10:00:01"
			if (nw != "") ok = ok && index(to[2], pc ":") == 1 && to[1] == at[1]
		}
		n[up, ok]++
		used[up] += (($1 o) in old) && old[$1 o] != stamp
		if (!ok) print "wrong " $0
	}
	END {
		for (up = 1; up >= 0; up--)
			printf "table %s right=%d wrong=%d used=%d\n", up ? "up" : "down",
				n[up, 1], n[up, 0], used[up]
	}' $D/table1 $D/table2
	;;
set)	# <switch of the driver> <Y|N>
	now > /tmp/nat-test.heard
	[ -d $D ] || die "only after wan"
	[ "$2$3" != ppeN ] || echo yes > $D/soft
	echo "$3" > $SWITCHES/"$2" || die "the driver has no switch $2"
	;;
mtu)	# <number> <bytes>, or "all" as they were
	now > /tmp/nat-test.heard
	[ -d $D ] || die "only after wan"
	# without the line "drop", which is only to be read
	[ -e $D/mtu ] || grep '^[0-9]' $PPE/mtu > $D/mtu
	if [ "$2" = all ]; then
		while read -r l; do echo "$l" > $PPE/mtu; done < $D/mtu
	else
		echo "$2 $3" > $PPE/mtu || die "the driver does not take that"
	fi
	;;
mtus)	cat $PPE/mtu ;;
wait)
	while sleep 10; [ -d $D ]; do
		[ $(($(now) - $(cat /tmp/nat-test.heard))) -ge $ALONE ] || continue
		logger -t nat-test "nothing heard for $ALONE seconds, the real settings come back"
		sh "$0" back
		# did not work: once more after the same time
		[ ! -d $D ] || now > /tmp/nat-test.heard
	done
	;;
back)
	[ -d $D ] || { echo "nothing to put back"; exit 0; }
	# not two at once, but again when the first one has died with its connection
	! on_the_way || { echo "the real settings are on the way already"; exit 0; }
	echo $$ > $D/back
	[ ! -e $D/mtu ] || while read -r l; do echo "$l" > $PPE/mtu; done < $D/mtu
	[ ! -e $SWITCHES/ppe_pppoe_udp ] || echo N > $SWITCHES/ppe_pppoe_udp
	# the service knows if the hardware NAT is to be on
	[ -z "$(cat $D/soft 2>/dev/null)" ] || echo Y > $SWITCHES/ppe
	# not when an earlier "back" has died after its umount: the rest is left to do then
	if mounted; then
		# The real settings first in the copy, until all services have heard of it: the
		# one for encrypted DNS saves something for every WAN that comes or goes.
		cp $D/real/* $D/config/
		/etc/init.d/network reload >/dev/null 2>&1
		sleep 3
		/etc/init.d/firewall reload >/dev/null 2>&1
		sleep 12
		[ -e $D/doh ] || [ ! -x $DOH ] || $DOH stop >/dev/null 2>&1
		umount /etc/config || umount -l /etc/config ||
			die "cannot take the copy off /etc/config. A restart of the router does it"
	fi
	/etc/init.d/dnsmasq restart >/dev/null 2>&1
	# it waits for a WAN again, as after a start
	[ -e $D/doh ] || [ ! -x $DOH ] || $DOH boot >/dev/null 2>&1
	rm -rf $D /tmp/nat-test.heard
	echo "the real settings are back"
	;;
esac
exit 0
