#!/usr/bin/env bash
# tools/wifi-160-test.sh against a made-up router: that it gives everything back,
# by itself too, and that it restarts a router whose 5 GHz stays away.
#   tests/wifi-160.sh [<shell>...]     default: busybox sh, else sh
. "$(dirname "$0")/apart.sh"
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
if [ $# -gt 0 ]; then SH=("$@"); elif command -v busybox >/dev/null; then SH=(busybox sh); else SH=(sh); fi
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
trap 'exit 143' HUP INT TERM
FAILED=0
want() { if eval "$2"; then echo "ok    $1"; else echo "WRONG $1"; FAILED=1; fi; }
fake() { { echo '#!/bin/sh'; echo "T=$T R=$T/r"; cat; } >"$T/bin/$1"; chmod +x "$T/bin/$1"; }
mkdir -p "$T/bin" "$T/tool"
cp "$HERE/../tools/wifi-160-test.sh" "$T/tool/"; echo rules >"$T/tool/regulatory.db"; : >"$T/tool/cortex-chanai.uc"

fake logger <<<'[ $# -gt 2 ] && { shift 2; echo "$*"; } >>$T/log || cat >/dev/null'
# a bind mount: the file is put aside, and comes back
fake mount <<<'echo "over $4" >>$T/did; cp $4 $4.aside; rm $4; ln -s $3 $4'
fake umount <<<'echo "away $1" >>$T/did; rm $1; mv $1.aside $1'
fake iw <<'END'
case "$*" in
"reg reload") cat $R/lib/firmware/regulatory.db >$T/rules ;;
"reg get") grep -q rules $T/rules && echo "country IN: DFS-ETSI" || echo "country IN: DFS-UNSET" ;;
*info) [ -e $T/dead ] || echo "	channel 36 ($(sed -n 's/.*htmode=HE//p' $T/sends) MHz)" ;;
esac
END
# 5 GHz starts with what stands in the file now
fake wifi <<<'echo "wifi $1" >>$T/did; grep htmode $R/etc/config/wireless >$T/sends; [ ! -e $T/dies ] || touch $T/dead'
fake uci <<'END'
[ "$1" != -q ] || shift
case "$1 $2" in
"get wireless.radio1.band") echo 5g ;;
"changes ") cat $T/changes 2>/dev/null ;;
"-c "*) [ "$3" != set ] || case $4 in *htmode=*) sed -i "s/^htmode=.*/${4#wireless.radio1.}/" $2/wireless ;; esac ;;
esac
END
fake ucode <<'END'
case "$*" in
*daemon*) exec sleep 300 ;;
*trial*) echo '{ "ok": true }' ;;
esac
END
fake pgrep <<<'echo 999999'
fake ethtool <<<'n=$(cat $T/n 2>/dev/null || echo 0); echo $((n + 1)) >$T/n; echo "tx_mpdu_attempts: $((n * 1000))"; echo "tx_mpdu_success: $((n * 750))"'
fake restart <<<'echo restart >>$T/did'

new() {
	rm -rf "$T/r" "$T"/{did,log,dead,dies,changes,rules,sends}
	mkdir -p "$T/r"/{tmp,etc/config,etc/init.d,lib/firmware,var/run/cortex-chanai,sys/class/hwmon/hwmon0,sys/kernel/debug/ieee80211/phy1/mt76}
	printf 'channel=36\nhtmode=HE80\n' >"$T/r/etc/config/wireless"; cp "$T/r/etc/config/wireless" "$T/sends"
	echo old >"$T/r/lib/firmware/regulatory.db"; echo old >"$T/rules"; : >"$T/did"
	printf '#!/bin/sh\necho "chanai $1" >>%s/did\n' "$T" >"$T/r/etc/init.d/cortex-chanai"; chmod +x "$T/r/etc/init.d/cortex-chanai"
	echo mt7915_phy1 >"$T/r/sys/class/hwmon/hwmon0/name"; echo 77000 >"$T/r/sys/class/hwmon/hwmon0/temp1_input"
	: >"$T/r/sys/kernel/debug/ieee80211/phy1/mt76/radar_trigger"
}
run() { env PATH="$T/bin:$PATH" W160_ROOT="$T/r" W160_STEP=1 W160_BACK=2 W160_REBOOT="$T/bin/restart" W160_QUIET="${QUIET:-60}" W160_ALL="${ALL:-60}" "${SH[@]}" "$T/tool/wifi-160-test.sh" "$@"; }
as_before() { [ "$(cat "$T/r/etc/config/wireless")" = "$(printf 'channel=36\nhtmode=HE80')" ] && [ ! -L "$T/r/etc/config/wireless" ] && [ "$(cat "$T/r/lib/firmware/regulatory.db" "$T/rules")" = "$(printf 'old\nold')" ] && [ ! -e "$T/r/tmp/wifi-160" ] && [ "$(tail -n 1 "$T/did")" = "chanai start" ] && grep -q HE80 "$T/sends"; }

new; run start >/dev/null
want "start: the new rules" 'grep -q rules "$T/rules"'
want "the settings on the flash are not touched" 'grep -q HE80 "$T/r/etc/config/wireless.aside"'
run width 160 >"$T/out"; want "160 MHz: 5 GHz sends with it" 'grep -q HE160 "$T/sends" && grep -q "channel 36 (160 MHz)" "$T/out"'
run look 1 >"$T/out"; want "what it does: repeated frames and the heat" 'grep -q "repeated 25.0 %" "$T/out" && grep -q "chip 77 C" "$T/out"'
run radar >/dev/null; want "a radar, made up" '[ "$(cat "$T/r/sys/kernel/debug/ieee80211/phy1/mt76/radar_trigger")" = 1 ]'
run stop >/dev/null; want "stop: everything as before" as_before
want "and no restart" '! grep -q restart "$T/did"'

new; QUIET=5 run start >/dev/null; QUIET=5 run width 160 >/dev/null; sleep 9
want "nobody asks any more: everything as before, by itself" as_before
new; ALL=2 run start >/dev/null; for _ in 1 2 3 4 5; do run look 1 >/dev/null 2>&1; done; sleep 2
want "the longest time has passed: the same, whoever still asks" as_before
new; run start >/dev/null; touch "$T/dies"; run width 160 >/dev/null 2>&1 & p=$!
sleep 1; for _ in $(seq 20); do [ -e "$T/dead" ] && break; sleep .2; done; kill $p 2>/dev/null; wait $p 2>/dev/null; run stop >/dev/null 2>&1
want "5 GHz stays away: the router restarts" 'grep -q restart "$T/did"'
new; echo x >"$T/changes"; run start 2>/dev/null; want "settings not applied yet: it does not start" '[ ! -e "$T/r/tmp/wifi-160" ] && [ ! -s "$T/did" ]'
new; : >"$T/tool/regulatory.db"; run start 2>/dev/null; want "no rules beside it: it does not start" '[ ! -s "$T/did" ]'
echo wrong >"$T/tool/regulatory.db"; run start >/dev/null 2>&1; want "rules without radar for India: back at once" as_before
[ $FAILED = 0 ] && echo "The test of 160 MHz gives everything back."
exit $FAILED
