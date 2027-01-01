#!/bin/sh
# What the web UI's firmware page is told (device/files/usr/share/rpcd/ucode/
# mt41p-slot.uc) while a start is judged and after that, on a PC: the real plugin with
# the "state" of the real boot-guard. Made up: what the boot flags and the flash say
# (mt41p-bank.sh), the clock. With a real U-Boot behind it: tests/flash-vm.py slot, page.
#
#   UCODE=<OpenWrt>/staging_dir/hostpkg/bin/ucode tests/slot-state.sh
. "$(dirname "$0")/apart.sh"
cd "$(dirname "$0")/.." || exit 1
UCODE=${UCODE:-openwrt/staging_dir/hostpkg/bin/ucode}
[ -x "$UCODE" ] || { echo "skip: no host ucode ($UCODE)"; exit 0; }
t=$(mktemp -d) || exit 1
trap 'kill $w 2>/dev/null; rm -rf "$t"' EXIT
mkdir -p "$t/proc" "$t/lib"
fail=0 w=

cat >"$t/lib/mt41p-bank.sh" <<END
MT41P_RO=$t/ro
mt41p_next() { case "\$ACTIVE \$TRY" in "1 0") echo 2 ever ;; "1 1") echo 1 ;; "2 -1") echo 2 ever ;; "1 -1") echo 1 ever ;; *) return 1 ;; esac; }
mt41p_get() { case "\$1" in active_image) echo "\$ACTIVE" ;; mt41p_start) echo "\$START" ;; esac; }
mt41p_writable() { [ "\$(cat "\$MT41P_RO")" = 0 ]; }
mt41p_held() { [ "\$(cat "\$MT41P_RO")" = 2 ]; }
mt41p_why_not() { echo "no"; }
mt41p_error() { return 1; }
mt41p_lost() { return 1; }
mt41p_ram() { return 1; }
mt41p_stock_ok() { return 0; }
mt41p_vol() { echo /dev/null; }
mt41p_flags() { return 1; }
END
sed 's/^	IMAGE=$(image) /	IMAGE=new /' device/files/sbin/boot-guard >"$t/boot-guard"; chmod 755 "$t/boot-guard"
grep -q 'IMAGE=new' "$t/boot-guard" || { echo "FAIL boot-guard names its image in another way"; exit 1; }
sed -e "s#^const GUARD = .*#const GUARD = '$t/boot-guard';#" \
	-e "s#^return { 'g2425g.slot': methods };#const a = status(); print(join(' ', [ a.state, a.check_failed, a.next_slot, a.deadman.armed ]), '\\\\n');#" \
	device/files/usr/share/rpcd/ucode/mt41p-slot.uc >"$t/slot.uc"
export BOOT_GUARD_PROC="$t/proc" BOOT_GUARD_LIB="$t/lib" BOOT_GUARD_PID="$t/pid" BOOT_GUARD_KMSG="$t/kmsg" \
	BOOT_GUARD_KEEP="$t/keep" BOOT_GUARD_MORE="$t/more" BOOT_GUARD_BROKEN="$t/broken" BOOT_GUARD_UNCLEAN="$t/unclean"
watch() { sleep 60 >/dev/null & w=$!; echo "$w" >"$t/pid"; }
ended() { kill $w; wait $w; w=; rm -f "$t/pid"; } 2>/dev/null
# is WHAT UPTIME ACTIVE TRY START RO "state check_failed next_slot armed"
is() {
	echo "$2.00 0" >"$t/proc/uptime"; echo "$6" >"$t/ro"
	got=$(ACTIVE=$3 TRY=$4 START=$5 "$UCODE" -L "$(dirname "$UCODE")/../lib/ucode" "$t/slot.uc" 2>&1)
	if [ "$got" = "$7" ]; then echo "ok   $1"; else echo "FAIL $1: $got, not $7"; fail=1; fi
}

watch
is "a new version is judged: nothing to press" 100 1 0 old:0 0 "checking false A true"
is "its time is over, the restart comes" 600 1 0 old:0 0 "trial true A true"
is "a version that has worked before is judged" 100 1 0 new:0 0 "committed false A false"
is "a read-only start: a person keeps it" 100 1 0 old:0 1 "trial false A true"
is "a start that is held: a person keeps it" 100 1 0 old:0 2 "trial false A true"
ended
is "found good: OpenWrt stays" 110 1 1 new:0 0 "committed false B false"
is "not found good, or the flags could not be written" 110 1 0 old:0 0 "trial true A false"
is "a version that keeps crashing" 110 1 0 new:0 0 "trial true A false"
is "somebody asked for stock" 110 2 -1 new:0 0 "trial false A false"
echo "99999999 $$" >"$t/pid"
is "the watch was killed, only the second timer is left" 110 1 0 old:0 0 "trial true A true"
watch
is "restarted and judged again" 30 1 0 old:0 0 "checking false A true"
ended
echo broken >"$t/broken"
is "stock is not whole: no check promised" 30 1 0 old:0 0 "unknown false null false"

[ $fail = 0 ] && echo "all passed"
exit $fail
