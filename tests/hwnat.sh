#!/usr/bin/env bash
# The switch of the hardware NAT on the PC, with made-up files: does a hang or
# crash with it on end with it off?
#   tests/hwnat.sh [<shell>...]    default: sh
set -u
cd "$(dirname "$0")/.."
SHELL_CMD=("${@:-sh}")
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
BAD=0
is() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "BAD   $1: '$3', wanted '$2'"; BAD=1; fi; }

cat >"$T/run" <<'EOF'
procd_open_instance() { :; }
procd_close_instance() { :; }
procd_set_param() { echo "$*" >>"$HWNAT_ROOT/service"; }
logger() { :; }
sync() { :; }
stop() { stop_service; }
uci() { cat "$HWNAT_ROOT/sqm"; }
. device/files/etc/init.d/mt41p-hwnat
"$1"
EOF

ppe=$T/sys/module/airoha_eth/parameters/ppe
state=$T/etc/econet-ppe
backend=$T/sys/module/pstore/parameters/backend
run() { HWNAT_ROOT=$T "${SHELL_CMD[@]}" "$T/run" "$1"; }

# a start of the router: new RAM, the flash stays; "log" when the old kernel's
# log is still there, "nolog" after a power cut
router_start() {
	rm -rf "$T/var" "$T/sys" "$T/service"
	mkdir -p "$T/var/run" "$T/sys/fs/pstore" "${ppe%/*}" "$T/proc" "${backend%/*}"
	echo ramoops >"$backend"
	echo "pstore /sys/fs/pstore pstore rw 0 0" >"$T/proc/mounts"
	[ "$1" = nolog ] || : >"$T/sys/fs/pstore/console-ramoops-0"
	echo N >"$ppe"
	run start_service
}
# a new router with this in the switch file
fresh() {
	rm -rf "$T/etc"
	mkdir -p "$T/etc"
	echo "$1" >"$state"
	: >"$T/sqm"
	router_start nolog
}
got() { echo "$(cat "$ppe") $(cat "$state")"; }

is "the image has it on" on "$(cat device/files/etc/econet-ppe)"
fresh off
is "off" "N off" "$(got)"
is "off: no watchdog" "" "$(cat "$T/service" 2>/dev/null)"
fresh on
is "on" "Y on" "$(got)"
is "on: the watchdog looks at our driver" 1 "$(grep -c 'PPE_MODULE=/sys/module/airoha_eth' "$T/service")"

run stop
is "stopped by hand: hardware NAT stops too" "N on" "$(got)"
run start_service
is "started again: it comes back" "Y on" "$(got)"

run shutdown
router_start log
is "restarted: still on" "Y on" "$(got)"
run start_service
is "service started again: still on" "Y on" "$(got)"
router_start log
is "hang: off" "N off" "$(got)"
is "hang: the web page can say why" 1 "$(grep -c 'PPE disabled' "$T/etc/econet-ppe-recovery.log")"
router_start log
is "hang: stays off" "N off" "$(got)"
echo on >"$state"
router_start log
is "switched on again by hand" "Y on" "$(got)"

fresh on
router_start nolog
is "one power cut: still on" "Y on" "$(got)"
router_start nolog
is "two power cuts: still on" "Y on" "$(got)"
router_start nolog
is "three power cuts in a row: off" "N off" "$(got)"

for damaged in "" "x y" 08 "2x"; do
	fresh on
	echo "$damaged" >"$state.cuts"
	router_start nolog
	is "power cut with '$damaged' as the count: still on" "Y on 1" "$(got) $(cat "$state.cuts")"
done
router_start nolog
router_start nolog
is "and two more: off" "N off" "$(got)"

fresh on
echo x >"$state.outage"
run shutdown
router_start log
is "the watchdog's restart: still on, its mark stays" "Y on x" "$(got) $(cat "$state.outage" 2>/dev/null)"
router_start log
is "then a hang: off, the mark is gone" "N off " "$(got) $(cat "$state.outage" 2>/dev/null)"
fresh on
echo x >"$state.outage"
echo off >"$state"
run shutdown
router_start log
is "switched off by hand: the mark is gone" "N off " "$(got) $(cat "$state.outage" 2>/dev/null)"

fresh on
: >"$T/proc/mounts"
rm "$T/var/run/mt41p-hwnat"
run start_service
is "nobody knows what happened: off" "N off" "$(got)"

# pstore is mounted and empty, but no driver would ever put a log there. The
# kernel then says "(null)", without pstore there is no such file.
for driver in "(null)" none; do
	fresh on
	rm "$T/var/run/mt41p-hwnat"
	echo "$driver" >"$backend"
	[ "$driver" != none ] || rm "$backend"
	run start_service
	is "no driver for the crash log ($driver): off" "N off" "$(got)"
done

fresh on
echo "sqm.eth1.enabled='1'" >"$T/sqm"
run start_service
is "SQM switched on: hardware NAT stops" "N on" "$(got)"
echo "sqm.eth1.enabled='0'" >"$T/sqm"
run start_service
is "SQM switched off: it comes back" "Y on" "$(got)"

fresh on
rm -r "$T/sys/module"
run start_service
is "no driver: nothing happens" 0 $?
run stop
is "no driver: nothing to stop" 0 $?

exit $BAD
