#!/bin/sh
# Runs tools/fibre-rx.sh against a made-up router: files for /proc, /sys and
# /tmp, and programs that pretend to load modules. Checks that it asks for the
# confirmation and for the proof of a power cut, loads one module at a time,
# stops at every kind of surprise, also when its output is lost or a terminal
# ends it, always leaves nothing loaded, lets no second window disturb it, calls no
# run with a fibre a success that had no sync, leaves in the kernel's log what
# it was at when the router froze, and passes a run with resets in the dark only when
# those came. Needs prlimit; root can
# start programs without a limit, so do not run it as root.
#   tests/fibre-rx.sh        SHELL_UNDER_TEST=dash or such for another shell
# The image's own shell, with qemu-arm-static and its unpacked root file system:
#   SHELL_UNDER_TEST="qemu-arm-static -L <root> <root>/bin/busybox sh" tests/fibre-rx.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
sh=${SHELL_UNDER_TEST:-sh}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
YES=--fibre-unplugged-and-power-was-cut
failed=0 passed=0
export T sh

# --- the pretended programs ---------------------------------------------------
mkdir "$T/bin" "$T/dir" "$T/sig" "$T/win2"
cat > "$T/lib" <<'EOF'
PATH=${PATH#"$T/sig:"}	# its "sed" is for the script only
exec 9>&-		# the script's lock, which a second window does not get from it
ulimit -S -f unlimited	# "full" is for the script only
R=$T/root
H=$R/sys/kernel/debug/mt41p-fibre
P=$R/sys/kernel/debug/en7523-xpon-phy
O=$R/sys/bus/i2c/drivers/en7571/0-0070
M=$R/sys/bus/platform/drivers/gpon-rxmon/1fb64000.gpon-rxmon
in_() { grep -q "^$1 " "$R/proc/modules"; }
# put <file> <key> <value>
put() { [ ! -f "$1" ] || sed -i "s/^$2=.*/$2=$3/" "$1"; }
# what the drivers would do by now
settle() {
	if in_ mt41p_fibre; then
		n=$(cat "$H/nodes")
		[ -z "$n" ] || { echo "nodes $n" >> "$T/trace"; echo "$n" >> "$T/on"; : > "$H/nodes"; }
	fi
	if in_ en7571 && grep -qx optics "$T/on" && [ ! -d "$O" ]; then
		mkdir -p "$O"
		printf '%s\n' build=rx-only id=3 revision=3 calibration=1 ddm_on=0 rx_on=0 writes=0 apd_mv=0 \
			rx_los=1 tx_fault=1 tx_light=0 tx_loop=0 tx_bias_code=0 tx_mod_code=0 tx_enabled=0 > "$O/status"
	fi
	if [ -s "$O/ddm_start" ]; then
		echo "ddm_start $(cat "$O/ddm_start")" >> "$T/trace"; rm "$O/ddm_start"
		put "$O/status" ddm_on 1; put "$O/status" writes 9
		printf '%s\n' temperature_mc=41000 voltage_uv=3290000 >> "$O/status"
	fi
	if [ -s "$O/rx_start" ]; then
		v=$(cat "$O/rx_start"); echo "rx_start $v" >> "$T/trace"; rm "$O/rx_start"
		put "$O/status" rx_on "$v"; put "$O/status" apd_mv $((v * 36000))
		# the driver takes the 0 although the chip does not
		[ "$v" = 1 ] || [ ! -e "$T/deaf" ] || echo "$stuck" >> "$R/dev/kmsg"
	fi
	if in_ gpon_rxmon && grep -qx monitor "$T/on" && [ ! -d "$M" ]; then
		mkdir -p "$M"
		s=O2; case $(cat "$T/mac") in mac=0*) s=off ;; esac
		printf '%s\n' tx_disable_gpio=asserted halted=0 phy_powered=1 phy_ready=0 sync=0 ds_frames=0 ploam_total=0 \
			us_mac_bursts=0 us_mac_gem=0 us_phy_frames=0 us_phy_bursts=0 mac_state=$s > "$M/status"
		case $(cat "$T/mac") in *test_dark_pulse_ms=*) echo test_dark_pulses=0 >> "$M/status" ;; esac
		put "$H/regs" 0x1fb00070 0x00000000; put "$H/regs" 0x1fb00830 0x00000000
		put "$H/regs" 0x1fb0092c 0x00000000
		grep -q 0x1fb00860=0xdeadbeef "$H/regs" || put "$H/regs" 0x1fb00860 0x00000000
		[ $s = off ] || put "$H/regs" 0x1fb00834 0x00000000
		set14f=0x0000014f; [ "$(cat "$T/wire")" != rx_sd_inv=0 ] || set14f=0x0000010f
		printf '%s\n' 0x1faf0130=0x00000000 0x1faf0138=$set14f 0x1faf05e0=0x00000001 \
			0x1faf0424=0x00000000 0x1faf0434=0x00000000 0x1faf0438=0x00000000 0x1faf4244=0x00000000 > "$P"
	fi
	[ ! -e "$T/frames" ] || put "$M/status" ds_frames "$(($(sed -n 's/^ds_frames=//p' "$M/status") + 8000))"
	true
}
stuck="[ 9.0] en7571 0-0070: could not switch the photodiode bias off"
# From now on nothing the script writes gets into a file, as when something fills
# /tmp all the time; and it can start no program any more.
full() { prlimit --pid "$PPID" --fsize=0:; }
no_programs() { prlimit --pid "$PPID" --nproc=1:; }
# the surprise of this run, at its place
surprise() { if [ "$1" = "$(cat "$T/when")" ]; then . "$T/what"; rm -f "$T/when"; : > "$T/when"; fi; }
# other <arguments>: the same script in a second window
other() {
	PATH=$T/win2:$PATH $sh "$T/dir/fibre-rx.sh" "$@" > "$T/out2" 2>&1
	echo $? > "$T/rc2"
}
EOF
cat > "$T/win2/sleep" <<'EOF'
#!/bin/sh
PATH=${PATH#"$T/win2:$T/bin:"}; exec sleep 0.2
EOF
# A terminal sends its signal to the script and to all that it runs just then.
# Here that is while the n-th "sed" of the script runs, of those that ask for
# this key: "n signal key" in $T/group. With the signal "nonsense" it gives a value
# no shell can calculate with, and the shell gives up.
cat > "$T/sig/sed" <<'EOF'
#!/bin/sh
PATH=${PATH#"$T/sig:"}
read -r n sig key < "$T/group"
case $* in *"$key"*)
	echo x >> "$T/seds"
	[ "$(wc -l < "$T/seds")" != "$n" ] || case $sig in
		nonsense) echo "1 1"; exit ;;
		*) kill -"$sig" 0 ;;
		esac ;;
esac
exec sed "$@"
EOF
cat > "$T/bin/insmod" <<'EOF'
#!/bin/sh
. "$T/lib"
settle
m=$(basename "$1" .ko); shift
echo "insmod $m${*:+ $*}" >> "$T/trace"
[ "$(cat "$T/refuse")" != "$m" ] || exit 1
echo "$(echo "$m" | tr - _) 16384 0 - Live 0x0" >> "$R/proc/modules"
case $m in
mt41p-fibre)
	mkdir -p "$H"
	printf '%s\n' 0x1fbf0204=0x00010000 0x1fbf0214=0x00010402 0x1fbf0220=0x00000001 0x1fbf0268=0x00000000 \
		0x1fa20210=0x00000003 0x1fa20214=0x00002000 0x1fa20218=0x00000000 0x1fa20224=0x00000000 \
		0x1fa20254=0x00080000 0x1fb00070=0x00000001 0x1fb00830=0x00000001 0x1fb00834=0x80000000 \
		0x1fb00860="$(cat "$T/ssr" 2>/dev/null || echo 0x00000400)" 0x1fb0092c=0x00000004 > "$H/regs"
	# what the router had there on 2026-12-28, after U-Boot and our image
	[ ! -e "$T/real" ] || printf '%s\n' 0x1fbf0204=0x0f73ffdf 0x1fbf0214=0x00010c12 0x1fbf0220=0x00000001 0x1fbf0268=0x00000000 \
		0x1fa20210=0x00000000 0x1fa20214=0x00000000 0x1fa20218=0x00000000 0x1fa20224=0x00000000 \
		0x1fa20254=0x0008df0e 0x1fb00070=0x00000006 0x1fb00830=0x00000000 0x1fb00834=0x00000000 \
		0x1fb00860=0xdeadbeef 0x1fb0092c=0x00000000 > "$H/regs"
	: > "$H/nodes" ;;
phy-airoha-xpon-en7523) echo off > "$P" ;;
gpon-rxmon) echo "$*" > "$T/mac" ;;
phy-airoha-xpon) echo "$*" > "$T/wire" ;;
esac
surprise "$m"
EOF
cat > "$T/bin/rmmod" <<'EOF'
#!/bin/sh
. "$T/lib"
settle
echo "rmmod $1" >> "$T/trace"
# somebody is impatient while everything goes down
[ ! -e "$T/again" ] || kill -"$(cat "$T/again")" "$PPID"
[ "$(cat "$T/stays")" != "$1" ] || exit 1
sed -i "/^$1 /d" "$R/proc/modules"
case $1 in en7571) rm -rf "$O" ;; phy_airoha_xpon_en7523) rm -f "$P" ;; gpon_rxmon) rm -rf "$M" ;; mt41p_fibre) rm -rf "$H" ;; esac
EOF
cat > "$T/bin/sleep" <<'EOF'
#!/bin/sh
. "$T/lib"
settle
echo x >> "$T/sleeps"
surprise "sleep$(wc -l < "$T/sleeps")"
[ ! -s "$T/kill" ] || { kill -"$(cat "$T/kill")" "$PPID"; : > "$T/kill"; }
exit 0
EOF
# The script lets it read a file for so long, and it says how often it could. Meanwhile
# the monitor has reset the PHY's receiver, once in a second.
cat > "$T/bin/timeout" <<'EOF'
#!/bin/sh
. "$T/lib"
settle
echo "$5" >> "$T/read"
[ ! -e "$5" ] || [ -e "$T/no_reads" ] || echo 900
[ -e "$T/no_pulses" ] || put "$M/status" test_dark_pulses "$(($(sed -n 's/^test_dark_pulses=//p' "$M/status") + $1))"
echo x >> "$T/sleeps"
surprise "sleep$(wc -l < "$T/sleeps")"
[ ! -s "$T/kill" ] || { kill -"$(cat "$T/kill")" "$(cat "$R/tmp/fibre-rx/lock")"; : > "$T/kill"; }
exit 143
EOF
cat > "$T/bin/dmesg" <<'EOF'
#!/bin/sh
cat "$T/root/dev/kmsg"
[ ! -e "$T/cut" ]	# it has not come to its end
EOF
cat > "$T/bin/uname" <<'EOF'
#!/bin/sh
case $1 in -r) echo 6.18.71 ;; -v) echo "#0 SMP test" ;; esac
EOF
chmod +x "$T"/bin/* "$T/sig/sed" "$T/win2/sleep"

cp "$here/../tools/fibre-rx.sh" "$T/dir/"
printf '6.18.71\n#0 SMP test\n' > "$T/dir/kernel"
for m in mt41p-fibre i2c-en7528-sif optical_frontend en7571 phy-airoha-xpon phy-airoha-xpon-en7523 gpon-rxmon; do
	echo "$m" > "$T/dir/$m.ko"
done
(cd "$T/dir" && sha256sum -- * > "$T/sums" && mv "$T/sums" SHA256SUMS)

fresh() {
	rm -rf "$T/root"
	mkdir -p "$T/root/proc" "$T/root/dev" "$T/root/tmp/sysinfo" "$T/root/sbin" "$T/root/sys/kernel/debug" \
		"$T/root/sys/fs/pstore" "$T/root/sys/module/pstore/parameters"
	# as after a start of the image that a power cut came before
	printf 'i2c_dev 1 0\ni2c_core 1 1 i2c_dev\nhwmon 1 0\nmt7915e 1 0\nphy_airoha_usb 1 0\n' > "$T/root/proc/modules"
	echo "pstore /sys/fs/pstore pstore rw,nosuid,nodev,noexec,noatime 0 0" > "$T/root/proc/mounts"
	echo ramoops > "$T/root/sys/module/pstore/parameters/backend"
	echo gxgroup,mt41p > "$T/root/tmp/sysinfo/board_name"
	: > "$T/root/sbin/boot-guard"; : > "$T/root/tmp/boot-guard.keep"; : > "$T/root/tmp/boot-guard.pid"
	printf '[ 1.0] mt7915e: old: Internal error, before the test\n' > "$T/root/dev/kmsg"
	pin "out hi "
}
pin() { printf 'gpiochip0: 32 GPIOs, parent: platform/1fbf0204.gpio, airoha-gpio:\n gpio-0   (                    |reset               ) in  hi ACTIVE LOW\n gpio-16  (                    |pon-tx-disable      ) %s\n' "$1" > "$T/root/sys/kernel/debug/gpio"; }

# go <arguments>: rc, out, trace
# with READ_LINES=n whoever reads the output goes away after n lines
go() {
	: > "$T/trace"; : > "$T/on"; : > "$T/sleeps"; : > "$T/kill"; : > "$T/seds"; : > "$T/read"; rm -f "$T/frames"
	wrap=; [ ! -f "$T/group" ] || wrap=$T/sig:
	for f in when refuse stays; do [ -f "$T/$f" ] || : > "$T/$f"; done
	# the script writes to /dev/kmsg: a file here, so it has to append
	# A session of its own, as in a terminal. No shell can catch a signal that
	# was ignored when it started, so what our caller ignores must not get there.
	{ PATH=$wrap$T/bin:$PATH FIBRE_RX_ROOT=$T/root FIBRE_RX_PAUSE=60 \
		env --default-signal=INT,TERM,HUP,QUIT,PIPE,TSTP --ignore-signal=XFSZ setsid -w ${JOB:-} $sh "$T/dir/fibre-rx.sh" "$@" 2>&1; echo $? > "$T/rc"; } 2>/dev/null |
		if [ -n "${READ_LINES:-}" ]; then head -n "$READ_LINES" > "$T/out"; else cat > "$T/out"; fi
	rc=$(cat "$T/rc")
	rm -f "$T/when" "$T/refuse" "$T/stays" "$T/again" "$T/group" "$T/deaf" "$T/cut" "$T/no_pulses" "$T/no_reads"
}
left() { grep -cE '^(mt41p_fibre|i2c_en7528_sif|optical_frontend|en7571|phy_airoha_xpon|phy_airoha_xpon_en7523|gpon_rxmon) ' "$T/root/proc/modules"; }
# good <what> <condition...>
good() {
	what=$1; shift
	if "$@"; then passed=$((passed + 1)); else failed=$((failed + 1)); echo "FAIL $what (exit $rc)"; sed 's/^/     /' "$T/out" | tail -n 5; fi
}
said() { grep -qF -- "$1" "$T/out"; }
silent() { ! said "$1"; }
logged() { grep -qF -- "$1" "$T/root/tmp/fibre-rx.log"; }
nothing() { [ ! -s "$T/trace" ]; }

# --- it does nothing without the long word, or on a wrong router ---------------
for args in "optics" "mac" "optics 5" "optics --yes" "optics 5 --fibre-unplugged" "optics x $YES" "optics $YES now" \
	"optics $YES --fibre-goes-in-later" "apd 5 $YES" "" "all $YES" "$YES" "optics 0 $YES" "optics 61 $YES" \
	"optics 08 $YES" "signal 5" "signal $YES now" "pulse 5" "pulse 61 $YES" "pulse $YES --fibre-goes-in-later" \
	"pulse 5 $YES --fibre-goes-in-later" "pulse-mac 5 $YES --fibre-goes-in-later"; do
	fresh
	# shellcheck disable=SC2086
	go $args
	good "refuses: '$args'" [ $rc = 2 ]
	good "does nothing: '$args'" nothing
done
refuses() { good "$1" [ $rc = 1 ]; good "$1: nothing done" nothing; }
fresh; echo nokia,g-2425g > "$T/root/tmp/sysinfo/board_name"; go optics $YES; refuses "another router"
fresh; rm "$T/root/tmp/boot-guard.keep"; go optics $YES; refuses "no boot-guard keep"
# an image that can write the boot flags leaves no such file: the start was found good
fresh; rm "$T/root/tmp/boot-guard.keep" "$T/root/tmp/boot-guard.pid"; go optics $YES; good "a start that was found good" [ $rc = 0 ]
fresh; echo x >> "$T/dir/en7571.ko"; go optics $YES; refuses "a damaged module"; echo en7571 > "$T/dir/en7571.ko"
for a in "check" "optics $YES"; do
	# shellcheck disable=SC2086
	{ fresh; : > "$T/root/sys/fs/pstore/console-ramoops-0"; go $a; refuses "a restart and no power cut ($a)"
	fresh; : > "$T/root/proc/mounts"; go $a; refuses "no pstore to tell a power cut by ($a)"; }
	good "it says so ($a)" said "power cut"
	# the directory is there and empty, but nothing would ever be in it
	# shellcheck disable=SC2086
	{ fresh; echo "(null)" > "$T/root/sys/module/pstore/parameters/backend"; go $a; refuses "no driver for the log ($a)"; }
done
for m in en7571_laser gpon_onu phy_airoha_xpon_onu spi pcm1 phy en7571; do
	fresh; echo "$m 1 0" >> "$T/root/proc/modules"; go optics $YES; good "$m is loaded" [ $rc = 1 ]
	good "$m is loaded: loads nothing" [ "$(grep -c insmod "$T/trace")" = 0 ]
done
fresh; go ddm $YES; refuses "ddm before optics"
fresh; go mac 1 $YES --fibre-goes-in-later; refuses "a fibre before the MAC has passed"
fresh; printf 'optics\nddm\napd\nphy\n' > "$T/passed4"; mkdir -p "$T/root/tmp/fibre-rx"
cp "$T/passed4" "$T/root/tmp/fibre-rx/passed"; go signal 1 $YES; refuses "signal before mac"
fresh; pin "out lo "; go optics $YES; good "pin low at the start" [ $rc = 3 ]; good "pin low at the start: nothing done" nothing
fresh; go check; good "check, i2c_dev is there as in the image" [ $rc = 0 ]; good "check loads nothing" nothing

# --- a good run ------------------------------------------------------------------
fresh
for s in optics ddm apd phy mac; do
	m=2; [ $s != apd ] || m=10
	go $s $m $YES
	good "$s passes" [ $rc = 0 ]
	good "$s: nothing is left" [ "$(left)" = 0 ]
	good "$s: no word of a fibre to pull" silent "PULL THE FIBRE OUT"
	# the image has i2c_dev loaded: it goes, and before the bus comes
	[ $s != optics ] || good "i2c_dev goes first" [ "$(head -n 3 "$T/trace" | tr '\n' ,)" = \
		"insmod mt41p-fibre,rmmod i2c_dev,insmod i2c-en7528-sif," ]
done
good "all it says is in the log file" [ "$(grep -vxF -f "$T/root/tmp/fibre-rx.log" "$T/out" | wc -l)" = 0 ]
cat > "$T/want" <<'EOF'
insmod mt41p-fibre
insmod i2c-en7528-sif
insmod optical_frontend
nodes optics
insmod en7571
ddm_start 1
rx_start 1
insmod phy-airoha-xpon
insmod phy-airoha-xpon-en7523
nodes phy
insmod gpon-rxmon mac=0
nodes monitor
rmmod gpon_rxmon
insmod gpon-rxmon mac=1
rx_start 0
rmmod gpon_rxmon
rmmod phy_airoha_xpon_en7523
rmmod phy_airoha_xpon
rmmod en7571
rmmod optical_frontend
rmmod i2c_en7528_sif
rmmod mt41p_fibre
EOF
good "the order of the steps" cmp -s "$T/want" "$T/trace"
cmp -s "$T/want" "$T/trace" || diff "$T/want" "$T/trace"
cp -r "$T/root" "$T/all-passed"
again() { rm -rf "$T/root"; cp -r "$T/all-passed" "$T/root"; }

# --- with a fibre ------------------------------------------------------------------
# plug <what the chips say then>: in the 9th pause, into a step that may have it
plug() { again; echo "$2" > "$T/what"; echo sleep9 > "$T/when"; go "$1" 10 $YES --fibre-goes-in-later; }
light='put "$O/status" rx_los 0'
sync='put "$M/status" phy_ready 1; put "$M/status" sync 1; put "$P" 0x1faf0130 0x00180000; put "$P" 0x1faf05e0 0x00000000'
nosync() { # <what>: that must not look like a success
	good "$1: exit 4" [ $rc = 4 ]; good "$1: nothing is left" [ "$(left)" = 0 ]
	good "$1: no success" silent passed; good "$1: not called sync" silent "the frames count up"
	good "$1: the fibre comes out" said "PULL THE FIBRE OUT"
}
plug mac "$light; $sync; : > \"\$T/frames\""
good "sync and frames are a success" [ $rc = 0 ]; good "it says so" said "SYNC, and the frames count up"
good "it says when the fibre may go in" said "NOW the fibre"
good "and when it has to come out, last of all" [ "$(tail -n 2 "$T/out" | grep -c 'PULL THE FIBRE OUT\|next start is the stock')" = 2 ]
plug mac "$light"; nosync "light, but no signal at the PHY"
good "it shows LOS and the state" said "light: yes - nW, PHY: LOS 1, state 0, ready 0, sync 0"
good "it says what is next" said "the step signal"; good "it names the pin group" said 'group "pon"'
plug mac "$light; $sync"; nosync "sync without frames"; good "it says so" said "NO FRAMES"
plug mac "$light; put \"\$P\" 0x1faf0130 0x000c0000; put \"\$P\" 0x1faf05e0 0x00000000"
nosync "a signal, but no lock"; good "it says so" said "does not lock"; good "state 3" said "LOS 0, state 3"
plug mac ":"; nosync "no light"; good "it says so" said "sees no light"
again; echo "$light" > "$T/what"; echo sleep9 > "$T/when"; go mac 10 $YES
good "light without the word stops it" [ $rc = 1 ]; good "light: nothing is left" [ "$(left)" = 0 ]
good "light without the word: a fibre is in, it has to come out" said "PULL THE FIBRE OUT"
# a fibre that stays in after its run: the next one cannot see it before the bias is on
plug mac "$light; $sync; : > \"\$T/frames\""
echo "$light" > "$T/what"; echo sleep4 > "$T/when"; go mac 10 $YES
good "the fibre is still in" [ $rc = 1 ]; good "it says so in plain words" said "LIGHT ARRIVES"
good "still in: the fibre comes out" said "PULL THE FIBRE OUT"
go stop; good "still in: stop says it again" said "PULL THE FIBRE OUT"
echo en7571 > "$T/refuse"; go mac 10 $YES
good "stopped before it could look for light: the fibre comes out" said "PULL THE FIBRE OUT"

# step 9 of the plan, as notes/fibre.md has it: from a new start to the fibre
fresh
sed -n '/^9\. \*\*/,/^10\. /p' "$here/../notes/fibre.md" | grep -o '`[a-z]* [0-9]*`' | tr -d '`' > "$T/plan"
good "the plan has commands" [ -s "$T/plan" ]
while read -r s m; do
	set -- "$s" "$m" $YES
	if [ "$(tail -n 1 "$T/plan")" = "$s $m" ]; then
		set -- "$@" --fibre-goes-in-later
		echo "$light; $sync; : > \"\$T/frames\"" > "$T/what"; echo sleep9 > "$T/when"
	fi
	go "$@" < /dev/null
	good "the plan, step 9: $1 $2" [ "$rc" = 0 ]
done < "$T/plan"
good "the plan, step 9: ends with a fibre" said "SYNC, and the frames count up"

# the signal wire the other way round: first without a fibre, too
again; go signal 2 $YES --fibre-goes-in-later; refuses "signal with a fibre before it passed without"
again; go signal 2 $YES; good "signal passes" [ $rc = 0 ]; good "signal: nothing is left" [ "$(left)" = 0 ]
sed 's/^insmod phy-airoha-xpon$/& rx_sd_inv=0/' "$T/want" > "$T/want2"
good "signal is mac with one parameter" cmp -s "$T/want2" "$T/trace"
again; echo signal >> "$T/root/tmp/fibre-rx/passed"; echo "$light" > "$T/what"; echo sleep9 > "$T/when"
go signal 10 $YES --fibre-goes-in-later
nosync "signal, still nothing"; good "it does not send round in circles" silent "the step signal"
again; echo signal >> "$T/root/tmp/fibre-rx/passed"; echo sleep9 > "$T/when"
echo "$light; put \"\$P\" 0x1faf0130 0x000c0000; put \"\$P\" 0x1faf05e0 0x00000000" > "$T/what"
go signal 10 $YES --fibre-goes-in-later
nosync "signal, LOS gone"; good "that is not called light" said "says nothing about the light"

# --- resets in the dark ----------------------------------------------------------------
# passed <steps>: a router where these have passed
passed() { again; printf '%s\n' "$@" > "$T/root/tmp/fibre-rx/passed"; }
passed optics ddm apd; go pulse 2 $YES; refuses "pulse before phy"
passed optics ddm apd phy; go pulse-mac 2 $YES; refuses "pulse-mac before mac"
passed optics ddm apd phy mac; go pulse-mac 2 $YES; refuses "pulse-mac before pulse"; good "it says so" said "Step pulse has to"
# the same modules and checks as phy and mac, and the switch
for a in "phy pulse $T/root/sys/kernel/debug/en7523-xpon-phy" \
	"mac pulse-mac $T/root/sys/bus/platform/drivers/gpon-rxmon/1fb64000.gpon-rxmon/status"; do
	# shellcheck disable=SC2086
	set -- $a
	passed optics ddm apd phy mac; [ $2 = pulse ] || echo pulse >> "$T/root/tmp/fibre-rx/passed"
	go $1 3 $YES
	good "$1: no switch, and nothing reads all the time" eval '! grep -q test_dark "$T/trace" && [ ! -s "$T/read" ] && [ -s "$T/trace" ]'
	sed 's/^insmod gpon-rxmon mac=.$/& test_dark_pulse_ms=1000/' "$T/trace" > "$T/want3"
	go $2 3 $YES
	good "$2 passes" [ $rc = 0 ]; good "$2: nothing is left" [ "$(left)" = 0 ]
	good "$2 is $1 with one parameter" cmp -s "$T/want3" "$T/trace"
	good "$2 reads all the time" [ "$(uniq -c "$T/read" | tr -s ' ')" = " 3 $3" ]
	good "$2 says how often" said "step $2 passed without a fibre: 180 resets of the receiver in the dark, 2700 reads meanwhile"
	good "$2: each look says it, too" said ", 120 resets, 1800 reads"
	good "$2 is remembered" grep -qx "$2" "$T/root/tmp/fibre-rx/passed"
done
# in the order in which notes/fibre.md has them, after phy has passed
passed optics ddm apd phy
sed -n '/^## Resets in the dark/,/^To be seen/p' "$here/../notes/fibre.md" | grep '^[1-9]\. ' | grep -o '`[a-z-]* [0-9]*`' | tr -d '`' > "$T/plan"
good "the notes have the commands" [ "$(grep -c pulse "$T/plan")" -ge 2 ]
while read -r s m; do
	go "$s" "$m" $YES < /dev/null
	good "resets in the dark, as in the notes: $s $m" [ "$rc" = 0 ]
done < "$T/plan"
# pulses <step> <where> <what> <what it says>: that must not pass
pulses() {
	passed optics ddm apd phy mac; [ "$1" = pulse ] || echo pulse >> "$T/root/tmp/fibre-rx/passed"
	echo "$3" > "$T/what"; echo "$2" > "$T/when"; go "$1" 3 $YES
	good "$1 stops ($2: $3)" [ $rc = "${5:-1}" ]; good "$1 says why ($2: $3)" said "$4"
	good "$1: not passed ($2: $3)" eval 'silent passed && ! grep -qx "$1" "$T/root/tmp/fibre-rx/passed"'
	[ "${5:-1}" = 3 ] || good "$1: nothing is left ($2: $3)" [ "$(left)" = 0 ]
}
# (the first pause of the watch is no. 7, and no. 8 with the MAC)
for a in "pulse 7" "pulse-mac 8"; do
	# shellcheck disable=SC2086
	set -- $a
	pulses $1 sleep1 ': > "$T/no_pulses"' "no reset of the PHY's receiver since the last look, 0 in all"
	pulses $1 sleep$2 ': > "$T/no_pulses"' "no reset of the PHY's receiver since the last look, 60 in all"
	pulses $1 sleep1 ': > "$T/no_reads"' "nothing was read"
	pulses $1 sleep$2 ': > "$T/no_reads"' "nothing was read"
	pulses $1 sleep$2 "$light" "LIGHT ARRIVES"; good "$1 and light: the fibre comes out" said "PULL THE FIBRE OUT"
	pulses $1 sleep$2 'put "$M/status" halted 1' "monitor: halted"
	pulses $1 sleep$2 'put "$P" 0x1faf0438 0x00000001' "of what it sends"
	pulses $1 sleep$2 'rm "$M/status"' "the monitor does not run"
	pulses $1 sleep$2 'echo TERM > "$T/kill"' "asked to stop"
	pulses $1 sleep$2 'sed -i "s/out hi/out lo/" "$R/sys/kernel/debug/gpio"' "PULL THE POWER PLUG NOW" 3
done

# a stop with the fibre in: it has to come out, too
again; echo 'put "$M/status" halted 1' > "$T/what"; echo sleep9 > "$T/when"; go mac 10 $YES --fibre-goes-in-later
good "trouble with the fibre in" [ $rc = 1 ]; good "the fibre comes out" said "PULL THE FIBRE OUT"
go stop; good "stop says it again" said "PULL THE FIBRE OUT"
go mac 1 $YES; good "without a fibre no more" silent "PULL THE FIBRE OUT"

# --- the output is lost ---------------------------------------------------------------
for n in 1 5 12 20 26 30; do
	again; READ_LINES=$n go mac 10 $YES
	good "nobody reads after $n lines: it stops" [ "$rc" = 1 ]
	good "nobody reads after $n lines: nothing is left" [ "$(left)" = 0 ]
	good "nobody reads after $n lines: the bias is off" eval '! grep -q "^rx_start 1" "$T/trace" || grep -q "^rx_start 0" "$T/trace"'
	good "nobody reads after $n lines: the log file has it" logged "all modules are out"
done
again; echo 'sed -i "s/out hi/out lo/" "$R/sys/kernel/debug/gpio"' > "$T/what"; echo sleep7 > "$T/when"
READ_LINES=24 go mac 10 $YES
good "danger and nobody reads: exit 3 or stopped before" [ "$rc" = 3 ] || [ "$rc" = 1 ]

# --- surprises -------------------------------------------------------------------
# stops <exit status> <where> <what>: after a module, or in the n-th pause
stops() {
	again; echo "$3" > "$T/what"; echo "$2" > "$T/when"; go mac 3 $YES
	good "stops ($2: $3)" [ $rc = "$1" ]
	if [ "$1" = 3 ]; then
		good "says so ($2: $3)" said "PULL THE POWER PLUG NOW"
		good "and the fibre before the next start ($2: $3)" said "take the fibre out and put the caps on, BEFORE"
		good "and in the log file ($2: $3)" logged "PULL THE POWER PLUG NOW"
	else
		good "nothing is left ($2: $3)" [ "$(left)" = 0 ]
	fi
	case $2 in sleep*) ;; *)
		good "loads nothing more ($2: $3)" [ "$(grep '^insmod' "$T/trace" | tail -n 1 | cut -d' ' -f2)" = "$2" ] ;;
	esac
}
low='sed -i "s/out hi/out lo/" "$R/sys/kernel/debug/gpio"'
for m in mt41p-fibre i2c-en7528-sif optical_frontend en7571 phy-airoha-xpon phy-airoha-xpon-en7523 gpon-rxmon; do
	stops 3 $m "$low"
	stops 1 $m 'echo "[ 9.0] en7571 0-0070: Internal error: Oops" >> "$R/dev/kmsg"'
	again; echo $m > "$T/refuse"; go mac 1 $YES
	good "$m does not load" [ $rc = 1 ]; good "$m does not load: nothing is left" [ "$(left)" = 0 ]
done
for t in 1 6 9; do
	stops 3 sleep$t "$low"
	stops 3 sleep$t 'put "$H/regs" 0x1fa20218 0x00000001'
	stops 3 sleep$t 'put "$H/regs" 0x1fbf0268 0x00000001'
	stops 3 sleep$t 'put "$H/regs" 0x1fbf0220 0x00000000'
	stops 3 sleep$t 'put "$H/regs" 0x1fbf0220 0x00000003'
	stops 3 sleep$t 'put "$H/regs" 0x1fbf0214 0x00000402'
	stops 3 sleep$t 'put "$H/regs" 0x1fbf0204 0x00000000'
	stops 3 sleep$t 'put "$H/regs" 0x1fa20224 0x00010000'
	stops 3 sleep$t ': > "$H/regs"'
	stops 3 sleep$t 'sed -i /0x1fa20218/d "$H/regs"'
	stops 1 sleep$t 'put "$H/regs" 0x1fa20214 0x00000000'
	stops 1 sleep$t 'echo "i2c_dev 1 0" >> "$R/proc/modules"'
	stops 1 sleep$t 'echo "en7571_laser 1 0" >> "$R/proc/modules"'
	stops 1 sleep$t 'echo "[ 9.0] BUG: anything" >> "$R/dev/kmsg"'
	stops 1 sleep$t 'echo "[ 9.0] watchdog: CPU0: Watchdog detected hard LOCKUP on cpu 1" >> "$R/dev/kmsg"'
	stops 1 sleep$t 'echo "[ 9.0] en7523-scu: no answer from the peripheral bus at 0x1faf0434" >> "$R/dev/kmsg"'
	stops 1 sleep$t 'echo "[ 9.0] airoha-en7523-xpon-phy 1faf0000.pon-phy: register 0x424 does not answer: not written" >> "$R/dev/kmsg"'
	stops 1 sleep$t 'echo "[ 9.0] i2c-mt7621 1fbf8000.i2c: timed out" >> "$R/dev/kmsg"'
	stops 1 sleep$t ': > "$R/dev/kmsg"'
done
for t in 2 9; do
	for k in tx_light tx_loop tx_bias_code tx_mod_code tx_enabled; do stops 1 sleep$t "put \"\$O/status\" $k 1"; done
	stops 1 sleep$t 'sed -i /tx_light/d "$O/status"'
	stops 1 sleep$t 'put "$O/status" build laser'
	stops 1 sleep$t 'rm "$O/status"'
done
stops 1 sleep2 'put "$O/status" writes 1'
stops 1 sleep2 'put "$O/status" id 2'
stops 1 sleep2 'put "$O/status" calibration 0'
stops 1 sleep2 'put "$O/status" apd_mv 100'
stops 1 sleep3 'put "$O/status" voltage_uv 2900000'
stops 1 sleep3 'put "$O/status" temperature_mc 120000'
stops 1 sleep4 'put "$O/status" apd_mv 50000'
stops 1 sleep4 'put "$O/status" apd_mv 0'
stops 1 sleep4 'put "$O/status" rx_los 0'
stops 1 sleep6 'echo test_dark_pulses=5 >> "$M/status"'	# only the pulse steps have that switch on
for k in us_mac_bursts us_mac_gem us_phy_frames us_phy_bursts halted; do
	stops 1 sleep6 "put \"\$M/status\" $k 1"
	stops 1 sleep9 "put \"\$M/status\" $k 1"
done
stops 1 sleep6 'put "$M/status" mac_state O2'
stops 1 sleep7 'put "$M/status" mac_state O3'
stops 1 sleep7 'put "$M/status" tx_disable_gpio NOT-ASSERTED'
stops 1 sleep7 'rm "$M/status"'
stops 1 sleep7 'put "$H/regs" 0x1fb00070 0x00000008'
stops 1 sleep7 'put "$H/regs" 0x1fb00830 0x00000002'
stops 1 sleep7 'put "$H/regs" 0x1fb00860 0x00000001'
stops 1 sleep7 'put "$H/regs" 0x1fb0092c 0x00000008'
stops 1 sleep6 'put "$H/regs" 0x1fb00834 0x00000000'
stops 3 sleep7 'put "$P" 0x1faf4244 0x30000000'
for kv in "0x1faf0424 0xdeadbeef" "0x1faf0424 0xffffffff" "0x1faf0424 0x00000004" "0x1faf0434 0x00000001" "0x1faf0434 0xdeadbeef" \
	"0x1faf0438 0x00000005" "0x1faf0438 0xffffffff" "0x1faf0138 0x00000000"; do stops 1 sleep7 "put \"\$P\" $kv"; done
good "it shows the PHY's registers" said "the PHY's registers: 0x1faf0130=0x"
for k in 0x1faf05e0 0x1faf0434 0x1faf0438; do stops 1 sleep7 "sed -i /$k/d \"\$P\""; done
stops 1 mt41p-fibre 'put "$H/regs" 0x1fa20254 0x00000000'
for kv in "0x1fb00860 0xffffffff" "0x1fb0092c 0xffffffff" "0x1fb0092c 0xdeadbeef"; do stops 1 mt41p-fibre "put \"\$H/regs\" $kv"; done
# The first of them is not there on the real chip: goes on, and it has to stay like that.
fresh; : > "$T/real"
for m in optics ddm apd phy mac; do
	go $m 10 $YES
	good "$m passes with the router's own values" [ $rc = 0 ]; good "$m: nothing is left" [ "$(left)" = 0 ]
done
good "it says that 0x1fb00860 is not there" said "0x1fb00860 is not there, nothing touches it"
rm "$T/real"
echo 0xdeadbeef > "$T/ssr"
# 0xdeadbaef is what a write would put there that clears bit 10 as stock does
for v in 0xdeadbaef 0x00000000 0xffffffff; do stops 1 sleep7 "put \"\$H/regs\" 0x1fb00860 $v"; done
rm "$T/ssr"
stops 1 sleep7 'put "$H/regs" 0x1fb00860 0xdeadbeef'
for sig in INT TERM HUP QUIT; do
	stops 1 sleep8 "echo $sig > \"\$T/kill\""
	stops 1 sleep8 "echo $sig > \"\$T/kill\"; echo $sig > \"\$T/again\""
done
# whoever starts this test may ignore signals, as a shell does for a job with "&"
again; echo sleep8 > "$T/when"; echo 'echo INT > "$T/kill"' > "$T/what"
(trap '' INT PIPE; go mac 3 $YES)
rc=$(cat "$T/rc"); good "signals that our caller ignores" [ "$rc" = 1 ]

# --- a terminal ------------------------------------------------------------------------
# Ctrl-C and a closed window at many places, then Ctrl-Z, which must not do anything
everywhere() { # <signal> <first> <distance> <key>
	again; echo "0 - $4" > "$T/group"; go mac 1 $YES; seds=$(wc -l < "$T/seds")
	n=$2
	while [ "$n" -le "$seds" ]; do
		again; echo "$n $1 $4" > "$T/group"; go mac 1 $YES
		# on the way down a signal comes too late to change anything
		late=1; ! said "step mac passed" || late=0
		good "$1 to all, at $4 no. $n of $seds" [ "$rc" = $late ]
		good "$1 to all, at $4 no. $n of $seds: nothing is left" [ "$(left)" = 0 ]
		n=$((n + $3))
	done
}
everywhere INT 5 106 =
everywhere HUP 58 106 =
# every second time this one is in a calculation, which ends the shell
everywhere INT 2 5 0x1fbf0220=
everywhere HUP 4 7 0x1fbf0220=
# (only a shell with job control can halt what it started)
printf 'set -m\n"$@"\n' > "$T/job"
again; echo 'kill -TSTP 0' > "$T/what"; echo sleep8 > "$T/when"; JOB="bash $T/job" go mac 3 $YES
good "Ctrl-Z: it goes on watching" [ "$rc" = 0 ]; good "Ctrl-Z: nothing is left" [ "$(left)" = 0 ]

# --- the bias of the photodiode stays on ------------------------------------------------
bias_on() { # <what>
	good "$1: exit 1" [ "$rc" = 1 ]; good "$1: nothing is left" [ "$(left)" = 0 ]; good "$1: not passed" silent "passed without"
	good "$1: it says so" said "MAY STILL BE ON"; good "$1: and what ends it" said "Only pulling the power plug ends that"
	good "$1: the fibre out first" [ "$(tail -n 2 "$T/out" | grep -c 'PULL THE FIBRE OUT\|next start is the stock')" = 2 ]
}
again; : > "$T/deaf"; go mac 1 $YES; bias_on "the chip does not take the switch-off"
for a in "check" "optics 1 $YES"; do
	# shellcheck disable=SC2086
	go $a; refuses "the bias may be on since the run before ($a)"; good "it says so ($a)" said "may still be on"
done
go stop; good "stop says it again" said "MAY STILL BE ON"; good "stop: exit 1" [ "$rc" = 1 ]
: > "$T/root/dev/kmsg"; go check; refuses "the bias may be on, and the kernel's log has run over since"
# the driver tried it by itself, before the script goes down
again; echo sleep8 > "$T/when"; echo 'echo "$stuck" >> "$R/dev/kmsg"' > "$T/what"; go mac 3 $YES; bias_on "the driver's own switch-off"
again; echo sleep8 > "$T/when"; echo 'ln -s nowhere/x "$O/rx_start"' > "$T/what"; go mac 1 $YES; bias_on "no way to the driver"

# --- light together with other trouble ---------------------------------------------------
for w in 'put "$O/status" voltage_uv 2900000' 'echo "[ 9.0] en7571 0-0070: read failed" >> "$R/dev/kmsg"' 'echo INT > "$T/kill"'; do
	again; echo sleep8 > "$T/when"; echo "$light; $w" > "$T/what"; go mac 3 $YES
	good "light and ($w): it stops" [ "$rc" = 1 ]; good "light and ($w): nothing is left" [ "$(left)" = 0 ]
	good "light and ($w): the light is named" said "LIGHT ARRIVES"; good "light and ($w): the fibre comes out" said "PULL THE FIBRE OUT"
	go stop; good "light and ($w): stop says it again" said "PULL THE FIBRE OUT"
done
plug mac "$light; put \"\$O/status\" voltage_uv 2900000"
good "light that was to come is no trouble" silent "LIGHT ARRIVES"; good "but it has to go" said "PULL THE FIBRE OUT"

# --- the router freezes ------------------------------------------------------------------
# What is left then is the kernel's log: its last line of ours names what came last.
last_mark() { good "frozen at '$1': the log says so" [ "$(grep 'fibre-rx: ' "$T/root/dev/kmsg" | tail -n 1)" = "fibre-rx: $1" ]; }
frozen() { # <file that is never read to its end> <the last mark>
	again; echo sleep7 > "$T/when"
	echo "rm \"$1\"; mkfifo \"$1\"; { PATH=\${PATH#\"\$T/bin:\"} sleep 1; kill -KILL \"\$PPID\"; : > \"$1\"; } > /dev/null 2>&1 &" > "$T/what"
	go mac 3 $YES; good "frozen at '$2': it did not end by itself" [ "$rc" = 137 ]; last_mark "$2"
}
frozen '$H/regs' pins; frozen '$O/status' optics; frozen '$M/status' monitor; frozen '$P' phy
again; echo sleep8 > "$T/when"; echo 'kill -KILL "$PPID"' > "$T/what"; go mac 3 $YES; last_mark "all looked at"
again; echo gpon-rxmon > "$T/when"; echo 'kill -KILL "$PPID"' > "$T/what"; go mac 3 $YES; last_mark "load gpon-rxmon mac=0"
good "the first mark names the run" grep -q '^fibre-rx: start [0-9]*\. mac 3$' "$T/root/dev/kmsg"
# An hour has 360 looks. The start of the run has to stay in the log's 128 KB, with
# the time and the level before each line, and some room for the kernel's own words.
marks() { again; go mac "$1" $YES; sed -n '/fibre-rx: start/,$p' "$T/root/dev/kmsg" | sed 's/^/<4>[12345.123456] /' | wc -c; }
look=$(($(marks 3) - $(marks 2)))
good "an hour of marks fits into the log: $look bytes a look" [ "$look" -gt 50 ] && good "(and not more)" [ $((look * 360)) -lt 90000 ]

# --- /tmp is full, the kernel log is cut off, no program starts ----------------------------
quiet() { # <what> <what it says>
	good "$1: it stops" [ "$rc" = 1 ]; good "$1: no false alarm" silent "PULL THE POWER"
	good "$1: nothing is left" [ "$(left)" = 0 ]; good "$1: it says why" said "$2"
}
again; echo sleep8 > "$T/when"; echo full > "$T/what"; go mac 3 $YES; quiet "full" "/tmp is full"
again; echo sleep8 > "$T/when"; echo 'full; echo "[ 9.0] BUG: anything" >> "$R/dev/kmsg"' > "$T/what"
go mac 3 $YES; quiet "full, and the kernel complains" "the kernel says: [ 9.0] BUG: anything"
again; echo sleep8 > "$T/when"; echo 'full; echo "i2c_dev 1 0" >> "$R/proc/modules"' > "$T/what"
go mac 3 $YES; quiet "full, and i2c_dev is back" "must not be loaded: i2c_dev"
again; echo sleep8 > "$T/when"; echo ': > "$T/cut"' > "$T/what"; go mac 3 $YES; quiet "the kernel log is cut off" "cut off"
# Bash tries for some 15 seconds each time before it gives up
again; echo sleep8 > "$T/when"; echo no_programs > "$T/what"; go mac 3 $YES
good "no program starts: not passed" [ "$rc" != 0 ]
good "no program starts: it says what to do" said "TAKE THE FIBRE OUT, caps on, then fibre-rx.sh stop"
good "no program starts: the log file has it" logged "The script broke off"
# "stop" breaks off, too, in its only look at the pin's registers
echo "2 nonsense 0x1fbf0220=" > "$T/group"; go stop
good "stop breaks off: it says what to do" said "TAKE THE FIBRE OUT, caps on"
good "stop breaks off: it tries again" said "all modules are out"; good "stop breaks off: nothing is left" [ "$(left)" = 0 ]
# the last look at them on the way down
again; echo "0 - 0x1fbf0220=" > "$T/group"; go mac 1 $YES; n=$(wc -l < "$T/seds")
again; echo "$n nonsense 0x1fbf0220=" > "$T/group"; go mac 1 $YES
good "the way down breaks off: not passed" [ "$rc" != 0 ]; good "it says what to do" said "TAKE THE FIBRE OUT, caps on"
good "it tries again" [ "$(tail -n 1 "$T/out" | grep -c "all modules are out")" = 1 ]
good "the way down breaks off: nothing is left" [ "$(left)" = 0 ]

# --- a second window ---------------------------------------------------------------------
# second <what> <go's arguments>: that happens in the 7th pause
second() { again; rm -f "$T/rc2"; echo "$1" > "$T/what"; echo sleep7 > "$T/when"; shift; go "$@" $YES; }
in_window2() { # <exit status>
	i=0; until [ -s "$T/rc2" ] || [ $i = 300 ]; do sleep 0.1; i=$((i + 1)); done
	[ "$(cat "$T/rc2")" = "$1" ]
}
for a in "check" "optics 1 $YES" "mac 1 $YES"; do
	second "other $a" apd 10
	good "a second window ($a): it refuses" in_window2 1; good "it says so ($a)" grep -q "running already" "$T/out2"
	good "the first goes on ($a)" [ "$rc" = 0 ]
	second "other $a; put \"\$H/regs\" 0x1fa20224 0x00010000" apd 10
	good "and still knows how the pins were ($a)" [ "$rc" = 3 ]
done
second 'other stop & PATH=${PATH#"$T/bin:"} sleep 1' mac 3
good "stop from a second window: the first ends by itself" [ "$rc" = 1 ]; good "it says why" said "asked to stop"
good "no false alarm" silent "PULL THE POWER"
good "stop has waited for it" in_window2 0; good "and says so" grep -q "all modules are out" "$T/out2"
good "and does nothing under it" eval '! grep -q "unload\|bias off" "$T/out2"'
good "stop from a second window: nothing is left" [ "$(left)" = 0 ]
# halted, as by Ctrl-S while it writes: it hears nothing
second 'kill -STOP "$PPID"; { other stop; kill -KILL "$PPID"; } > /dev/null 2>&1 &' mac 3
good "stop, and the first does not react" in_window2 0; good "then stop does it" [ "$(left)" = 0 ]
good "the bias too" [ "$(grep '^rx_start' "$T/trace" | tail -n 1)" = "rx_start 0" ]
go check; good "nothing stays locked" [ "$rc" = 0 ]

fresh; echo i2c_dev > "$T/stays"; go optics 1 $YES
good "i2c_dev does not go: it stops" [ $rc = 1 ]; good "and no bus" [ "$(grep -c 'insmod i2c' "$T/trace")" = 0 ]
fresh; echo en7571 > "$T/stays"; go optics 1 $YES
good "a module of ours does not go: not passed" [ $rc = 1 ]; good "it says so" said "STILL LOADED: en7571"
good "nor remembered as passed" [ ! -e "$T/root/tmp/fibre-rx/passed" ]

if [ $failed = 0 ]; then echo "fibre-rx.sh ($sh): $passed checks passed"; else echo "fibre-rx.sh ($sh): $failed failed, $passed passed"; fi
[ $failed = 0 ]
