#!/bin/sh
# Runs tools/phone.sh against a made-up router: files for /proc, /sys, /dev and
# /tmp, and programs that pretend to load modules. Checks that it asks for the
# right words before each step, goes step by step, loads one module at a time,
# stops at every kind of surprise, tells when the power has to be cut, always
# takes everything away, says that the line is off only when the chip has said so,
# and lets no second window disturb it.
#   tests/phone.sh        SHELL_UNDER_TEST=dash or such for another shell
# With the real modules in the real kernel: tests/phone-vm.sh.
set -u
here=$(cd "$(dirname "$0")" && pwd)
sh=${SHELL_UNDER_TEST:-sh}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
OUT=--fibre-and-phone-unplugged
IN=--fibre-unplugged-phone-plugged-in
HV=--high-voltage
failed=0 passed=0
export T sh

# --- the pretended programs ---------------------------------------------------
mkdir "$T/bin" "$T/dir"
cat > "$T/lib" <<'END'
exec 9>&-		# the script's lock, which a second window does not get from it
R=$T/root
H=$R/sys/kernel/debug/mt41p-phone
in_() { grep -q "^$1 " "$R/proc/modules"; }
put() { sed -i "s/^$1=.*/$1=$2/" "$H/regs"; }		# <register> <value>
says() { echo "[    9.0] $*" >> "$R/dev/kmsg"; }
low() { sed -i 's/out hi/out lo/' "$R/sys/kernel/debug/gpio"; }
settle() { # what the nodes would do by now
	[ ! -s "$H/nodes" ] || { echo "nodes $(cat "$H/nodes")" >> "$T/trace"; : > "$H/nodes"; }
}
# the surprise of this run, at its place
surprise() { if [ "$1" = "$(cat "$T/when")" ]; then : > "$T/when"; . "$T/what"; fi; }
other() { PATH=$T/win2:$PATH $sh "$T/dir/phone.sh" "$@" > "$T/out2" 2>&1; echo $? > "$T/rc2"; }
END
cat > "$T/bin/insmod" <<'END'
#!/bin/sh
. "$T/lib"
settle
m=$(basename "$1" .ko); shift
echo "insmod $m${*:+ $*}" >> "$T/trace"
[ "$(cat "$T/refuse")" != "$m" ] || exit 1
echo "$(echo "$m" | tr - _) 16384 0 - Live 0x0" >> "$R/proc/modules"
case $m in
mt41p-phone)
	mkdir -p "$H"
	# what the router had there on 2026-12-28 (tests/fibre-rx.sh)
	printf '%s\n' 0x1fbf0204=0x0f73ffdf 0x1fbf0214=0x00010c12 0x1fbf0220=0x00000001 0x1fbf0268=0x00000000 \
		0x1fa20210=0x00000000 0x1fa20214=0x00000000 0x1fa20218=0x00000000 0x1fa20224=0x00000000 \
		0x1fa201d0=0x00000000 0x1fa20254=0x0008df0e 0x1fa20264=0x00000000 0x1fa202d0=0x00000000 \
		0x1fb00094=0x00000000 0x1fb00830=0x00000000 0x1fb00834=0x00000000 > "$H/regs"
	: > "$H/nodes" ;;
en75xx-isi-spi) put 0x1fa20214 0x00001100; put 0x1fa201d0 0x00000c01; put 0x1fa202d0 0x5681ecd5; put 0x1fb00094 0x00000005 ;;
en75xx-slic-dxs)
	d="en75xx-dxs-fxs dxs-fxs: DXS"
	says "$d ROM: HW 0xc FW 0x2000000, 1 FXS, $(cat "$T/part")"
	case $1 in
	*=identify) says "$d access test passed; no firmware/BBD or linefeed started" ;;
	*=firmware) says "$d firmware test passed; no BBD, PCM activation or linefeed started" ;;
	*=start) says "$d DEV_START test passed; no BBD, PCM activation or linefeed started" ;;
	*=calibrate|*=voice) says "$d line: there can be a voltage on it from now on"; : > "$T/on" ;;
	esac
	case $1 in
	*=calibrate) says "$d BBD accepted: 498 bytes, topology IB12"; says "$d calibration test passed; no PCM activation or linefeed started" ;;
	*=voice) says "$d BBD accepted: 498 bytes, topology IB12"; : > "$R/dev/en75xx-fxs0" ;;
	esac
	[ "$(cat "$R/sys/module/firmware_class/parameters/path")" = "$T/dir/firmware" ] || echo "firmware from elsewhere" >> "$T/trace" ;;
esac
surprise "$m"
END
cat > "$T/bin/rmmod" <<'END'
#!/bin/sh
. "$T/lib"
settle
echo "rmmod $1" >> "$T/trace"
[ "$(cat "$T/stays")" != "$1" ] || exit 1
sed -i "/^$1 /d" "$R/proc/modules"
case $1 in
mt41p_phone) rm -rf "$H" ;;
en75xx_slic_dxs)
	rm -f "$R/dev/en75xx-fxs0"
	# "deaf": the chip does not answer any more. "mute": the driver says nothing at all
	if [ -e "$T/on" ] && [ ! -e "$T/mute" ]; then
		[ -e "$T/deaf" ] && says "en75xx-dxs-fxs dxs-fxs: DXS line: THERE MAY BE VOLTAGE ON IT, the chip has not confirmed that it is off" ||
			says "en75xx-dxs-fxs dxs-fxs: DXS line: off, the chip has confirmed it"
	fi
	rm -f "$T/on" ;;
esac
surprise "rmmod-$1"
END
cat > "$T/bin/sleep" <<'END'
#!/bin/sh
. "$T/lib"
settle
echo x >> "$T/sleeps"
surprise "sleep$(wc -l < "$T/sleeps")"
exit 0
END
cat > "$T/bin/dmesg" <<'END'
#!/bin/sh
cat "$T/root/dev/kmsg"
END
cat > "$T/bin/uname" <<'END'
#!/bin/sh
case $1 in -r) echo 6.18.71 ;; -v) echo "#0 SMP test" ;; esac
END
# it runs until it is told to stop, or a moment
cat > "$T/dir/en75xx-test" <<'END'
#!/bin/sh
. "$T/lib"
echo "test $2${3:+ $3}" >> "$T/trace"
trap 'echo "test stopped" >> "$T/trace"; exit 0' TERM
if [ -e "$T/long" ]; then n=0; while [ $n -lt 100 ]; do PATH=${PATH#"$T/bin:"} sleep 0.1; n=$((n + 1)); done; fi
cat "$T/test-says"
exit "$(cat "$T/test-exit")"
END
mkdir "$T/win2"		# the second window really waits
printf '#!/bin/sh\nPATH=${PATH#"$T/win2:$T/bin:"}; exec sleep 0.2\n' > "$T/win2/sleep"
cat > "$T/dir/en75xx-looptest" <<'END'
#!/bin/sh
. "$T/lib"
echo "loop $2" >> "$T/trace"
echo "before: hook=0 linefeed=1 faults=0"
set -- $(cat "$T/shares")
for v in "as read" byte-swapped pair-swapped pair+byte-swapped; do
	printf '%-18s RMS  5792.6 peak  8192 nonzero 40000/40000 tone share %s\n' "$v" "$1"; shift
done
END
chmod +x "$T"/bin/* "$T/win2/sleep" "$T/dir/en75xx-test" "$T/dir/en75xx-looptest"

cp "$here/../tools/phone.sh" "$T/dir/"
printf '6.18.71\n#0 SMP test\n' > "$T/dir/kernel"
MODS="mt41p-phone en75xx-lec en75xx-pcm en75xx-voice en75xx-isi-spi drv_tapi_dxs en75xx-slic-dxs"
for m in $MODS; do echo "$m" > "$T/dir/$m.ko"; done
printf 'ELF\0DXS line: off, the chip has confirmed it\n\0' > "$T/dir/en75xx-slic-dxs.ko"
sums() { (cd "$T/dir" && rm -f SHA256SUMS && sha256sum -- * > "$T/sums" && mv "$T/sums" SHA256SUMS); }
sums

pin() { printf 'gpiochip0: 32 GPIOs, parent: platform/1fbf0204.gpio, airoha-gpio:\n gpio-0   (                    |reset               ) in  hi ACTIVE LOW\n gpio-16  (                    |pon-tx-disable      ) %s\n' "$1" > "$T/root/sys/kernel/debug/gpio"; }
fresh() {
	rm -rf "$T/root" "$T/on" "$T/deaf" "$T/mute"
	mkdir -p "$T/root/proc" "$T/root/dev" "$T/root/tmp/sysinfo" "$T/root/sbin" "$T/root/sys/kernel/debug" \
		"$T/root/sys/module/firmware_class/parameters"
	echo 'mt7915e 1 0' > "$T/root/proc/modules"
	printf '' > "$T/root/sys/module/firmware_class/parameters/path"
	echo gxgroup,mt41p > "$T/root/tmp/sysinfo/board_name"
	: > "$T/root/sbin/boot-guard"; : > "$T/root/tmp/boot-guard.keep"
	printf '[ 1.0] mt7915e: old: Internal error, before the test\n' > "$T/root/dev/kmsg"
	pin "out hi "
}
again() { fresh; mkdir -p "$T/root/tmp/phone"; printf 'identity\nfirmware\nstart\ncalibrate\nfeed\nhook\nring\n' > "$T/root/tmp/phone/passed"; }

# go <arguments>: rc, out, trace
go() {
	: > "$T/trace"; : > "$T/sleeps"
	p=$T/root/sys/module/firmware_class/parameters/path	# a zero byte ends the text there
	tr -d '\0' < "$p" > "$T/path"; cat "$T/path" > "$p"
	for f in when refuse stays; do [ -f "$T/$f" ] || : > "$T/$f"; done
	[ -f "$T/part" ] || echo PEF31001 > "$T/part"
	[ -f "$T/shares" ] || echo 1.000 0.012 0.480 0.003 > "$T/shares"
	[ -f "$T/test-exit" ] || echo 0 > "$T/test-exit"
	[ -f "$T/test-says" ] || printf 'hook=%s ringing(requested)=0 linefeed(cached)=2\n' on-hook off-hook on-hook > "$T/test-says"
	{ PATH=$T/bin:$PATH PHONE_ROOT=$T/root env --default-signal=INT,TERM,HUP,QUIT,PIPE,TSTP \
		setsid -w $sh "$T/dir/phone.sh" "$@" 2>&1; echo $? > "$T/rc"; } 2>/dev/null |
		if [ -n "${READ_LINES:-}" ]; then head -n "$READ_LINES" > "$T/out"; else cat > "$T/out"; fi
	rc=$(cat "$T/rc")
	rm -f "$T/when" "$T/what" "$T/refuse" "$T/stays" "$T/part" "$T/test-exit" "$T/test-says" "$T/long" "$T/shares"
}
left() { grep -cE '^(en75xx_|drv_tapi_dxs |mt41p_phone )' "$T/root/proc/modules"; }
good() { # <what> <condition...>
	what=$1; shift
	if "$@"; then passed=$((passed + 1)); else failed=$((failed + 1)); echo "FAIL $what (exit $rc)"; sed 's/^/     /' "$T/out" | tail -n 5; fi
}
said() { grep -qF -- "$1" "$T/out"; }
silent() { ! said "$1"; }
nothing() { [ ! -s "$T/trace" ]; }
clean() { [ "$(left)" = 0 ] && [ -z "$(tr -d '\0' < "$T/root/sys/module/firmware_class/parameters/path")" ]; }
# it says that the line is off only if it knows, else it says what to do
warned() { # <what>
	good "$1: exit status 3" [ "$rc" = 3 ]
	good "$1: it warns" said "THERE MAY BE VOLTAGE ON THE PHONE SOCKET, pull the power plug"
	good "$1: not a word of a line that is off" silent "line is off"
	good "$1: not passed" silent "passed"
	good "$1: in the kernel's log" grep -q "^phone: THERE MAY BE VOLTAGE ON THE PHONE SOCKET" "$T/root/dev/kmsg"
}
words() { case $1 in identity|firmware|start) echo $OUT ;; calibrate|feed|sound) echo "$OUT $HV" ;; *) echo "$IN $HV" ;; esac; }

# --- it does nothing without the right words, or on a wrong router --------------
for args in "" "$OUT" "all $OUT" "identity" "identity --yes" "identity $IN" "identity $OUT $HV" "identity $OUT now" \
	"calibrate $OUT" "calibrate $HV" "calibrate $IN $HV" "feed" "feed $OUT" "feed $IN $HV" "sound $OUT" "sound $IN $HV" "hook $OUT $HV" "hook $IN" \
	"ring $OUT $HV" "ring $IN" "ring $HV $IN" "ring $HV"; do
	again
	# shellcheck disable=SC2086
	go $args
	good "refuses: '$args'" [ "$rc" = 2 ]; good "does nothing: '$args'" nothing
done
again; go identity; good "asks for the empty socket" said "out of the phone socket"; good "no word of a voltage" silent "volts"
go calibrate; good "says what can break" said "can"; good "says how much" said "100 volts"
go ring; good "asks for an old phone" said "a plain old phone that may break"
refuses() { good "$1" [ "$rc" = 1 ]; good "$1: nothing done" nothing; }
again; echo nokia,g-2425g > "$T/root/tmp/sysinfo/board_name"; go identity $OUT; refuses "another router"
again; rm "$T/root/tmp/boot-guard.keep"; go identity $OUT; refuses "no boot-guard keep"
again; echo x >> "$T/dir/drv_tapi_dxs.ko"; go identity $OUT; refuses "a damaged module"; echo drv_tapi_dxs > "$T/dir/drv_tapi_dxs.ko"
again; echo "mt41p_fibre 1 0" >> "$T/root/proc/modules"; go identity $OUT; refuses "the fibre test is running"
again; echo old > "$T/dir/en75xx-slic-dxs.ko"; sums; go feed $OUT $HV; refuses "a driver that does not say whether the line is off"
printf 'ELF\0DXS line: off, the chip has confirmed it\n\0' > "$T/dir/en75xx-slic-dxs.ko"; sums
for m in en75xx_pcm drv_tapi_dxs mt41p_phone; do
	again; echo "$m 1 0" >> "$T/root/proc/modules"; go identity $OUT; good "$m is loaded" [ "$rc" = 1 ]
	good "$m is loaded: loads nothing" [ "$(grep -c insmod "$T/trace")" = 0 ]
done
again; pin "out lo "; go identity $OUT; good "pin low at the start" [ "$rc" = 3 ]; good "pin low at the start: nothing done" nothing
again; pin "in  hi "; go check; good "pin is an input" [ "$rc" = 3 ]
fresh; go check; good "check" [ "$rc" = 0 ]; good "check loads nothing" nothing
prev=
for s in identity firmware start calibrate feed sound; do
	fresh; mkdir -p "$T/root/tmp/phone"	# all but the one before
	for p in identity firmware start calibrate feed hook ring; do [ $p = "$prev" ] || echo $p; done > "$T/root/tmp/phone/passed"
	# shellcheck disable=SC2046
	[ -z "$prev" ] || { go $s $(words $s); refuses "$s before $prev"; }
	prev=$s
done
# the sound is not needed for the bell
fresh; mkdir -p "$T/root/tmp/phone"; printf 'identity\nfirmware\nstart\ncalibrate\n' > "$T/root/tmp/phone/passed"
go hook $IN $HV; refuses "hook before feed"
echo feed >> "$T/root/tmp/phone/passed"; go ring $IN $HV; refuses "ring before hook"
go hook $IN $HV; good "hook does not need sound" [ "$rc" = 0 ]

# --- a good run ------------------------------------------------------------------
fresh
for s in identity firmware start calibrate feed sound hook ring; do
	# shellcheck disable=SC2046
	go $s $(words $s)
	good "$s passes" [ "$rc" = 0 ]; good "$s: nothing is left" clean
	case $s in
	identity|firmware|start) good "$s: no voltage" said "all modules are out, no voltage was switched on"; good "$s: and no word of the line" silent "line is off" ;;
	*) good "$s: the line is off, and who says so" said "all modules are out, the chip has confirmed that the line is off" ;;
	esac
	good "$s: no alarm" silent "THERE MAY BE VOLTAGE"
	pcm= loop=
	case $s in
	identity) mode=identify test= ;;
	sound) mode=voice test="loop 6" pcm=" lec_enable=0 alc_enable=0" loop=" test_loop=1" ;;
	feed) mode=voice test="test info" ;;
	hook) mode=voice test="test hook 40" ;;
	ring) mode=voice test="test ring 15" ;;
	*) mode=$s test= ;;
	esac
	cat > "$T/want" <<-END
	insmod mt41p-phone
	insmod en75xx-lec
	nodes bus
	insmod en75xx-pcm$pcm
	insmod en75xx-voice
	insmod en75xx-isi-spi
	insmod drv_tapi_dxs
	nodes line
	insmod en75xx-slic-dxs bringup_mode=$mode$loop
	$test
	rmmod en75xx_slic_dxs
	rmmod drv_tapi_dxs
	rmmod en75xx_isi_spi
	rmmod en75xx_voice
	rmmod en75xx_pcm
	rmmod en75xx_lec
	rmmod mt41p_phone
	END
	sed -i '/^$/d' "$T/want"
	good "$s: the order" cmp -s "$T/want" "$T/trace"
	cmp -s "$T/want" "$T/trace" || diff "$T/want" "$T/trace"
	[ $s != feed ] || good "feed watches for a minute" [ "$(wc -l < "$T/sleeps")" -gt 60 ]
done
good "the kernel's log names each step first" grep -q "^phone: load en75xx-slic-dxs bringup_mode=voice" "$T/root/dev/kmsg"
good "all it says is in the log file" [ "$(grep -vxF -f "$T/root/tmp/phone.log" "$T/out" | wc -l)" = 0 ]
again; printf /lib/other > "$T/root/sys/module/firmware_class/parameters/path"; go identity $OUT
good "the firmware's path is as it was" [ "$(cat "$T/root/sys/module/firmware_class/parameters/path")" = /lib/other ]
# the kernel does not notice it when nothing is written
again; go identity $OUT; good "the firmware's path was empty: one zero byte is written" [ "$(wc -c < "$T/root/sys/module/firmware_class/parameters/path")" = 1 ]

# --- surprises -------------------------------------------------------------------
# stops <exit status> <where> <what>: after a module, or in the n-th pause
stops() {
	again; echo "$3" > "$T/what"; echo "$2" > "$T/when"; go "${STEP:-feed}" $(words "${STEP:-feed}")
	good "stops ($2: $3)" [ "$rc" = "$1" ]; good "not passed ($2: $3)" silent "passed"
	if [ "$1" = 3 ]; then
		good "says so ($2: $3)" said "PULL THE POWER PLUG NOW"
		good "touches nothing any more ($2: $3)" [ "$(grep -c rmmod "$T/trace")" = 0 ]
		good "and in the kernel's log ($2: $3)" grep -q "PULL THE POWER" "$T/root/dev/kmsg"
	else
		good "nothing is left ($2: $3)" clean
	fi
	case $2 in sleep*) ;; *)
		good "loads nothing more ($2: $3)" [ "$(grep '^insmod' "$T/trace" | tail -n 1 | cut -d' ' -f2)" = "$2" ] ;;
	esac
}
for m in $MODS; do
	stops 3 "$m" low
	stops 3 "$m" 'put 0x1fa20214 0x00003100'
	stops 1 "$m" 'says "Internal error: Oops"'
	stops 1 "$m" 'says "en75xx-anything: probe with driver x failed with error -5"'
	again; echo "$m" > "$T/refuse"; go identity $OUT
	good "$m does not load" [ "$rc" = 1 ]; good "$m does not load: nothing is left" clean
done
for t in 1 30; do
	stops 3 sleep$t low
	stops 3 sleep$t 'put 0x1fa20214 0x00003100'		# "pcm2"
	stops 3 sleep$t 'put 0x1fa20214 0x00011100'		# "pcm_spi"
	stops 3 sleep$t 'put 0x1fa20218 0x00000001'		# "pon"
	stops 3 sleep$t 'put 0x1fbf0268 0x00000001'
	stops 3 sleep$t 'put 0x1fbf0220 0x00000000'
	stops 3 sleep$t 'put 0x1fbf0214 0x00000c12'
	stops 3 sleep$t 'put 0x1fbf0204 0x0f72ffdf'
	stops 3 sleep$t 'put 0x1fa20224 0x00010000'
	stops 3 sleep$t ': > "$H/regs"'
	stops 1 sleep$t 'put 0x1fbf0204 0x0773ffdf'		# the WiFi button
	stops 1 sleep$t 'put 0x1fa20214 0x00001000'
	stops 1 sleep$t 'put 0x1fa20214 0x00001101'
	stops 1 sleep$t 'put 0x1fa201d0 0x00000c03'
	stops 1 sleep$t 'put 0x1fa20210 0x00000001'
	stops 1 sleep$t 'put 0x1fb00830 0x00000001'
	stops 1 sleep$t 'put 0x1fb00834 0x00000800'
	stops 1 sleep$t 'put 0x1fb00834 0x00000002'
	stops 1 sleep$t 'put 0x1fb00094 0x00000015'
	stops 1 sleep$t 'says "WARNING: CPU: 0 PID: 1 at kernel/x.c"'
	stops 1 sleep$t 'says "watchdog: CPU0: Watchdog detected hard LOCKUP on cpu 1"'
	stops 1 sleep$t 'says "en75xx-dxs-fxs dxs-fxs: DXS fault event 0x20000001 on channel 0"'
	stops 1 sleep$t ': > "$R/dev/kmsg"'
done
stops 1 mt41p-phone 'put 0x1fbf0204 0x0773ffdf'
stops 1 en75xx-isi-spi 'put 0x1fa20214 0x00000000'
for sig in INT TERM HUP QUIT; do stops 1 sleep20 "kill -$sig \"\$PPID\""; done
good "it says why" said "asked to stop"
for n in 1 5 9 13; do
	again; READ_LINES=$n go feed $OUT $HV
	good "nobody reads after $n lines: it stops" [ "$rc" = 1 ]; good "nobody reads after $n lines: nothing is left" clean
done
for p in PEF32001 PEF31002 unknown; do
	again; echo $p > "$T/part"; go identity $OUT
	good "$p: not this unit's chip" [ "$rc" = 1 ]; good "$p: it says so" said "this is not the PEF31001"; good "$p: nothing is left" clean
done
# a chip that does not come up: nothing in the log says "passed"
again; echo 'sed -i "/passed/d" "$R/dev/kmsg"' > "$T/what"; echo en75xx-slic-dxs > "$T/when"; go identity $OUT
good "the chip does not answer" [ "$rc" = 1 ]; good "it says so" said "did not come up"
again; echo 'rm "$R/dev/en75xx-fxs0"' > "$T/what"; echo en75xx-slic-dxs > "$T/when"; go feed $OUT $HV
good "no line" [ "$rc" = 1 ]; good "no line: nothing is left" clean

# --- the chip dies with the voltage on -----------------------------------------------
# after <step>: nothing starts any more, and "stop" says it again
stays_warned() { # <what>
	good "$1: not remembered as passed" [ "$(wc -l < "$T/root/tmp/phone/passed")" = 7 ]
	good "$1: all modules are out" clean
	go check; good "$1: check says it again" [ "$rc" = 3 ]; good "$1: check says why" said "THERE MAY BE VOLTAGE ON THE PHONE SOCKET"
	go identity $OUT; good "$1: no step starts" [ "$rc" = 3 ]; good "$1: nothing done" nothing
	go stop; warned "$1, then stop"
	: > "$T/root/dev/kmsg"; go stop; warned "$1, then stop, the kernel's log has run over"
}
trouble='says "en75xx-dxs-fxs dxs-fxs: TAPI command 0x7101 failed: 0x2"'
again; echo ': > "$T/deaf"; '"$trouble" > "$T/what"; echo sleep20 > "$T/when"; go feed $OUT $HV
warned "it dies under voltage"; good "it says what it saw" said "the kernel says"; stays_warned "it dies under voltage"
# it dies and nobody notices before the way down
for s in calibrate feed sound hook ring; do
	# shellcheck disable=SC2046
	{ again; echo ': > "$T/deaf"' > "$T/what"; echo en75xx-slic-dxs > "$T/when"; go $s $(words $s); }
	warned "$s, it dies before the way down"; stays_warned "$s, it dies before the way down"
done
again; : > "$T/long"; echo ': > "$T/deaf"' > "$T/what"; echo sleep5 > "$T/when"; go ring $IN $HV; warned "it dies while it rings"
for sig in INT TERM HUP QUIT; do
	again; echo ": > \"\$T/deaf\"; kill -$sig \"\$PPID\"" > "$T/what"; echo sleep20 > "$T/when"; go feed $OUT $HV
	warned "it is dead, and signal $sig"; good "signal $sig: it says why" said "asked to stop"
done
again; READ_LINES=13; echo ': > "$T/deaf"' > "$T/what"; echo en75xx-slic-dxs > "$T/when"; go feed $OUT $HV; READ_LINES=
good "it is dead, and nobody reads" [ "$rc" = 3 ]; good "it is in the log file" grep -q "THERE MAY BE VOLTAGE" "$T/root/tmp/phone.log"
# nobody says anything about the line: that is no good news
again; : > "$T/mute"; go feed $OUT $HV; warned "the driver says nothing"; stays_warned "the driver says nothing"
again; echo ': > "$R/dev/kmsg"' > "$T/what"; echo rmmod-en75xx_slic_dxs > "$T/when"; go feed $OUT $HV; warned "the kernel's log has run over"
# the script itself is killed: "stop" finds out
again; echo 'kill -KILL "$PPID"' > "$T/what"; echo sleep20 > "$T/when"; go feed $OUT $HV; good "killed: the modules stay" [ "$(left)" = 7 ]
go stop; good "killed, then stop" [ "$rc" = 0 ]; good "killed, then stop: it knows" said "the chip has confirmed that the line is off"
again; echo ': > "$T/deaf"; kill -KILL "$PPID"' > "$T/what"; echo sleep20 > "$T/when"; go feed $OUT $HV; go stop; warned "it is dead, the script killed, then stop"
# a module stays: we do not know either
again; echo en75xx_slic_dxs > "$T/stays"; go feed $OUT $HV; warned "the chip's driver does not go"
go stop; good "the chip's driver goes at last" [ "$rc" = 0 ]; good "the chip's driver goes at last: it knows" said "the chip has confirmed that the line is off"
# /tmp is full: no voltage without a note of it
again; echo 'ln -s /dev/full "$R/tmp/phone/voltage"' > "$T/what"; echo drv_tapi_dxs > "$T/when"; go feed $OUT $HV
good "no note of the voltage can be made: it stops" [ "$rc" = 1 ]; good "and the chip gets nothing" [ "$(grep -c "insmod en75xx-slic-dxs" "$T/trace")" = 0 ]
good "no false alarm" silent "THERE MAY BE VOLTAGE"; good "nothing is left" clean
# the laser's pin under voltage: both have to be said
again; echo low > "$T/what"; echo sleep5 > "$T/when"; go feed $OUT $HV
good "pin low under voltage" [ "$rc" = 3 ]; good "it says so" said "PULL THE POWER PLUG NOW"; good "and that the voltage stays on" said "THERE MAY BE VOLTAGE ON THE PHONE SOCKET"
again; echo low > "$T/what"; echo sleep5 > "$T/when"; go identity $OUT
good "pin low without voltage" [ "$rc" = 3 ]; good "no alarm about the socket" silent "THERE MAY BE VOLTAGE"

# --- hook and ringing --------------------------------------------------------------
for l in on-hook off-hook "on-hook off-hook"; do
	# shellcheck disable=SC2086
	{ again; printf 'hook=%s ringing(requested)=0\n' $l > "$T/test-says"; go hook $IN $HV; }
	good "hook: only '$l'" [ "$rc" = 1 ]; good "hook: only '$l': nothing is left" clean
done
again; echo 1 > "$T/test-exit"; echo "SLIC faults=0x2" > "$T/test-says"; go ring $IN $HV
good "the test program fails" [ "$rc" = 1 ]; good "it says why" said "SLIC faults=0x2"
again; : > "$T/long"; echo 'says "BUG: anything"' > "$T/what"; echo sleep5 > "$T/when"; go ring $IN $HV
good "trouble while it rings" [ "$rc" = 1 ]; good "the ringing ends before anything is unloaded" \
	[ "$(grep -A1 "test ring" "$T/trace" | tail -n 1)" = "test stopped" ]
good "trouble while it rings: nothing is left" clean
again; : > "$T/long"; echo low > "$T/what"; echo sleep5 > "$T/when"; go ring $IN $HV
good "the pin goes low while it rings" [ "$rc" = 3 ]

again; echo 0.998 0.012 0.480 0.003 > "$T/shares"; go sound $OUT $HV
good "sound" [ "$rc" = 0 ]; good "sound: it says so" said "comes back as it was sent"
again; echo 0.000 0.000 0.000 0.000 > "$T/shares"; go sound $OUT $HV
good "no sound" [ "$rc" = 1 ]; good "no sound: it says so" said "no sound comes back"; good "no sound: nothing is left" clean
again; echo 0.013 0.487 0.500 0.998 > "$T/shares"; go sound $OUT $HV
good "sound in another order" [ "$rc" = 1 ]; good "it says in which" said "another order: pair+byte-swapped,"

# --- the way down -----------------------------------------------------------------
again; echo low > "$T/what"; echo rmmod-en75xx_isi_spi > "$T/when"; go feed $OUT $HV
good "the pin goes low on the way down" [ "$rc" = 3 ]
again; echo en75xx_pcm > "$T/stays"; go identity $OUT
good "a module does not go: not passed" [ "$rc" = 3 ]; good "it says so" said "STILL LOADED: en75xx_pcm"
fresh; echo en75xx_pcm > "$T/stays"; go identity $OUT
good "nor remembered as passed" [ ! -e "$T/root/tmp/phone/passed" ]
good "and names the voltage" said "VOLTAGE ON THE PHONE SOCKET"
go stop; good "stop does it" [ "$rc" = 0 ]; good "stop: nothing is left" clean

# --- a second window ----------------------------------------------------------------
in_window2() { # <exit status>
	i=0; until [ -s "$T/rc2" ] || [ $i = 300 ]; do sleep 0.1; i=$((i + 1)); done
	[ "$(cat "$T/rc2")" = "$1" ]
}
rm -f "$T/rc2"; again; echo "other check" > "$T/what"; echo sleep7 > "$T/when"; go feed $OUT $HV
good "a second window: it refuses" in_window2 1; good "it says so" grep -q "running already" "$T/out2"
good "the first goes on" [ "$rc" = 0 ]
rm -f "$T/rc2"; again; echo 'other stop & PATH=${PATH#"$T/bin:"} sleep 1' > "$T/what"; echo sleep7 > "$T/when"; go feed $OUT $HV
good "stop from a second window: the first ends by itself" [ "$rc" = 1 ]; good "it says why" said "asked to stop"
good "stop has waited for it" in_window2 0; good "stop from a second window: nothing is left" clean
rm -f "$T/rc2"; again; echo ': > "$T/deaf"; other stop & PATH=${PATH#"$T/bin:"} sleep 1' > "$T/what"; echo sleep7 > "$T/when"; go feed $OUT $HV
warned "stop from a second window, the chip is dead"
good "stop says it, too" in_window2 3; good "stop says what to do" grep -q "THERE MAY BE VOLTAGE ON THE PHONE SOCKET, pull the power plug" "$T/out2"
good "stop does not say that the line is off" [ "$(grep -c "line is off" "$T/out2")" = 0 ]
# a run that hangs and does not listen: "stop" gives up after a minute and says so
again; rm -f "$T/held" "$T/enough"
(trap '' TERM; exec 9>> "$T/root/tmp/phone/lock"; flock 9; : > "$T/held"; i=0; until [ -e "$T/enough" ] || [ $i = 1200 ]; do sleep 0.1; i=$((i + 1)); done) & holder=$!
i=0; until [ -e "$T/held" ] || [ $i = 100 ]; do sleep 0.1; i=$((i + 1)); done
echo $holder > "$T/root/tmp/phone/lock"
go stop; warned "the other run does not end"; good "it has waited a minute" [ "$(wc -l < "$T/sleeps")" = 60 ]
good "and unloads nothing under it" nothing
: > "$T/enough"; wait $holder

if [ $failed = 0 ]; then echo "phone.sh ($sh): $passed checks passed"; else echo "phone.sh ($sh): $failed failed, $passed passed"; fi
[ $failed = 0 ]
