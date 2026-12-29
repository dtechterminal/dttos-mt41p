#!/bin/sh
# GX Group MT41P: first tests of the fibre RECEIVER. Runs on the router under
# DTTOS, by hand, from the directory tools/fibre-rx/build.sh made. See
# notes/fibre.md first.
#
#   fibre-rx.sh check
#   fibre-rx.sh <step> [minutes] --fibre-unplugged-and-power-was-cut
#   fibre-rx.sh mac|signal [minutes] --fibre-unplugged-and-power-was-cut --fibre-goes-in-later
#   fibre-rx.sh stop			also ends a run in another window
#
# Steps, in this order, each only after the one before has passed since the
# router started:
#   optics    bus and optics chip, only read
#   ddm       the chip measures temperature and supply
#   apd       bias of the photodiode on: the receiver
#   phy       the chip's PON PHY for GPON, receiving
#   mac       the GPON MAC, listening
#   signal    the same as mac, but the PHY takes the wire on which the optics
#             chip says "there is light" the other way round (rx_sd_inv=0). Only
#             for the case that mac with a fibre shows light and no sync
#   pulse     phy once more, and the PHY's receiver is reset every second, in the
#             dark, while something reads the PHY without a break. Otherwise that
#             reset comes with light only. Does the router stand it? After phy
#   pulse-mac the same with the MAC, and the MAC is read. After pulse and mac
#
# A step loads one module after the other and checks after every single one
# that the laser is held off and that nothing unexpected happened. Then it
# watches for so many minutes (10, at most 60), and takes everything away again.
# At the first surprise it stops and does the same, also on Ctrl-C and when
# nobody reads its output any more. Ctrl-Z does nothing. After Ctrl-S nobody
# watches. It writes to no pin, never restarts the router, and nothing of it
# stays after a restart. What it says is in /tmp/fibre-rx.log too.
#
# When the router freezes, that file is gone. So each look and each change is
# named in the kernel's log first, which survives in RAM until the power is cut:
#   grep fibre-rx: /sys/fs/pstore/console-ramoops-0 | tail
# in the next start says what it was at.
#
# The long word is needed because a program cannot see it: the fibre is out of
# the socket. The power has to be pulled after the stock firmware ran last: a
# restart alone leaves stock's laser settings in the optics chip. The script
# looks for the log of the kernel before, which only a restart leaves in RAM.
#
# With --fibre-goes-in-later, allowed once the same step has passed without a
# fibre, the script says when the fibre may be plugged in, and goes on checking.
#
# Exit status: 0 passed, 1 stopped, 2 nothing done, 3 pull the power plug,
# 4 nothing went wrong, but with the fibre there was no sync. When it says "The
# script broke off", do what that line says, whatever the status is.

CONFIRM=--fibre-unplugged-and-power-was-cut
LIGHT=--fibre-goes-in-later
STEPS="optics ddm apd phy mac"
R=${FIBRE_RX_ROOT:-}			# for tests/fibre-rx.sh
PAUSE=${FIBRE_RX_PAUSE:-10}		# seconds between two looks
DIR=$(cd "$(dirname "$0")" && pwd)
HELP=$R/sys/kernel/debug/mt41p-fibre
PHY=$R/sys/kernel/debug/en7523-xpon-phy	# the PHY's registers, only through its driver
MON=$R/sys/bus/platform/drivers/gpon-rxmon/1fb64000.gpon-rxmon/status
KMSG=$R/dev/kmsg
S=$R/tmp/fibre-rx			# what this script remembers
LOG=$R/tmp/fibre-rx.log
# ours, in the order in which they go out
MODULES="gpon_rxmon phy_airoha_xpon_en7523 phy_airoha_xpon en7571 optical_frontend i2c_en7528_sif mt41p_fibre"
loaded=					# set once a module of ours is in
ending=					# set once the way down has begun
down=					# and once it has come to its end
# What was read last. In variables: a full /tmp would cut files off.
regs= start= optics= monitor= phy=

# Without this a lost connection would end the script on the spot, with
# everything switched on. Now the next line it cannot write is a reason to stop.
# Ctrl-Z would halt the "sleep" it waits for, and nobody would watch any more.
trap '' PIPE TSTP
out() {
	echo "$*" 2>/dev/null >> "$LOG" || [ -n "$ending" ] || fail "/tmp is full: $LOG cannot be written"
	echo "$*" 2>/dev/null || [ -n "$ending" ] || fail "nobody reads this any more"
}
say() { out "$(date +%T) $*"; }
mark() { echo "fibre-rx: $*" 2>/dev/null >> "$KMSG" || true; }
doing() { mark "$*"; say "$*"; }

# From here on nothing may interrupt the script.
going_down() {
	trap '' INT TERM HUP QUIT
	ending=1
}

# The one thing that may not wait.
danger() {
	going_down
	mark "PULL THE POWER: $*"
	out ""
	out "!!!  PULL THE POWER PLUG NOW.  $*"
	out "!!!  The laser may no longer be held off. Do not restart, do not look into the socket."
	out "!!!  Then take the fibre out and put the caps on, BEFORE you plug the power in again:"
	out "!!!  the router then starts the stock firmware, and that can switch the laser on."
	down=1
	exit 3
}

fail() {
	going_down
	say "STOP: $*"
	[ -z "$phy" ] || say "the PHY's registers: $(echo $phy)"
	take_down
	exit 1
}

# When the shell itself gives up: Ctrl-C also ends the "sed" in a calculation, or
# no program starts any more. So first a line that needs none.
broke_off() {
	[ -n "$down" ] && return 0	# not the other way round: bash fails the first command here
	going_down
	out "The script broke off. If \"all modules are out\" does not follow: TAKE THE FIBRE OUT, caps on, then fibre-rx.sh stop."
	fail "the script broke off"
}

# --- reading ---------------------------------------------------------------
# get <variable> <key>: the value in its "key=value" lines, nothing when it is missing
get() { eval "echo \"\$$1\"" | sed -n "s/^$2=//p"; }
reg() { get regs "$1"; }
bit() { [ -n "$1" ] && [ $(( ($1 >> $2) & 1 )) = "$3" ]; }
has() { grep -q "^$1 " "$R/proc/modules"; }
val() { local v; v=$(get "$1" "$2"); echo "${v:--}"; }	# "-": not measured yet
# hex <variable> <key>...: every one is there and is a number the shell can take
hex() {
	local f=$1 k; shift
	for k; do get "$f" "$k" | grep -Eqx '0x[0-9a-f]{8}' || return 1; done
}

# --- CHECK P: the laser is held off ------------------------------------------
pin_line() { grep -Eq '^ *gpio-16 +\([^|]*\|pon-tx-disable *\) out hi *$' "$R/sys/kernel/debug/gpio"; }

check_pin() { # after what
	mark pins
	pin_line || danger "GPIO 16 is not shown as an output driven high ($1)."
	[ -n "$loaded" ] || return 0
	regs=$(cat "$HELP/regs" 2>/dev/null)
	hex regs 0x1fbf0204 0x1fbf0214 0x1fbf0220 0x1fbf0268 0x1fa20218 0x1fa20224 ||
		danger "The pin's registers cannot be read ($1)."
	[ $(( $(reg 0x1fbf0220) & 3 )) = 1 ] && bit "$(reg 0x1fbf0214)" 16 1 && bit "$(reg 0x1fbf0204)" 16 1 ||
		danger "GPIO 16 is not an output driven high ($1)."
	bit "$(reg 0x1fa20218)" 0 0 || danger "The pin group \"pon\" has taken GPIO 16 ($1)."
	bit "$(reg 0x1fbf0268)" 0 0 || danger "The PWM has taken GPIO 16 ($1)."
	[ -n "$start" ] || return 0
	[ "$(reg 0x1fa20224)" = "$(get start 0x1fa20224)" ] || danger "The pin settings 0x1fa20224 changed ($1)."
}

# --- the kernel's messages since this script started ---------------------------
check_log() {
	local log bad
	log=$({ dmesg && echo "end of log"; } |
		awk -v mark="fibre-rx: start $$." 'seen; index($0, mark) { seen = 1 } END { exit !seen }') ||
		fail "the kernel log has run over"
	case $log in *"end of log") ;; *) fail "the kernel log is cut off" ;; esac
	bad=$(
		echo "$log" | grep -E 'Unable to handle|Internal error|Oops|BUG:|WARNING:|mprecise|external abort|stall|hung task|LOCKUP|soft lockup|no answer from the peripheral bus'
		echo "$log" | grep -E 'i2c|en7571|optical|xpon|rxmon|mt41p-fibre' |
			grep -E 'access blocked|refusing|interlock|NOT IDLE|not held high|not answer|no answer|not readable|[Tt]imed out|[Tt]imeout|[Ff]ailed|not started|make no sense|makes no sense|no calibration|not one for|unknown chip|no xPON|not available|missing|cannot|could not|error'
	)
	[ -z "$bad" ] || fail "the kernel says: $(echo "$bad" | head -n 3)"
}
# Has the driver said since the router started that the chip did not take the
# switch-off? It says so only here: it takes the 0, forgets the bias and shows 0 mV.
# Remembered in a file, too: after some long runs the log has run over.
bias_stuck() {
	if dmesg | grep -c 'could not switch the photodiode bias off' > /dev/null; then
		echo 2>/dev/null > "$S/stuck"
		return 0
	fi
	[ -e "$S/stuck" ]
}

no_transmitter() { # [a module that may still be there]
	local bad
	bad=$(grep -E '^(en7571_laser|gpon_onu|[a-z0-9_]*_onu|spi|pcm1|i2c_dev|phy|xpon|qdma[a-z_]*|tcledctrl) ' "$R/proc/modules" |
		grep -v "^${1:-none} ")
	[ -z "$bad" ] || fail "these modules must not be loaded: $(echo "$bad" | cut -d' ' -f1 | tr '\n' ' ')"
}

# only_bits <register> <mask>: nothing outside the mask changed since the start
only_bits() {
	hex regs "$1" && hex start "$1" && [ $(( ($(reg "$1") ^ $(get start "$1")) & ~$2 & 0xffffffff )) = 0 ] ||
		fail "register $1 is $(reg "$1"), it was $(get start "$1")"
}

# --- the optics chip --------------------------------------------------------
optics() { ls -d "$R"/sys/bus/i2c/drivers/en7571/*-0070 2>/dev/null | head -n 1; }
is() { # <variable> <key> <value>
	[ "$(get "$1" "$2")" = "$3" ] || fail "$1: $2 is '$(get "$1" "$2")', wanted $3"
}
within() { # <variable> <key> <from> <to>
	local v; v=$(get "$1" "$2")
	[ -n "$v" ] && [ "$v" -ge "$3" ] && [ "$v" -le "$4" ] || fail "$1: $2 is '$v', wanted $3 to $4"
}

check_optics() {
	local k dev; dev=$(optics)
	mark optics
	[ -n "$dev" ] || fail "the optics chip has no driver"
	optics=$(cat "$dev/status" 2>/dev/null) || fail "the optics chip does not answer"
	is optics build rx-only
	is optics id 3
	within optics revision 3 255
	is optics calibration 1
	# tx_fault may be 1: the chip is not set up for sending
	for k in tx_light tx_loop tx_bias_code tx_mod_code tx_enabled; do is optics $k 0; done
	case " $done_steps " in
	*" ddm "*)
		is optics ddm_on 1
		within optics voltage_uv 3200000 3400000
		within optics temperature_mc 1000 90000 ;;
	*)	is optics ddm_on 0
		is optics writes 0 ;;
	esac
	case " $done_steps " in
	*" apd "*)
		if [ -z "$light" ]; then
			[ "$(val optics rx_los)" != 0 ] || { : > "$S/light"; fail "LIGHT ARRIVES: the fibre is still in the socket"; }
			is optics rx_los 1
		fi
		is optics rx_on 1
		within optics apd_mv 30000 45600 ;;
	*)	is optics rx_on 0
		is optics apd_mv 0 ;;
	esac
}

# --- the PHY and the monitor --------------------------------------------------
check_monitor() {
	local k
	case " $done_steps " in *" phy "*) ;; *) return 0 ;; esac
	mark monitor
	monitor=$(cat "$MON" 2>/dev/null) || fail "the monitor does not run"
	is monitor tx_disable_gpio asserted
	is monitor halted 0
	is monitor phy_powered 1
	[ -n "$pulse" ] || is monitor test_dark_pulses ""
	for k in us_mac_bursts us_mac_gem us_phy_frames us_phy_bursts; do is monitor $k 0; done
	case " $done_steps " in
	*" mac "*) case $(get monitor mac_state) in O1|O2) ;; *) fail "the MAC is in state $(get monitor mac_state)" ;; esac ;;
	*) is monitor mac_state off ;;
	esac
	mark phy
	phy=$(cat "$PHY" 2>/dev/null)
	hex phy 0x1faf4244 0x1faf0424 0x1faf0434 0x1faf0438 0x1faf0138 0x1faf0130 0x1faf05e0 || fail "the PHY's registers cannot be read"
	[ $(( $(get phy 0x1faf4244) >> 28 & 3 )) != 3 ] || danger "The PHY forces the burst signal."
	# The monitor shows how far its counters moved, a dead register never does. Here is
	# what is in them. Bit 3 of 0x424 is the command "take a reading": stock gives it before
	# every read of the two, and so does the driver. It does not stay (2026-12-28), so
	# nothing shows that they count at all. Bit 2 would hold them at 0.
	for k in 0x1faf0434 0x1faf0438; do
		[ "$(get phy $k)" = 0x00000000 ] || fail "the PHY's counter $k of what it sends is $(get phy $k)"
	done
	case $(get phy 0x1faf0424) in 0xdeadbeef|0xffffffff) false ;; *) bit "$(get phy 0x1faf0424)" 2 0 ;; esac ||
		fail "the PHY's counters of what it sends are off: 0x1faf0424 is $(get phy 0x1faf0424)"
	bit "$(get phy 0x1faf0138)" 6 $([ -n "$wire" ] && echo 0 || echo 1) || fail "the PHY takes the signal the wrong way round"
	only_bits 0x1fb00070 0xff
	[ $(( $(reg 0x1fb00070) & 0xff )) = 0 ] || fail "the WAN mode is not GPON"
	only_bits 0x1fb00830 1
	bit "$(reg 0x1fb00830)" 0 0 || fail "the PHY is in reset"
	# what is not there gives 0xdeadbeef for ever, also with bit 10 cleared by a write
	only_bits 0x1fb00860 $([ "$(get start 0x1fb00860)" = 0xdeadbeef ] && echo 0 || echo 0x400)
	only_bits 0x1fb0092c 4
	case " $done_steps " in *" mac "*) only_bits 0x1fb00834 0x80000000 ;; *) only_bits 0x1fb00834 0 ;; esac
}

check_all() { # after what
	check_pin "$1"
	no_transmitter
	check_log
	[ -z "$start" ] || { only_bits 0x1fa20210 0; only_bits 0x1fa20214 0; }
	case " $done_steps " in *" optics "*) check_optics ;; esac
	check_monitor
	check_pin "$1"
	mark "all looked at"
}

# --- up and down ------------------------------------------------------------
load() { # <module> [parameters]
	local m=$1; shift
	check_pin "before $m"
	doing "load $m $*"
	insmod "$DIR/$m.ko" "$@" || fail "$m does not load"
	loaded=1
	check_pin "after $m"
	check_log
}
switch_on() {
	check_pin "before the nodes: $1"
	doing "switch on: $1"
	echo "$1" > "$HELP/nodes" || fail "the nodes for '$1' do not switch on"
	sleep 1
	check_all "nodes: $1"
}
unload() {
	has "$1" || return 0
	doing "unload $1"
	rmmod "$1" || say "$1 stays loaded"
	pin_line || danger "GPIO 16 is not shown as an output driven high (unload $1)."
}

# the way down is the same from everywhere
take_down() {
	local dev m left= bias=; dev=$(optics)
	going_down
	if [ -n "$dev" ]; then
		optics=$(cat "$dev/status" 2>/dev/null)
		doing "photodiode bias off"
		echo 0 > "$dev/rx_start" || bias=1
		# together with other trouble nobody has looked for light yet
		if [ "$(get optics rx_on)" = 1 ] && [ "$(get optics rx_los)" = 0 ] && [ ! -e "$S/light" ]; then
			say "LIGHT ARRIVES, too: a fibre is in the socket"
			echo > "$S/light"
		fi
	fi
	for m in ${MODULES% *}; do unload $m; done
	if has mt41p_fibre; then
		loaded=1
		start=
		check_pin "everything unloaded"
		unload mt41p_fibre
	fi
	loaded=
	check_pin "end"
	for m in $MODULES; do ! has $m || left="$left $m"; done
	if [ -n "$left" ]; then
		say "STILL LOADED:$left. GPIO 16 holds the laser off. Pull the power plug to end this."
	else
		say "all modules are out, GPIO 16 holds the laser off"
	fi
	! bias_stuck || bias=1
	[ -z "$bias" ] || say "THE BIAS OF THE PHOTODIODE MAY STILL BE ON: the optics chip did not take the" \
		"switch-off. Only pulling the power plug ends that, and before that:"
	{ [ -z "$bias" ] && [ ! -e "$S/light" ]; } || fibre_out
	down=1
	[ -z "$left$bias" ]
}
fibre_out() {
	say "NOW PULL THE FIBRE OUT and put the caps on, before this router starts again for"
	say "whatever reason: the next start is the stock firmware, which can switch the laser on."
}

# --- the steps ----------------------------------------------------------------
step_optics() {
	load mt41p-fibre
	hex regs 0x1fa20210 0x1fa20214 0x1fa20254 0x1fb00070 0x1fb00830 0x1fb00834 0x1fb00860 0x1fb0092c ||
		fail "the registers cannot be read"
	# a dead register: the PHY's driver would have to write back what it reads.
	# The first one is not there on this chip (0xdeadbeef, seen 2026-12-28), nor on
	# the EN7528: both drivers leave it alone then. It has to stay like that.
	for k in 0x1fb00860 0x1fb0092c; do
		case $k-$(reg $k) in
		0x1fb00860-0xdeadbeef) say "register $k is not there, nothing touches it" ;;
		*-0xdeadbeef|*-0xffffffff) fail "register $k cannot be read, it gives $(reg $k)" ;;
		esac
	done
	start=$regs
	bit "$(reg 0x1fa20254)" 19 1 || fail "this unit has a 40 MHz crystal: the PHY's settings are not known"
	has i2c_core && has hwmon || fail "the image has no i2c-core or hwmon"
	# The image loads i2c-dev at its start. With the chip's bus there any program
	# could write to the chip through it. It stays out until the next restart.
	unload i2c_dev
	! has i2c_dev || fail "i2c_dev does not unload"
	load i2c-en7528-sif
	load optical_frontend
	switch_on optics
	load en7571
	sleep 1
}
step_ddm() {
	doing "start the measuring"
	echo 1 > "$(optics)/ddm_start" || fail "the measuring does not start"
	sleep 1
}
step_apd() {
	doing "photodiode bias on"
	echo 1 > "$(optics)/rx_start" || fail "the receiver does not start"
	sleep 3
}
step_phy() {
	load phy-airoha-xpon $wire
	load phy-airoha-xpon-en7523
	switch_on phy
	load gpon-rxmon mac=0 $pulse
	switch_on monitor
}
step_mac() {
	unload gpon_rxmon
	load gpon-rxmon mac=1 $pulse
	sleep 1
}

# the PHY says for itself: is there a signal, and its state, 6 is ready
phy_los() { echo $(( $(get phy 0x1faf05e0) & 1 )); }
phy_state() { echo $(( $(get phy 0x1faf0130) >> 18 & 7 )); }
sees_light() { [ "$(val optics rx_los)" = 0 ] && echo yes || echo no; }
show() {
	say "GPIO 16 high, $(val optics temperature_mc) mC, $(val optics voltage_uv) uV," \
		"bias $(val optics apd_mv) mV, light: $(sees_light) $(val optics rx_power_nw) nW$([ -n "$monitor" ] &&
		echo ", PHY: LOS $(phy_los), state $(phy_state), ready $(val monitor phy_ready), sync $(val monitor sync)," \
			"frames $(val monitor ds_frames), messages $(val monitor ploam_total)$([ -z "$pulse" ] ||
				echo ", $pulses resets, $reads reads")")"
}

# Between two looks. The resets try the lock only when somebody else wants the PHY just then,
# and the script's looks alone hardly ever do. So something reads all the time.
rest() {
	[ -n "$pulse" ] || { sleep "$PAUSE"; return; }
	new_reads=$(timeout "$PAUSE" sh -c 'trap "echo \$n; exit" TERM; n=0
		while cat "$0" > /dev/null; do n=$(( n + 1 )); done' "$reader" 2>/dev/null)
	reads=$(( reads + ${new_reads:-0} ))
}
# without both such a run shows nothing
count_pulses() {
	local n; n=$(get monitor test_dark_pulses)
	[ "${new_reads:-0}" -gt 0 ] || fail "nothing was read since the last look: the lock was not tried"
	[ "${n:-0}" -gt "$pulses" ] || fail "no reset of the PHY's receiver since the last look, ${n:-0} in all"
	pulses=$n
}

# With a fibre a run without trouble is not a success yet.
verdict() { # <step>
	local sync; sync=$(val monitor sync)
	if [ "$sync" = 1 ] && [ "$(val monitor ds_frames)" != "$frames" ]; then
		say "step $1 with the fibre: SYNC, and the frames count up"
		return 0
	elif [ "$sync" = 1 ]; then
		say "SYNC, BUT NO FRAMES with the fibre: receiving does not work yet."
	else
		say "NO SYNC with the fibre: receiving does not work yet. Nothing else went wrong."
	fi
	say "At the end: light at the optics chip: $(sees_light). At the PHY: LOS $(phy_los), state $(phy_state)."
	if [ "$(sees_light)" = no ]; then
		say "The optics chip sees no light: look at the fibre and its plugs."
	elif [ "$(phy_los)" = 1 ]; then
		say "The PHY does not get the signal. That was to be expected: the wire likely goes through the"
		say "pin group \"pon\", which stays off (notes/fibre.md, \"Open\"). Do not switch it on."
		[ "$1" != mac ] || say "Left to try, with a yes of its own: the step signal."
	elif [ "$(phy_state)" != 6 ]; then
		say "The PHY takes it that there is a signal, but it does not lock."
		[ "$1" != signal ] || say "With the wire turned round that says nothing about the light."
	fi
	return 4
}

run() { # <step> <minutes>
	local s n result=0
	for s in $STEPS; do
		say "=== step $s"
		step_$s
		done_steps="$done_steps $s"
		check_all "step $s"
		[ $s != apd ] || rm -f "$S/light"	# seen: no light, so no fibre
		show
		[ $s != "$last" ] || break
	done
	if [ -n "$light_later" ]; then
		light=1
		: > "$S/light"
		say "NOW the fibre may be plugged in. Do not look into it."
	fi
	say "watching for $2 min, Ctrl-C stops"
	n=$(( $2 * 60 / PAUSE ))
	while [ $n -gt 0 ]; do
		rest
		frames=$(val monitor ds_frames)
		check_all "watching $1"
		[ -z "$pulse" ] || count_pulses
		show
		n=$(( n - 1 ))
	done
	[ -z "$light_later" ] || verdict "$1" || result=$?
	take_down || exit 1
	[ -z "$light_later" ] || exit $result
	echo "$1" >> "$S/passed"
	say "step $1 passed without a fibre${pulse:+: $pulses resets of the receiver in the dark, $reads reads meanwhile}"
}

# --- CHECK 0 --------------------------------------------------------------------
# RAM keeps the log of the kernel before over a restart, not over a power cut
# (seen on this router, notes/board-facts.md). As in /etc/init.d/mt41p-hwnat.
# Without the driver for that log the directory would always be empty.
lost_power() {
	[ "$(cat "$R/sys/module/pstore/parameters/backend" 2>/dev/null)" = ramoops ] &&
		grep -q ' /sys/fs/pstore pstore ' "$R/proc/mounts" && [ -z "$(ls "$R/sys/fs/pstore")" ]
}

# One at a time. The lock ends with the script, however that ends. In the file
# is the number of the script that has it.
lock() {
	mkdir -p "$S"
	exec 9>> "$S/lock"
	flock -n 9 || return 1
	echo $$ > "$S/lock" || true	# when /tmp is full, "stop" has to go on
}

check_first() {
	[ "$(cat "$R/tmp/sysinfo/board_name" 2>/dev/null)" = gxgroup,mt41p ] || { echo "This is not an MT41P." >&2; exit 1; }
	[ -r "$R/sys/kernel/debug/gpio" ] || { echo "No debugfs." >&2; exit 1; }
	lock || { echo "fibre-rx.sh is running already, in another window." >&2; exit 1; }
	[ "$(cat "$S/lock")" = $$ ] || { echo "/tmp is full." >&2; exit 1; }
	! bias_stuck || { echo "The bias of the photodiode may still be on since the run before." \
		"Take the fibre out, put the caps on, then pull the power plug." >&2; exit 1; }
	(cd "$DIR" && sha256sum -c SHA256SUMS >/dev/null 2>&1) || { echo "Files in $DIR are missing or damaged." >&2; exit 1; }
	[ "$(uname -r; uname -v)" = "$(cat "$DIR/kernel")" ] ||
		{ echo "The modules are for the kernel $(tr '\n' ' ' < "$DIR/kernel"), this is $(uname -r) $(uname -v)." >&2; exit 1; }
	lost_power || { cat >&2 <<-EOF
		This start does not look like one after a power cut: /sys/fs/pstore is not
		mounted, has no driver, or has the log of the kernel before. Then the optics
		chip may still have stock's laser settings. Fibre out, pull the power plug for
		half a minute. The next start is stock: DTTOS has to be set up for one start
		again before.
		EOF
		exit 1; }
	# the second file is there as long as this start can end by itself
	[ -e "$R/tmp/boot-guard.keep" ] || [ ! -e "$R/tmp/boot-guard.pid" ] ||
		{ echo "Run 'boot-guard keep' first, else stock comes back in the middle." >&2; exit 1; }
	for m in $(cd "$DIR" && ls *.ko); do
		m=$(echo "${m%.ko}" | tr - _)
		! has "$m" || { echo "$m is loaded already: fibre-rx.sh stop" >&2; exit 1; }
	done
	no_transmitter i2c_dev		# goes out before the bus comes
	check_pin "start"
}

done_steps=
light= light_later=	# light may be there now; and is to come in this run
frames=			# counted at the last but one look
wire=			# how the PHY takes the optics chip's signal
pulse= reader=		# the monitor's switch for resets in the dark; what is read meanwhile
pulses=0 reads=0
case ${1:-} in
check)
	check_first
	say "GPIO 16 holds the laser off, no fibre module is loaded, the files are whole, the power was cut"
	;;
stop)
	# A run in another window takes everything away itself. One that hangs, as
	# after Ctrl-S, is ended, and this one does it.
	going_down
	n=0
	while ! lock; do
		case $n in
		0)	say "a run in another window is told to stop"
			kill -TERM "$(cat "$S/lock")" ;;
		30)	kill -KILL "$(cat "$S/lock")" ;;
		60)	say "IT DOES NOT END. Take the fibre out, put the caps on, then pull the power plug."
			exit 1 ;;
		esac
		sleep 1
		n=$(( n + 1 ))
	done
	trap broke_off EXIT
	take_down
	;;
optics|ddm|apd|phy|mac|signal|pulse|pulse-mac)
	step=$1 last=$1 minutes=10
	# not over an hour: that much output fits into a connection that hangs
	case ${2:-} in
	''|-*) ;;
	[1-9]|[1-5][0-9]|60) minutes=$2; shift ;;
	*) sed -n '6,9s/^# \{0,1\}//p' "$0" >&2; exit 2 ;;
	esac
	before="$STEPS signal"
	case $step in
	signal) last=mac wire=rx_sd_inv=0 ;;
	pulse) last=phy reader=$PHY before="optics ddm apd phy" ;;
	pulse-mac) last=mac reader=$MON before="$STEPS pulse" ;;
	esac
	[ -z "$reader" ] || pulse=test_dark_pulse_ms=1000
	case $step$#${3:-} in "mac3$LIGHT"|"signal3$LIGHT") light_later=1 ;; esac
	if [ "${2:-}" != "$CONFIRM" ] || { [ $# != 2 ] && [ -z "$light_later" ]; }; then
		cat >&2 <<-EOF
		Nothing was done. First:
		 1. Pull the fibre out of the router and put the caps on. It stays out.
		 2. Pull the power plug for half a minute, so that the optics chip forgets
		    what the stock firmware told it. Start DTTOS that way, not by a restart.
		 3. Do not look into the fibre socket, whatever happens.
		Then: fibre-rx.sh $step $minutes $CONFIRM
		EOF
		exit 2
	fi
	[ "$step" != apd ] || [ "$minutes" -ge 10 ] || { echo "The step apd takes 10 minutes at least." >&2; exit 2; }
	check_first
	for s in $before; do
		[ $s != "$step" ] || [ -n "$light_later" ] || break
		grep -qx $s "$S/passed" 2>/dev/null || { echo "Step $s has to pass first, without a fibre." >&2; exit 1; }
		[ $s != "$step" ] || break
	done
	mark "start $$. $step $minutes"
	trap 'fail "asked to stop"' INT TERM HUP QUIT
	trap broke_off EXIT
	run "$step" "$minutes"
	;;
*)
	sed -n '2,/^$/s/^# \{0,1\}//p' "$0" >&2
	exit 2
	;;
esac
