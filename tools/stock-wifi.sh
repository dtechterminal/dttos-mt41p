#!/usr/bin/env bash
# The stock firmware without its WiFi driver, and with it again:
#   tools/stock-wifi.sh       says how it stands and what to do next. Only reads.
#                             Fails when the chip may be dead
#   tools/stock-wifi.sh off   from now on stock starts without the driver
#   tools/stock-wifi.sh on [--chip-was-fine]   and with it again
#
# off and on write one variable of U-Boot's environment (extra) and restart the
# router: both need the owner's permission. tools/try-image.sh sets it with every
# image, because stock's driver hangs the router on a WiFi chip that is dead, in
# every start, and only a power cut brings the chip back (notes/way-back.md).
#
# So "on" wants to know that the chip is alive. One of these is enough:
#   - stock's WiFi runs now,
#   - the power was cut just before this start. Then the memory has no kernel log of
#     the start before. After a cut of a second it can still be there. It is gone, too,
#     when somebody has removed the files in /sys/fs/pstore: the tool cannot see that,
#   - --chip-was-fine: you know that neither the router nor the chip has failed since
#     the plug was last pulled. It does not count when the log of the start before says
#     otherwise. That log is all the tool has: every restart writes over it, so it does
#     not know of a freeze with another restart after it.
#
# While the log of a start that failed is in memory, off and on only write the variable
# and leave the restart to you: keep the log first.
#
#   ROUTER   a command that runs its argument on the router over SSH
#            (default backups/router/r)
set -euo pipefail
TOP=$(cd "$(dirname "$0")/.." && pwd)
ROUTER=${ROUTER:-$TOP/backups/router/r}
EXTRA=$(sed -n 's/^EXTRA=//p' "$TOP/tools/try-image.sh")
case $* in '' | off | on | 'on --chip-was-fine') ;; *)
	sed -n '2,/^set /p' "$0" | sed 's/^# \{0,1\}//;$d' >&2; exit 2 ;;
esac
die() { printf 'STOP: %s\n' "$*" >&2; exit 1; }
on() { "$ROUTER" "$1"; }
command -v "$ROUTER" >/dev/null ||
	die "there is no login command $ROUTER, a script of yours that runs its argument on the router over SSH. ROUTER names another one. See \"Install\" in README.md"

facts=$(on '
[ "$(awk '"'"'$5 == "/rom" { print $3 }'"'"' /proc/self/mountinfo)" = "$(cat /sys/class/block/ubiblock0_5/dev)" ] && echo "stock runs"
[ -s /var/run/boot_complete ] && echo "stock has started"
echo "flags=$(fw_printenv -n active_image 2>/dev/null)/$(fw_printenv -n boot_try 2>/dev/null)"
echo "extra=$(fw_printenv -n extra 2>/dev/null)"
grep -qw "'"$EXTRA"'" /proc/cmdline && echo "driver kept out"
[ -z "$(ls /sys/class/ieee80211 2>/dev/null)" ] || echo "WiFi runs"
if [ "$(cat /sys/module/pstore/parameters/backend 2>/dev/null)" != ramoops ] || ! grep -q " /sys/fs/pstore pstore " /proc/mounts; then echo before=unknown
elif [ -z "$(ls /sys/fs/pstore)" ]; then echo before=power
elif grep -qE "indicated firmware crash|WiFi chip is lost|Message [0-9a-f]+ \(seq [0-9]+\) timeout|chip full reset failed|WiFi is off until the router is restarted" /sys/fs/pstore/console-ramoops-0 2>/dev/null; then echo before=chip
elif tail -n 5 /sys/fs/pstore/console-ramoops-0 2>/dev/null | grep -q "reboot: Restarting system"; then echo before=restart
else echo before=broke; fi') ||
	die "the router does not answer over the cable, or refuses the login (is it stock that runs?). After a freeze stock can take some minutes. When five are over: pull the plug, wait half a minute, plug it in again"
is() { grep -qxF -- "$1" <<<"$facts"; }
is 'stock runs' || die "this is not stock from bank 2, and the tool is for nothing else"
is 'stock has started' || die "stock is still starting. Try again in a minute"
! is 'flags=/' || die 'stock cannot read the environment of U-Boot. See "Cannot get UBI information" in notes/way-back.md'
is 'flags=2/-1' || die "the boot flags are $(sed -n 's/^flags=//p' <<<"$facts") and not 2/-1: the next start may not be stock"
now=$(sed -n 's/^extra=//p' <<<"$facts")
[ -z "$now" ] || [ "$now" = "$EXTRA" ] || die "the variable extra holds something else: $now"

pull="pull the plug, wait half a minute, plug it in again"
unless=
keep= # what has to be read before the next restart
record="cat /sys/fs/pstore/console-ramoops-0"
case $(sed -n 's/^before=//p' <<<"$facts") in
power) chip=alive
	echo "The memory has no log of the start before this one. So the power was cut, and that brings the WiFi chip back. It looks the same when somebody has removed the files in /sys/fs/pstore: if nobody pulled the plug, do that first." ;;
restart) chip=unknown
	echo "The start before this one ended by a restart, as it should. How older ones ended is not known: that restart has written over their log, also over that of a freeze." ;;
chip) chip=dead keep=$record
	echo "The WiFi chip failed in the start before this one. It may be dead." ;;
broke) chip=dead keep=$record
	echo "The start before this one did NOT end by a restart. It froze, or the watchdog hit, or the plug was out for a moment only. The WiFi chip may be dead." ;;
*) chip=unknown
	echo "How the start before this one ended is not known: there is no log to look at." ;;
esac
if is 'WiFi runs'; then chip=alive
	echo "Stock runs with its WiFi driver, and the chip answers."
elif is 'driver kept out'; then
	echo "Stock runs without its WiFi driver, as it was told to."
else chip=dead keep="${keep:+$keep; }dmesg"
	echo "Stock was to load its WiFi driver, but there is no WiFi."
fi
if [ -n "$keep" ]; then
	logs=$TOP/backups/logs; [ -d "$logs" ] || logs=~
	printf -v keep "keep the log, the next restart writes over it: %q '%s' >%q" "$ROUTER" "$keep" "$logs/mt41p-$(date +%F-%H%M).txt"
fi
if [ $chip = unknown ]; then
	unless=". Without that only if you know that neither the router nor the chip has failed since the plug was last pulled: tools/stock-wifi.sh on --chip-was-fine"
	[ "${2:-}" != --chip-was-fine ] || chip=alive
fi
echo "Its next start: $([ -n "$now" ] && echo without || echo with) the WiFi driver."

# last_look <active_image/boot_try/extra have to be this> [<what to write before>]
last_look() {
	local last go='(sleep 1; reboot) >/dev/null 2>&1 &'
	if [ -n "$keep" ]; then go=':;'; else echo "Restart. Stock should answer again in about two minutes."; fi
	last=$(on "${2:-:}"'
sync; sleep 2
f=$(fw_printenv -n active_image)/$(fw_printenv -n boot_try)/$(fw_printenv -n extra 2>/dev/null)
echo "$f"
[ "$f" != "'"$1"'" ] || { '"$go"' }') || true
	[ "$last" = "$1" ] || die "NOT restarted. active_image/boot_try/extra are $last and not $1. Look at them before the next restart"
	[ -z "$keep" ] || die "the variable is written, but NOT restarted. First $keep. Then $pull"
}

case ${1:-} in
off)
	if [ -n "$now" ] && is 'driver kept out'; then echo "Nothing to do."; exit; fi
	last_look "2/-1/$EXTRA" "fw_setenv extra $EXTRA"
	;;
on)
	if [ -z "$now" ] && is 'WiFi runs'; then echo "Nothing to do."; exit; fi
	[ $chip = alive ] || die "nothing was changed. On a dead chip stock would hang in every start. First ${keep:+$keep. Then }$pull. Then run this again$unless"
	last_look "2/-1/" "${now:+fw_setenv extra}"
	echo "WiFi should be there then, with its old name and password. If nothing answers after five minutes: $pull."
	;;
*)
	[ -z "$keep" ] || echo "First $keep"
	if [ -z "$now" ] && is 'WiFi runs'; then
		echo "Nothing ${keep:+else }to do."
	elif [ $chip = alive ]; then
		echo "To bring WiFi back: tools/stock-wifi.sh on"
	else
		echo "To bring WiFi back: $pull. Then tools/stock-wifi.sh on$unless"
		[ $chip != dead ] || exit 1
	fi
	;;
esac
