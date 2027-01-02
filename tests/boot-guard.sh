#!/usr/bin/env bash
# The return timer (device/files/sbin/boot-guard) of an image that cannot write
# the flash, with a fake /proc, clock and reboot: it must restart the router
# unless somebody says "keep", also when it hangs itself or when its library
# cannot be read. With a flash that can be written: tests/bank-model.sh.
#   tests/boot-guard.sh [<shell>...]     default: busybox sh, else sh
. "$(dirname "$0")/apart.sh"
set -u
FILES=$(dirname "$(realpath "$0")")/../device/files
GUARD=$FILES/sbin/boot-guard
if [ $# -gt 0 ]; then SH=("$@"); elif command -v busybox >/dev/null; then SH=(busybox sh); else SH=(sh); fi
T=$(mktemp -d) || exit 2
trap 'touch "$T/end"; wait; rm -rf "$T"' EXIT
# stopped halfway: the boot-guard it started ends before its stand-ins go
trap 'exit 143' HUP INT TERM
FAILED=0
LIB=$T/lib/mt41p-bank.sh
mkdir -p "$T/bin" "$T/lib" "$T/proc/sys/kernel" "$T/proc/net" "$T/proc/self"

# fake <command>: its script comes on stdin
fake() { { echo '#!/bin/sh'; echo "T=$T"; cat; } > "$T/bin/$1"; chmod +x "$T/bin/$1"; }
# Every sleep of the watch lets 300 s pass. The long one is the second timer's:
# it waits until that clock says so. "long" holds its process number.
fake sleep <<'END'
read a b < $T/proc/uptime
if [ "$1" -gt 100 ]; then
	echo $$ > $T/long; end=$((${a%.*} + $1))
	while [ ! -e $T/end ]; do
		read a b < $T/proc/uptime
		[ "${a%.*}" -lt $end ] || exit 0
		/bin/sleep 0.05
	done
	exit 1
fi
# it goes on in these steps when more time was given
[ "$1" != 60 ] || { /bin/sleep 0.05; exit 0; }
echo "sleep $1" >> $T/calls
echo "$((${a%.*} + 300)).0 1" > $T/proc/uptime
[ ! -e $T/keep-soon ] || : > $T/keep
[ ! -e $T/dev-empty ] || rm -f $T/kmsg
END
fake reboot <<<'echo reboot >> $T/calls'
fake sync <<<'echo sync >> $T/calls'
fake dmesg <<<'cat $T/dmesg 2>/dev/null'
fake logread <<<'echo "x daemon.err a user line"; echo "x kern.info a kernel line"'
export PATH=$T/bin:$PATH BOOT_GUARD_REBOOT=$T/bin/reboot BOOT_GUARD_PROC=$T/proc BOOT_GUARD_KMSG=$T/kmsg BOOT_GUARD_KEEP=$T/keep BOOT_GUARD_MORE=$T/more BOOT_GUARD_PID=$T/pid BOOT_GUARD_LIB=$T/lib BOOT_GUARD_BROKEN=$T/broken BOOT_GUARD_UNCLEAN=$T/unclean

fresh() {
	touch "$T/end"; wait		# the second timer of the case before
	rm -f "$T"/{end,long,keep,keep-soon,dev-empty,more,kmsg,log,pid,broken,unclean,dmesg,proc/sysrq-trigger} "$LIB"
	cp "$FILES/lib/upgrade/mt41p-bank.sh" "$LIB"
	echo "8.5 1" > "$T/proc/uptime"
	echo eth0 > "$T/proc/net/dev"
	echo ubi > "$T/proc/mounts"
	: > "$T/calls"
}
guard() { timeout 20 "${SH[@]}" "$GUARD" "$@"; }
# until <condition>: waits for it, 10 s at most
until_() { local n; for ((n = 0; n < 200; n++)); do eval "$1" && return; /bin/sleep 0.05; done; return 1; }
# want <what> <condition>
want() { if eval "$2"; then echo "ok    $1"; else echo "FAIL  $1"; FAILED=1; fi; }

fresh; guard run
want "without keep it restarts" 'grep -qx reboot "$T/calls"'
want "not before the limit" '[ "$(sed -n "/reboot/q;/sleep/p" "$T/calls" | grep -c .)" = 2 ]'
want "and forces it when reboot hangs" '[ "$(cat "$T/proc/sysrq-trigger")" = b ]'
want "the kernel log says why" 'grep -q "nobody confirmed" "$T/kmsg"'
want "and has the user log" 'grep -q "a user line" "$T/kmsg"'
want "without the kernel log again" '! grep -q "a kernel line" "$T/kmsg"'
fresh; : > "$T/kmsg"; ln "$T/kmsg" "$T/log"; : > "$T/dev-empty"; guard run
want "procd empties /dev meanwhile: the kernel log still gets every word" '[ ! -e "$T/kmsg" ] && grep -q "nobody confirmed" "$T/log" && grep -q "a user line" "$T/log"'
fresh; : > "$T/keep-soon"
want "keep while it waits stops it" 'guard run && ! grep -q reboot "$T/calls"'
fresh; guard keep >/dev/null
want "keep leaves its mark" '[ -e "$T/keep" ] && guard status | grep -q stays'
fresh; echo "block 9 of boot2 is lost" > "$T/broken"; guard run
want "bank 2 was found broken: no restart, wherever it would lead" '! grep -qx reboot "$T/calls" && grep -q "block 9 of boot2 is lost. So OpenWrt goes on" "$T/kmsg"'
fresh; guard stock 2>"$T/said"
want "no bank 2 to go to: stock does not restart, and says so" '[ $? = 1 ] && ! grep -q reboot "$T/calls" && grep -q "not whole: a volume is missing" "$T/said"'
fresh; guard run; guard status > "$T/said"
want "a clean start: nothing is said about it" '! grep -q odd "$T/said"'
fresh; echo "ubi0: a NOT CLEAN start, and this image writes nothing here" > "$T/dmesg"; guard run; rm "$T/dmesg"; guard status > "$T/said"
want "a start that was not clean: status says so, also when the kernel log has forgotten it" 'grep -q "odd at this start.*This image writes nothing there anyway" "$T/said"'
fresh; echo 1200 > "$T/more"; guard run
want "more time: it restarts later" '[ "$(sed -n "/reboot/q;/sleep/p" "$T/calls" | grep -c .)" = 4 ]'
fresh; guard more 2>/dev/null
want "more time for a start that does not end: refused" '[ $? = 1 ] && [ ! -e "$T/more" ]'

# --- its library is not there, or not whole -------------------------------------------
# broken <what>: what was made of $LIB does not stop the timer
broken() { guard run 2>/dev/null; want "$1: it restarts all the same" 'grep -qx reboot "$T/calls"'; }
fresh; rm "$LIB"; broken "no mt41p-bank.sh"
want "and says so in the kernel log" 'grep -q "mt41p-bank.sh cannot be read" "$T/kmsg"'
want "nobody is told a bank" 'guard status 2>/dev/null | grep -q "Nobody can tell"'
fresh; echo 'mt41p_next() { echo 2 ever; }' > "$LIB"; broken "a library without the check of bank 2"
fresh; rm "$LIB"; mkdir "$LIB"; broken "an error when it is read"; rmdir "$LIB"
fresh; head -c 9000 /dev/urandom > "$LIB"; broken "nonsense in it"
fresh; rm "$LIB"
want "keep works without it" 'guard keep >/dev/null 2>&1; guard run 2>/dev/null; ! grep -q reboot "$T/calls"'
SIZE=$(stat -c %s "$FILES/lib/upgrade/mt41p-bank.sh") BAD=
for ((n = 0; n < SIZE; n += 211)); do
	fresh; head -c $n "$FILES/lib/upgrade/mt41p-bank.sh" > "$LIB"; guard run 2>/dev/null
	grep -qx reboot "$T/calls" || BAD+=" $n"
done
want "cut off anywhere: it restarts all the same" '[ -z "$BAD" ] || { echo "      not when cut off at$BAD"; false; }'

# --- the second timer: the watch hangs while it reads the flash --------------------------
# hang: starts a watch that never gets anywhere
hang() { fresh; rm "$LIB"; mkfifo "$LIB"; timeout 60 "${SH[@]}" "$GUARD" run 2>/dev/null & until_ '[ -e "$T/long" ]'; }
clock() { echo "$1.0 1" > "$T/proc/uptime"; /bin/sleep 0.3; }
unhang() {
	kill %% 2>/dev/null
	[ ! -s "$T/pid" ] || pkill -P "$(cut -d' ' -f1 "$T/pid")" 2>/dev/null
	echo > "$LIB" & /bin/sleep 0.1; kill $! 2>/dev/null
}
FIRED='[ "$(cat "$T/proc/sysrq-trigger" 2>/dev/null)" = b ]'
hang; clock 700
want "the watch hangs: not before the first timer has had its time" "! $FIRED"
clock 800
want "the watch hangs: the second timer restarts" "until_ '$FIRED'"
want "and not the first" '! grep -q reboot "$T/calls"'
want "and says why in the kernel log" 'grep -q "^<3>boot-guard: .*forced restart" "$T/kmsg"'
unhang
hang; : > "$T/keep"; clock 800
want "the watch hangs, the mark for keep is there: no restart" "! $FIRED"
unhang
hang; kill "$(cat "$T/long")"; clock 800
want "sysupgrade or a restart kills the sleep first: no restart from here" "! $FIRED"
unhang

# The watch alone is killed. Then nobody judges, and the second timer still comes.
# lone: the library can be read again, as "status" does it
lone() { local w; hang; w=$(cut -d' ' -f1 "$T/pid"); pkill -P "$w" -f -- '-n .*mt41p-bank'; kill -9 "$w"; rm "$LIB"; cp "$FILES/lib/upgrade/mt41p-bank.sh" "$LIB"; until_ '! kill -0 "$(cut -d" " -f1 "$T/pid")" 2>/dev/null'; }
lone; guard status > "$T/said" 2>/dev/null; guard state > "$T/state"
want "the watch is killed: status says that a restart comes, and when" 'grep -q "The watch is gone.*restarts 780 s after the start" "$T/said"'
want "and programs are told" 'grep -qx watch=2 "$T/state" && grep -qx remaining=772 "$T/state"'
clock 800
want "and it does come" "until_ '$FIRED'"
unhang
lone; guard keep >/dev/null; guard status > "$T/said" 2>/dev/null; clock 800
want "the watch is killed, then keep: no restart, and nobody says one" "! $FIRED && ! grep -q gone \"\$T/said\""
unhang
lone; clock 500; guard more >/dev/null 2>&1; clock 800
want "the watch is killed, then more time: not yet" "! $FIRED"
clock 1290; /bin/sleep 0.5
want "and after that time it comes" "until_ '$FIRED'"
unhang

# It must not hit a router that is fine.
fresh; : > "$T/keep-soon"; guard run & until_ '[ -e "$T/long" ]'; wait %%; until_ '[ -e "$T/long" ]'; clock 800
want "after keep: no restart" "! $FIRED"
want "and the start is no longer on trial" '[ ! -e "$T/pid" ]'

# --- would a restart lead back to OpenWrt? -------------------------------------------------
fresh; guard run; want "settled: no when the next start is stock" '! guard settled'

[ $FAILED = 0 ] && echo "The return timer works." || echo "THE RETURN TIMER IS BROKEN."
exit $FAILED
