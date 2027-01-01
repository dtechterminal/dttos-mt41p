#!/usr/bin/env bash
# The two switches of the WED on the PC, with made-up files: are both on in the
# image, do they come back off after a hang, and is WiFi left alone?
#   tests/wed.sh [<shell>...]    default: sh
. "$(dirname "$0")/apart.sh"
set -u
cd "$(dirname "$0")/.."
SHELL_CMD=("${@:-sh}")
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
BAD=0
is() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "BAD   $1: '$3', wanted '$2'"; BAD=1; fi; }

cat >"$T/run" <<'EOF'
sync() { echo sync >>"$WED_ROOT/order"; }
modprobe() {
	echo "modprobe $1" $(ls "$WED_ROOT/etc") >>"$WED_ROOT/order"
	[ -e "$WED_ROOT/no-driver" ] || {
		mkdir -p "$WED_ROOT/sys/module/airoha_wed/parameters"
		cat "$WED_ROOT/driver-says" 2>/dev/null >"$WED_ROOT/sys/module/airoha_wed/parameters/chip_lost" ||
			echo N >"$WED_ROOT/sys/module/airoha_wed/parameters/chip_lost"
	}
}
mount() {
	[ ! -e "$WED_ROOT/no-pstore" ] || return 1
	[ "$1 $2 $3 $4" = "-t pstore pstore $WED_ROOT/sys/fs/pstore" ] || return 1
	[ ! -e "$WED_ROOT/kernel-log" ] || : >"$4/console-ramoops-0"
}
umount() { rm -f "$1"/*; echo umount >>"$WED_ROOT/order"; }
sleep() { [ -e "$WED_ROOT/long-run" ]; }
boot-guard() { [ "$1" = settled ] && [ -e "$WED_ROOT/settled" ]; }
reboot() { echo reboot >>"$WED_ROOT/order"; }
. device/files/etc/init.d/mt41p-wed
"$1"
r=$?
wait
exit $r
EOF

wed=$T/etc/mt41p-wed flows=$T/etc/mt41p-wed-flows conf=$T/etc/modules.conf
switch=$T/sys/module/airoha_eth/parameters/ppe_wifi
backend=$T/sys/module/pstore/parameters/backend
run() { WED_ROOT=$T "${SHELL_CMD[@]}" "$T/run" "$1"; }

# a start of the router: new RAM, the flash stays; "log" when the old kernel's
# log is still there, "nolog" after a power cut
router_start() {
	rm -rf "$T/var" "$T/sys" "$T/order" "$T/dev" "$T/kernel-log"
	mkdir -p "$T/dev" "$T/sys/fs/pstore" "${switch%/*}" "${backend%/*}"
	[ -e "$T/no-backend" ] || echo ramoops >"$backend"
	[ "$1" = nolog ] || : >"$T/kernel-log"
	echo N >"$switch"
	run boot
}
# a new router with this in the two switch files, "-" for no file
fresh() {
	rm -rf "$T/etc" "$T/no-driver" "$T/no-pstore" "$T/no-backend" "$T/long-run" "$T/driver-says"
	mkdir -p "$T/etc"
	printf '# a comment\n' >"$conf"
	[ "$1" = - ] || echo "$1" >"$wed"
	[ "$2" = - ] || echo "$2" >"$flows"
	router_start nolog
}
# the driver, the parameter of mt7915e, the hardware NAT to WiFi
got() {
	local d=-- p=-- f
	[ ! -d "$T/sys/module/airoha_wed" ] || d=driver
	! grep -q '^options mt7915e wed_enable=1$' "$conf" || p=wifi
	f=$(cat "$switch")
	echo "$d $p $f"
}
files() { echo "$(cat "$wed" 2>/dev/null) $(cat "$flows" 2>/dev/null)"; }

is "the image has both on" "on on" "$(cat device/files/etc/mt41p-wed) $(cat device/files/etc/mt41p-wed-flows)"
is "an upgrade keeps both, and no mark of a run" "/etc/mt41p-wed /etc/mt41p-wed-flows /etc/mt41p-wed-restart /etc/mt41p-wed.log" \
	"$(grep -v '^#' device/files/lib/upgrade/keep.d/mt41p-wed | xargs)"
is "it runs before WiFi is loaded" "START=09" "$(grep '^START=' device/files/etc/init.d/mt41p-wed)"
fresh - -
is "no files: nothing" "-- -- N" "$(got)"
is "no files: nothing is written" "modules.conf" "$(ls "$T/etc")"
fresh off on
is "flows without the WED: nothing" "-- -- N" "$(got)"
fresh "on please" -
is "something else in the file: nothing" "-- -- N" "$(got)"
fresh on -
is "WED only" "driver wifi N" "$(got)"
is "the mark is in flash before the driver starts" "sync modprobe airoha-wed modules.conf mt41p-wed mt41p-wed.running" "$(head -2 "$T/order" | tr '\n' ' ' | sed 's/ $//')"
is "the comment stays" "# a comment" "$(head -1 "$conf")"
fresh on on
is "both" "driver wifi Y" "$(got)"

echo off >"$flows"
run start
is "flows off by hand: at once" "driver wifi N" "$(got)"
echo on >"$flows"
run start
is "flows on by hand: at once" "driver wifi Y" "$(got)"
run stop
is "stopped by hand: flows stop, WiFi goes on" "driver wifi N" "$(got)"

fresh off on
echo on >"$wed"
run start
is "WED on by hand: not before the next restart" "-- -- N" "$(got)"
router_start log
is "and then it is on" "driver wifi Y" "$(got)"

run shutdown
router_start log
is "restarted: still on" "driver wifi Y" "$(got)"
is "only one line for mt7915e" 1 "$(grep -c mt7915e "$conf")"
is "mt41p-hwnat asks for itself" no "$([ -e "$T/var/run/mt41p-hwnat" ] && echo yes || echo no)"
router_start log
is "hang: both off" "-- -- N off off" "$(got) $(files)"
is "hang: there is a line about it" "1 1" "$(grep -c 'WED switched off' "$T/etc/mt41p-wed.log") $(grep -c 'WED is off' "$T/dev/kmsg")"
is "hang: the old kernel's log is left for /etc/init.d/boot" 1 "$(grep -c umount "$T/order")"
is "hang: the NAT for the cables is not blamed" yes "$([ -e "$T/var/run/mt41p-hwnat" ] && echo yes || echo no)"
router_start log
is "hang: stays off" "-- -- N off off" "$(got) $(files)"
is "the next hang is for mt41p-hwnat" no "$([ -e "$T/var/run/mt41p-hwnat" ] && echo yes || echo no)"
echo on >"$wed"
router_start log
is "switched on again by hand" "driver wifi N" "$(got)"
echo off >"$wed"
run shutdown
router_start log
is "switched off by hand" "-- -- N" "$(got)"
is "switched off: no mark, no parameter" "# a comment" "$(cat "$conf" "$wed.running" 2>/dev/null)"

fresh on on
router_start nolog
is "one power cut: still on" "driver wifi Y" "$(got)"
router_start nolog
is "two power cuts: still on" "driver wifi Y" "$(got)"
router_start nolog
is "three power cuts in a row: off" "-- -- N off off" "$(got) $(files)"
fresh on on
: >"$T/long-run"
for i in 1 2 3 4; do router_start nolog; done
is "four power cuts, each after a long run: still on" "driver wifi Y" "$(got)"
for damaged in "" "x y" 08 "2x"; do
	fresh on on
	echo "$damaged" >"$wed.cuts"
	router_start nolog
	is "power cut with '$damaged' as the count: still on" "driver wifi Y 1" "$(got) $(cat "$wed.cuts")"
done

fresh on on
: >"$T/no-pstore"
router_start nolog
is "nobody knows what happened: off" "-- -- N off off" "$(got) $(files)"
fresh on on
: >"$T/no-backend"
router_start nolog
is "no driver for the crash log: not taken for a power cut" "-- -- N off off" "$(got) $(files)"

# the WiFi chip is lost in such a run
is "the service knows the event" "chip_lost" "$(sed -n 's/^EXTRA_COMMANDS=//p' device/files/etc/init.d/mt41p-wed)"
# event <ACTION> <MT7915_CHIP>: as procd calls it, the environment is the event
event() {
	rm -f "$T/event"
	ACTION=$1 MT7915_CHIP=$2 WED_ROOT=$T "${SHELL_CMD[@]}" -c '. device/files/etc/hotplug.d/pci/50-mt41p-wed'
	cat "$T/event" 2>/dev/null
}
fresh on on
mkdir -p "$T/etc/init.d"
printf '#!/bin/sh\necho "$@" >%s/event\n' "$T" >"$T/etc/init.d/mt41p-wed"
chmod +x "$T/etc/init.d/mt41p-wed"
is "the event leads to the service" "chip_lost" "$(event change lost)"
is "other events do not" "" "$(event add ""; event change ""; event remove lost)"
# lost <seconds since the start>, with what is there already
lost() {
	mkdir -p "$T/proc"
	echo "$1.50 1.00" >"$T/proc/uptime"
	: >"$T/order"
	run chip_lost
}
restarted() { grep -c reboot "$T/order"; }
fresh on on
lost 90000
is "chip lost: WED off for the next start, flows off now" "driver -- N off off" "$(got) $(files)"
is "chip lost: there is a line about it" "1 1" "$(grep -c 'WED switched off: the WiFi chip' "$T/etc/mt41p-wed.log") $(grep -c 'WED is off' "$T/dev/kmsg")"
is "chip lost: no restart by itself" 0 "$(restarted)"
router_start log
is "chip lost: the next start is without, and nobody is blamed" "-- -- N off off 1" "$(got) $(files) $(grep -c . "$T/etc/mt41p-wed.log")"
for case in "on settled 3600 1" "on settled 3599 0" "on - 90000 0" "off settled 90000 0" "- settled 90000 0"; do
	set -- $case
	fresh on on
	rm -f "$T/settled"
	[ "$1" = - ] || echo "$1" >"$wed-restart"
	[ "$2" = - ] || : >"$T/settled"
	lost "$3"
	is "restart by itself ($1), $2, after $3 s" "$4 -- off off" "$(restarted) $(got | cut -d' ' -f2) $(files)"
done
rm -f "$T/settled"

# The event did not get here, but the WED driver knows. A chip that is lost at every
# start would leave the router without WiFi for ever.
driver=$T/sys/module/airoha_wed/parameters/chip_lost
fresh on on
echo Y >"$driver"
run shutdown
is "event missed: WED off at the shutdown, flows off" "driver -- N off off" "$(got) $(files)"
is "event missed: there is a line about it" 1 "$(grep -c 'WED switched off: the WiFi chip' "$T/etc/mt41p-wed.log")"
router_start log
is "event missed: the next start is without" "-- -- N off off 1" "$(got) $(files) $(grep -c . "$T/etc/mt41p-wed.log")"
fresh on on
echo Y >"$T/driver-says"
router_start nolog
is "event missed: not before ten minutes" "driver wifi Y on on" "$(got) $(files)"
fresh on on
echo Y >"$T/driver-says"
: >"$T/long-run"
router_start nolog
is "event missed: WED off after ten minutes, for those who only pull the plug" "driver -- N off off" "$(got) $(files)"
router_start nolog
is "event missed: the next start is without, also after a power cut" "-- -- N off off" "$(got) $(files)"
fresh on on
echo Y >"$driver"
lost 100
echo on >"$wed"
run shutdown
is "event heard, and switched on again by hand: stays on" "on off 1" "$(files) $(grep -c . "$T/etc/mt41p-wed.log")"
fresh on on
: >"$T/long-run"
router_start nolog
run shutdown
is "no chip lost: stays on" "on on no" "$(files) $([ -e "$T/etc/mt41p-wed.log" ] && echo yes || echo no)"

fresh on on
run shutdown
: >"$T/no-driver"
router_start log
is "no driver: WiFi without the parameter" "-- -- N on on" "$(got) $(files)"
is "no driver: there is a line about it" 1 "$(grep -c 'no driver' "$T/dev/kmsg")"
is "no driver: no mark" "" "$(cat "$wed.running" 2>&1 | grep -v 'No such\|can.t open')"

fresh on on
rm -r "$T/sys/module/airoha_eth"
run start
is "a kernel without the second switch: nothing happens" 0 $?
printf 'options other x=1' >"$conf"
run boot
is "a file that ends in the middle of a line" "options other x=1 options mt7915e wed_enable=1" "$(tr '\n' ' ' <"$conf" | sed 's/ $//')"

exit $BAD
