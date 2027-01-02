#!/bin/sh
# 160 MHz on 5 GHz, tried for an hour on a router in use. The plan: notes/wifi-160-test.md.
# Runs on the router, and everything it changes is in RAM: a restart, or the plug, gives
# back the router as it was. It needs in the same folder
#   regulatory.db        the country rules (wireless-regdb, pinned in the parent)
#   cortex-chanai.uc     Channel AI of luci-cortex, and ucode/cortex/... its modules and theirs
#
#   wifi-160-test.sh start       rules and Channel AI from RAM, and the watch
#   wifi-160-test.sh width 160   or 80: 5 GHz restarts on channel 36
#   wifi-160-test.sh look [20]   what 5 GHz does for so many seconds
#   wifi-160-test.sh radar       tells the chip it has heard a radar
#   wifi-160-test.sh stop        everything as before
#
# The watch: 15 minutes without a command, or 90 minutes in all, and it does "stop" by
# itself. When 5 GHz is not back 3 minutes after that, it restarts the router.
R=${W160_ROOT:-}	# of its test
D=$(cd "$(dirname "$0")" && pwd)
RUN=$R/tmp/wifi-160
RADIO=radio1
AP=phy1-ap0
QUIET=${W160_QUIET:-900} ALL=${W160_ALL:-5400} BACK=${W160_BACK:-180} STEP=${W160_STEP:-5}
REBOOT=${W160_REBOOT:-reboot}
[ -z "$R" ] || REBOOT=${W160_REBOOT:-false}

die() { echo "$*" >&2; exit 1; }
up_s() { cut -d. -f1 /proc/uptime; }
log() { logger -t wifi-160 "$*"; echo "$*"; }
chanai() { ucode -S -L "$D/ucode/*.uc" "$D/cortex-chanai.uc" "$@"; }
channel() { iw dev "$AP" info 2>/dev/null | sed -n 's/^[ \t]*channel //p'; }
on() { [ -n "$(channel)" ]; }
# wait_on SECONDS: until 5 GHz sends
wait_on() {
	_t=$(up_s)
	until on; do
		[ $(($(up_s) - _t)) -lt "$1" ] || return 1
		sleep "$STEP"
	done
}
# over FILE WITH: WITH in the place of FILE, until it is taken away
over() { mount -o bind "$2" "$1" && echo "$1" >>"$RUN/mounts"; }
hot() {
	for h in "$R"/sys/class/hwmon/hwmon*; do
		case $(cat "$h/name" 2>/dev/null) in mt79*) cat "$h"/temp*_input ;; esac
	done | sort -n | tail -n 1 | sed 's/...$//'
}

back() {
	# the watch and a person may both ask for it
	mkdir "$RUN/back" 2>/dev/null || return 0
	log "back to the settings before"
	[ ! -s "$RUN/daemon" ] || kill "$(cat "$RUN/daemon")" 2>/dev/null
	rm -f "$R/var/run/cortex-chanai/wifi-trial"
	while read -r m; do umount "$m"; done <"$RUN/mounts"
	iw reg reload
	wifi reload
	"$R/etc/init.d/cortex-chanai" start
	# not at once: it still sends with the old settings for a moment
	sleep "$STEP"
	if wait_on "$BACK"; then log "5 GHz is back: channel $(channel)"; rm -rf "$RUN"; return 0; fi
	log "5 GHz did not come back in $BACK seconds: the router restarts"
	sync
	$REBOOT
}

watch() {
	t0=$(up_s)
	while sleep "$STEP"; do
		[ -d "$RUN" ] && [ ! -d "$RUN/back" ] || exit 0
		now=$(up_s)
		if [ $((now - t0)) -ge "$ALL" ] || [ $((now - $(cat "$RUN/used"))) -ge "$QUIET" ]; then
			log "nobody has asked for anything any more"
			back; exit
		fi
	done
}

cmd=$1
case $cmd in
start | width | look | radar | stop | watch) ;;
*) sed -n '2,/^# itself/s/^# \{0,1\}//p' "$0" >&2; exit 2 ;;
esac
[ "$cmd" = start ] || [ -d "$RUN" ] || die "not started"
[ "$cmd" = watch ] || [ "$cmd" = start ] || up_s >"$RUN/used"

case $cmd in
start)
	[ ! -d "$RUN" ] || die "already started"
	[ "$(uci -q get wireless.$RADIO.band)" = 5g ] || die "$RADIO is not 5 GHz here"
	[ -z "$(uci -q changes)" ] || die "there are settings on the pages that are not applied yet"
	on || die "5 GHz is off"
	[ -s "$D/regulatory.db" ] || die "no regulatory.db beside this script"
	chanai status >/dev/null || die "this Channel AI does not run on this router"
	mkdir "$RUN" && : >"$RUN/mounts" && up_s >"$RUN/used" || die "no room in RAM"
	cp "$R/etc/config/wireless" "$RUN/wireless"
	# the watch first: from here on it brings everything back
	(trap '' HUP; exec sh "$0" watch) </dev/null >/dev/null 2>&1 &
	over "$R/lib/firmware/regulatory.db" "$D/regulatory.db" && over "$R/etc/config/wireless" "$RUN/wireless" || { back; die "not started"; }
	iw reg reload; sleep 2
	iw reg get | grep -q 'DFS-ETSI' || { back; die "the new country rules were not taken"; }
	"$R/etc/init.d/cortex-chanai" stop
	(trap '' HUP; chanai daemon --keeper /bin/true --persist "$RUN/kept") </dev/null 2>&1 | logger -t cortex-chanai &
	sleep "$STEP"
	pgrep -f "$D/cortex-chanai.uc daemon" >"$RUN/daemon" || { back; die "Channel AI does not run"; }
	chanai trial $RADIO 160 | grep -q '"ok": true' || { back; die "the switch for 160 MHz did not work"; }
	log "ready, channel $(channel)"
	;;
width)
	case $2 in 80 | 160) ;; *) die "80 or 160" ;; esac
	mkdir -p "$RUN/next"
	cp "$RUN/wireless" "$RUN/next/wireless"
	uci -c "$RUN/next" set wireless.$RADIO.channel=36
	uci -c "$RUN/next" set wireless.$RADIO.htmode="HE$2"
	uci -c "$RUN/next" commit wireless || die "not set"
	# into the same file: the one that lies over the router's own
	cat "$RUN/next/wireless" >"$RUN/wireless"
	log "5 GHz goes to $2 MHz"
	t=$(up_s)
	wifi reload
	sleep "$STEP"
	wait_on 150 || { log "5 GHz did not start"; back; exit 1; }
	log "5 GHz sends after $(($(up_s) - t)) seconds: channel $(channel)"
	;;
look)
	count() {
		ethtool -S "$AP" | awk '/tx_mpdu_attempts:/ { a = $2 } /tx_mpdu_success:/ { s = $2 } END { printf "%.0f %.0f ", a, s }'
		iw dev "$AP" station dump | awk '/rx bytes:/ { r += $3 } /tx bytes:/ { t += $3 } END { printf "%.0f %.0f\n", t, r }'
	}
	n=${2:-20}
	a=$(count); sleep "$n"; b=$(count)
	echo "$a $b" | awk -v n="$n" '{ f = $5 - $1; printf "down %.0f Mbit/s, up %.0f Mbit/s, repeated %s\n", ($7 - $3) * 8 / n / 1e6, ($8 - $4) * 8 / n / 1e6, (f > 0) ? sprintf("%.1f %%", 100 * (1 - ($6 - $2) / f)) : "-" }'
	echo "chip $(hot) C, channel $(channel)"
	# the devices' rates, without their names
	iw dev "$AP" station dump | sed -n 's/^[ \t]*\(signal\|[rt]x bitrate\):[ \t]*/  \1: /p'
	;;
radar)
	f=$R/sys/kernel/debug/ieee80211/phy1/mt76/radar_trigger
	[ -e "$f" ] || die "this driver cannot do that"
	log "a radar, made up, on channel $(channel)"
	echo 1 >"$f"
	t=$(up_s); sleep "$STEP"
	wait_on 150 || { log "5 GHz is still off"; back; exit 1; }
	log "5 GHz sends $(($(up_s) - t)) seconds after the radar: channel $(channel)"
	;;
stop) back ;;
watch) watch ;;
esac
