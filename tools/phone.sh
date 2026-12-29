#!/bin/sh
# GX Group MT41P: first tests of the phone socket. Runs on the router under
# DTTOS, by hand, from the directory tools/phone/build.sh made. See
# notes/phone.md first.
#
#   phone.sh check
#   phone.sh <step> <the words it asks for>
#   phone.sh stop
#
# Steps, in this order, each only after the one before has passed since the
# router started:
#   identity   the pins and the clock on, and the line chip says what it is
#   firmware   the chip gets its firmware (in its RAM)
#   start      the firmware starts, the line stays off
#   calibrate  HIGH VOLTAGE: the chip gets the settings of its DC/DC converter,
#              which starts, and measures itself
#   feed       HIGH VOLTAGE: voltage on the socket, for a minute
#   sound      the same for some seconds, and the chip hands back digitally what
#              it gets: does the sound get through? (hook does not wait for it)
#   hook       feed with a phone: lift the handset and put it back
#   ring       HIGH VOLTAGE: the phone rings, 15 seconds at most
#
# A step loads one module after the other and checks after every single one
# that the laser is held off and that nothing unexpected happened, and takes
# everything away again at its end, at the first surprise and on Ctrl-C. It
# writes to no pin itself, never restarts the router, and nothing of it stays
# after a restart. Only the pins (GPIO 14 and 24 to 27) stay with the phone's
# block until then. What it says is in /tmp/phone.log too.
#
# If the router freezes, that file is gone. So each look and each change is named
# in the kernel's log first, which survives in RAM until the power is cut:
#   grep phone: /sys/fs/pstore/console-ramoops-0 | tail
# in the next start says what it was at.
#
# After a step with a voltage it says "the line is off" only when the chip itself
# has reported that. Else: "THERE MAY BE VOLTAGE ON THE PHONE SOCKET", exit status 3,
# and no step starts any more. Pull the plug: a restart only makes this script forget
# it, nobody knows whether it takes the voltage away.
#
# Exit status: 0 passed, 1 stopped, 2 nothing done, 3 pull the power plug.

UNPLUGGED=--fibre-and-phone-unplugged
PLUGGED=--fibre-unplugged-phone-plugged-in
VOLTAGE=--high-voltage
STEPS="identity firmware start calibrate feed sound hook ring"
R=${PHONE_ROOT:-}			# for tests/phone.sh
DIR=$(cd "$(dirname "$0")" && pwd)
HELP=$R/sys/kernel/debug/mt41p-phone
KMSG=$R/dev/kmsg
S=$R/tmp/phone				# what this script remembers
LOG=$R/tmp/phone.log
VOLT=$S/voltage				# there while a voltage can be on the line
OFF="DXS line: off, the chip has confirmed it"	# en75xx-slic-dxs, on the way down
LINE=$R/dev/en75xx-fxs0
FWPATH=$R/sys/module/firmware_class/parameters/path
# ours, in the order in which they go out
MODULES="en75xx_slic_dxs drv_tapi_dxs en75xx_isi_spi en75xx_voice en75xx_pcm en75xx_lec mt41p_phone"
loaded=					# set once a module of ours is in
ending=					# set once the way down has begun
down=					# and once it has come to its end
regs= start= tool= fwpath= pins=
pcm= chip=				# more parameters of these two modules

# A lost connection must not end the script with everything switched on: the
# next line it cannot write is a reason to stop.
trap '' PIPE TSTP
out() {
	echo "$*" 2>/dev/null >> "$LOG" || [ -n "$ending" ] || fail "/tmp is full: $LOG cannot be written"
	echo "$*" 2>/dev/null || [ -n "$ending" ] || fail "nobody reads this any more"
}
say() { out "$(date +%T) $*"; }
mark() { echo "phone: $*" 2>/dev/null >> "$KMSG" || true; }
doing() { mark "$*"; say "$*"; }

going_down() { # nothing may interrupt the script from here on
	trap '' INT TERM HUP QUIT
	ending=1
}

# Can there be a voltage on the socket? Only the chip's own word that the line is
# off counts, which its driver passes on. What it said last, since it was loaded
# last, is in the kernel's log. If nothing is there: did a step switch it on?
line=					# what is known when there is none
voltage() {
	line=
	case $(dmesg | awk '/phone: load en75xx-slic-dxs/ { s = "nothing" } /DXS line: / { s = $0 } END { print s }') in
	*"$OFF"*) line=", the chip has confirmed that the line is off" ;;
	nothing) line=", no voltage was switched on" ;;
	"") [ -e "$VOLT" ]; return ;;
	*) return 0 ;;
	esac
	rm -f "$VOLT"
	return 1
}

voltage_alarm() { # why
	mark "THERE MAY BE VOLTAGE ON THE PHONE SOCKET, pull the power plug: $*"
	out ""
	out "!!!  THERE MAY BE VOLTAGE ON THE PHONE SOCKET, pull the power plug now.  $*"
	out "!!!  Do not touch the socket, its wires or a phone in it. Plug nothing in. A restart"
	out "!!!  is not enough: nobody knows whether it takes the voltage away."
}

danger() {
	going_down
	mark "PULL THE POWER: $*"
	out ""
	out "!!!  PULL THE POWER PLUG NOW.  $*"
	out "!!!  The fibre's laser may no longer be held off. Do not restart, do not look into"
	out "!!!  the fibre socket. The router starts the stock firmware when the power is back."
	! voltage || voltage_alarm "It was not switched off."
	down=1
	exit 3
}

fail() {
	going_down
	say "STOP: $*"
	take_down || exit 3
	exit 1
}

broke_off() { # the shell itself gives up
	[ -n "$down" ] && return 0
	going_down
	out "The script broke off. If \"all modules are out\" does not follow: PULL THE POWER PLUG."
	fail "the script broke off"
}

# --- reading ---------------------------------------------------------------
get() { eval "echo \"\$$1\"" | sed -n "s/^$2=//p"; }
reg() { get regs "$1"; }
bit() { [ -n "$1" ] && [ $(( ($1 >> $2) & 1 )) = "$3" ]; }
has() { grep -q "^$1 " "$R/proc/modules"; }
hex() { # <variable> <key>...: every one is there and is a number
	local f=$1 k; shift
	for k; do get "$f" "$k" | grep -Eqx '0x[0-9a-f]{8}' || return 1; done
}

# --- the laser is held off ---------------------------------------------------
pin_line() { grep -Eq '^ *gpio-16 +\([^|]*\|pon-tx-disable *\) out hi *$' "$R/sys/kernel/debug/gpio"; }

check_pin() { # after what
	mark pins
	pin_line || danger "GPIO 16 is not shown as an output driven high ($1)."
	[ -n "$loaded" ] || return 0
	regs=$(cat "$HELP/regs" 2>/dev/null)
	hex regs 0x1fbf0204 0x1fbf0214 0x1fbf0220 0x1fbf0268 0x1fa20214 0x1fa20218 0x1fa20224 ||
		danger "The pin's registers cannot be read ($1)."
	[ $(( $(reg 0x1fbf0220) & 3 )) = 1 ] && bit "$(reg 0x1fbf0214)" 16 1 && bit "$(reg 0x1fbf0204)" 16 1 ||
		danger "GPIO 16 is not an output driven high ($1)."
	bit "$(reg 0x1fa20214)" 13 0 || danger "The pin group \"pcm2\" has taken GPIO 16 ($1)."
	bit "$(reg 0x1fa20214)" 16 0 || danger "The pin group \"pcm_spi\" has taken GPIO 16 ($1)."
	bit "$(reg 0x1fa20218)" 0 0 || danger "The pin group \"pon\" has taken GPIO 16 ($1)."
	bit "$(reg 0x1fbf0268)" 0 0 || danger "The PWM has taken GPIO 16 ($1)."
	[ -n "$start" ] || return 0
	[ "$(reg 0x1fa20224)" = "$(get start 0x1fa20224)" ] || danger "The pin settings 0x1fa20224 changed ($1)."
}

# --- everything else ------------------------------------------------------------
# the kernel's messages since this script started
log_now() {
	dmesg | awk -v mark="phone: start $$." 'seen; index($0, mark) { seen = 1 } END { exit !seen }'
}
check_log() {
	local log bad
	log=$(log_now) || fail "the kernel log has run over"
	bad=$(
		echo "$log" | grep -E 'Unable to handle|Internal error|Oops|BUG:|WARNING:|mprecise|external abort|stall|hung task|LOCKUP|soft lockup'
		echo "$log" | grep -iE 'en75xx|dxs|duslic|tapi|mt41p-phone' |
			grep -iE 'failed|error|time(d )?out|cannot|refus|fault event|identity changed|missing|built for another|not held high|outside the'
	)
	[ -z "$bad" ] || fail "the kernel says: $(echo "$bad" | head -n 3)"
}

# only_bits <register> <mask>: nothing outside the mask changed since the start
only_bits() {
	hex regs "$1" && hex start "$1" && [ $(( ($(reg "$1") ^ $(get start "$1")) & ~$2 & 0xffffffff )) = 0 ] ||
		fail "register $1 is $(reg "$1"), it was $(get start "$1")"
}

check_all() { # after what
	check_pin "$1"
	check_log
	[ -n "$start" ] || return 0
	only_bits 0x1fa20214 0x003f3300
	only_bits 0x1fa201d0 0x00000c01
	only_bits 0x1fa20210 0
	only_bits 0x1fb00830 0
	only_bits 0x1fb00094 0xf
	only_bits 0x1fb00834 0x00020811
	[ -n "$pins" ] || return 0
	[ $(( $(reg 0x1fa20214) & 0x003f3300 )) = 4352 ] || fail "the pins of the phone are not set as stock sets them: $(reg 0x1fa20214)"
	[ $(( $(reg 0x1fb00834) & 0x00020811 )) = 0 ] || fail "the phone's block is in reset"
	# GPIO 27 is the WiFi button, and one of the phone's pins. In stock it stays high.
	bit "$(reg 0x1fbf0204)" 27 1 || fail "GPIO 27, the WiFi button, reads low: is somebody pressing it?" \
		"Else the phone's pins disturb it. Look whether the WiFi is still on"
}

# --- up and down ------------------------------------------------------------
load() { # <module> [parameters]
	local m=$1; shift
	check_pin "before $m"
	doing "load $m $*"
	insmod "$DIR/$m.ko" "$@" || fail "$m does not load"
	loaded=1
	check_all "after $m"
}
switch_on() {
	check_pin "before the nodes: $1"
	doing "switch on: $1"
	echo "$1" > "$HELP/nodes" || fail "the nodes for '$1' do not switch on"
	check_all "nodes: $1"
}

take_down() {
	local m left=
	going_down
	if [ -n "$tool" ]; then		# it stops the ringing itself
		kill -TERM "$tool" 2>/dev/null
		wait "$tool" 2>/dev/null
		tool=
	fi
	for m in $MODULES; do
		has $m || continue
		if [ $m = mt41p_phone ]; then
			loaded=1
			start=
			check_pin "everything unloaded"
		fi
		doing "unload $m"
		rmmod $m || say "$m stays loaded"
		pin_line || danger "GPIO 16 is not shown as an output driven high (unload $m)."
	done
	loaded=
	case $fwpath in
	"") ;;				# we did not change it
	=) printf '\0' > "$FWPATH" ;;	# it was empty: writing nothing would not change it
	*) printf %s "${fwpath#=}" > "$FWPATH" ;;
	esac
	for m in $MODULES; do ! has $m || left="$left $m"; done
	if [ -n "$left" ]; then
		say "STILL LOADED:$left"
		voltage_alarm "Modules of the phone do not go away."
	elif voltage; then
		left=1
		voltage_alarm "The chip did not confirm that it switched the line off."
	else
		say "all modules are out$line, GPIO 16 holds the laser off"
	fi
	down=1
	[ -z "$left" ]
}

# up <mode of en75xx-slic-dxs> <what the kernel says when it is there>
up() {
	load mt41p-phone
	hex regs 0x1fa201d0 0x1fa20210 0x1fa20264 0x1fa202d0 0x1fb00094 0x1fb00830 0x1fb00834 ||
		fail "the registers cannot be read"
	start=$regs
	bit "$(reg 0x1fbf0204)" 27 1 || fail "GPIO 27, the WiFi button, reads low before anything is switched on"
	# where the kernel looks for the two files of stock's firmware: here first
	fwpath="=$(cat "$FWPATH")" && printf %s "$DIR/firmware" > "$FWPATH" || fail "the kernel takes no firmware from $DIR"
	load en75xx-lec
	switch_on bus
	# shellcheck disable=SC2086
	load en75xx-pcm $pcm
	load en75xx-voice
	load en75xx-isi-spi
	pins=1
	check_all "the phone's pins"
	load drv_tapi_dxs
	switch_on line
	say "the line chip, mode $1"
	case $1 in calibrate|voice)
		echo "$1" > "$VOLT"
		[ -s "$VOLT" ] || { rm -f "$VOLT"; fail "$VOLT cannot be written"; } ;;
	esac
	# shellcheck disable=SC2086
	load en75xx-slic-dxs bringup_mode=$1 $chip
	log_now | sed -n 's/^.*\(DXS ROM:\|DXS firmware running:\)/\1/p' | while read -r l; do say "$l"; done
	log_now | grep -q "$2" || fail "the chip did not come up (mode $1): $(log_now | grep -i dxs | tail -n 2)"
}

watch() { # <seconds> <what>
	local n=$1
	while [ "$n" -gt 0 ]; do
		sleep 1
		check_all "$2"
		n=$(( n - 1 ))
	done
}
# use <program> <its arguments>: runs it beside the checks, its output in $S/tool
use() {
	local p=$1; shift
	"$DIR/$p" "$LINE" "$@" > "$S/tool" 2>&1 &
	tool=$!
	while kill -0 $tool 2>/dev/null; do
		sleep 1
		check_all "$1"
	done
	wait $tool || { tool=; fail "$p: $(tail -n 2 "$S/tool")"; }
	tool=
	while read -r l; do say "  $l"; done < "$S/tool"
}

step_identity() {
	up identify "DXS access test passed"
	log_now | grep -q 'DXS ROM:.* 1 FXS, PEF31001' || fail "this is not the PEF31001 with one line that this unit has"
	watch 5 identity
}
step_firmware() { up firmware "DXS firmware test passed"; }
step_start() { up start "DXS DEV_START test passed"; }
step_calibrate() { up calibrate "DXS calibration test passed"; }
voice() {
	up voice "DXS BBD accepted"
	sleep 1
	check_all "the line"
	[ -e "$LINE" ] || fail "there is no $LINE"
}
step_feed() {
	voice
	say "VOLTAGE IS ON THE SOCKET now, for a minute. Watch for heat and smell: then pull the power plug."
	watch 60 feed
	use en75xx-test info
}
step_sound() {
	local good
	pcm="lec_enable=0 alc_enable=0" chip=test_loop=1	# no echo canceller: it would take the tone out
	voice
	say "VOLTAGE IS ON THE SOCKET now, for some seconds."
	use en75xx-looptest 6
	# the orders of bytes in which the tone is there
	good=$(sed -n 's/^\([a-z+ -]*[a-z]\)  *RMS .* tone share \(1\.\|0\.9\).*/\1/p' "$S/tool" | tr '\n' ',')
	case $good in
	"as read,") say "the sound comes back as it was sent" ;;
	"") fail "no sound comes back, see the lines above: no bytes received means that the PCM block's DMA or interrupt does not run, zeros that the time slots do not meet" ;;
	*) fail "the sound comes back, but the bytes are in another order: $good en75xx-pcm needs other values for rx_byteswap or swap_samples" ;;
	esac
}
step_hook() {
	voice
	say "LIFT THE HANDSET NOW, wait a few seconds, and put it back. 40 seconds."
	use en75xx-test hook 40
	grep -q '^hook=off-hook' "$S/tool" && [ "$(sed -n 's/^hook=\([a-z-]*\).*/\1/p' "$S/tool" | tail -n 1)" = on-hook ] ||
		fail "the chip did not see the handset lifted and put back"
}
step_ring() {
	voice
	say "THE PHONE RINGS NOW, 15 seconds at most. Lift the handset to stop it."
	use en75xx-test ring 15
	say "Whether it rang only you know."
}

# --- first --------------------------------------------------------------------
lock() {
	mkdir -p "$S"
	exec 9>> "$S/lock"
	flock -n 9 || return 1
	echo $$ > "$S/lock" || true
}

check_first() {
	local m
	[ "$(cat "$R/tmp/sysinfo/board_name" 2>/dev/null)" = gxgroup,mt41p ] || { echo "This is not an MT41P." >&2; exit 1; }
	[ -r "$R/sys/kernel/debug/gpio" ] || { echo "No debugfs." >&2; exit 1; }
	lock || { echo "phone.sh is running already, in another window." >&2; exit 1; }
	[ "$(cat "$S/lock")" = $$ ] || { echo "/tmp is full." >&2; exit 1; }
	! voltage || { voltage_alarm "An earlier step has left it so."; exit 3; }
	(cd "$DIR" && sha256sum -c SHA256SUMS >/dev/null 2>&1) || { echo "Files in $DIR are missing or damaged." >&2; exit 1; }
	tr '\0' '\n' < "$DIR/en75xx-slic-dxs.ko" | grep -q "$OFF" ||
		{ echo "The driver in $DIR does not say whether the line is off: too old, build it again." >&2; exit 1; }
	[ "$(uname -r; uname -v)" = "$(cat "$DIR/kernel")" ] ||
		{ echo "The modules are for the kernel $(tr '\n' ' ' < "$DIR/kernel"), this is $(uname -r) $(uname -v)." >&2; exit 1; }
	[ ! -e "$R/sbin/boot-guard" ] || [ -e "$R/tmp/boot-guard.keep" ] ||
		{ echo "Run 'boot-guard keep' first, else stock comes back in the middle." >&2; exit 1; }
	for m in $MODULES; do
		! has $m || { echo "$m is loaded already: phone.sh stop" >&2; exit 1; }
	done
	! has mt41p_fibre || { echo "The fibre test is running: not both at once." >&2; exit 1; }
	check_pin start
}

case ${1:-} in
check)
	check_first
	say "GPIO 16 holds the laser off, no phone module is loaded, the files are whole"
	;;
stop)
	going_down
	n=0
	while ! lock; do
		case $n in
		0)	say "a run in another window is told to stop"
			kill -TERM "$(cat "$S/lock")" ;;
		60)	voltage_alarm "The other run does not end."
			exit 3 ;;
		esac
		sleep 1
		n=$(( n + 1 ))
	done
	trap broke_off EXIT
	take_down || exit 3
	;;
identity|firmware|start|calibrate|feed|sound|hook|ring)
	step=$1
	case $step in
	identity|firmware|start) want=$UNPLUGGED ;;
	calibrate|feed|sound) want="$UNPLUGGED $VOLTAGE" ;;
	*) want="$PLUGGED $VOLTAGE" ;;
	esac
	shift
	if [ "$*" != "$want" ]; then
		echo "Nothing was done. First:" >&2
		echo " - Pull the fibre out of the router and put the caps on. It stays out." >&2
		case $want in
		*$UNPLUGGED*) echo " - Take the phone, or whatever is in it, out of the phone socket." >&2 ;;
		*) echo " - Plug in a plain old phone that may break. Nothing else, no house wiring." >&2 ;;
		esac
		case $want in *$VOLTAGE*) cat >&2 <<-EOF ;;
		 - This step makes up to about 100 volts. Do not touch the phone socket or its
		   wires. Stay beside the router, with the power plug within reach.
		 - If the settings do not fit this board, the converter for that voltage can
		   break for good: then the phone socket is dead, and the router may be too.
		EOF
		esac
		echo "Then: phone.sh $step $want" >&2
		exit 2
	fi
	check_first
	for s in $STEPS; do
		[ $s != $step ] || break
		[ $s != sound ] || continue
		grep -qx $s "$S/passed" 2>/dev/null || { echo "Step $s has to pass first." >&2; exit 1; }
	done
	mark "start $$."
	trap 'fail "asked to stop"' INT TERM HUP QUIT
	trap broke_off EXIT
	say "=== step $step"
	step_$step
	check_all "step $step"
	take_down || exit 3
	echo $step >> "$S/passed"
	say "step $step passed"
	;;
*)
	sed -n '2,/^$/s/^# \{0,1\}//p' "$0" >&2
	exit 2
	;;
esac
