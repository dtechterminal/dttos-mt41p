#!/usr/bin/env bash
# The hook that mounts the settings (device/files/lib/preinit/75_mt41p_overlay), with a
# made-up mount_root. boot-guard runs beside it and may let UBI write at any moment. The
# hook must never empty a volume that is all right, and never start with new settings then.
#   tests/settings-hook.sh [<shell>...]     default: busybox sh, else sh
set -u
FILES=$(dirname "$(realpath "$0")")/../device/files
if [ $# -gt 0 ]; then SH=("$@"); elif command -v busybox >/dev/null; then SH=(busybox sh); else SH=(sh); fi
T=$(mktemp -d) && trap 'rm -rf "$T"' EXIT || exit 2
FAILED=0
mkdir -p "$T/lib"
# its paths, seen from here
sed "s|/tmp/|$T/|g; s|/proc/mounts|$T/mounts|g; s|/lib/upgrade|$T/lib|g; s|/dev/kmsg|$T/kmsg|g; s|upper/etc/\.\" /etc/|upper/etc/.\" $T/etc/|; s|mt41p_saved /overlay|mt41p_saved $T/flash|" \
	"$FILES/lib/preinit/75_mt41p_overlay" > "$T/hook"

cat > "$T/run" <<'END'
cd "$T"
MOUNTS=0
boot_hook_add() { :; }
umount() { :; }
# UBI's state is $T/ro. It is another one after the look number <at>
cat() { command cat "$@"; [ "$1" != "$T/ro" ] || change look; }
change() { [ "$AT" != "$1" ] || echo 0 >"$T/ro"; }
mount_root() {
	[ "$1" != ram ] || { change ram; echo "ram / overlay rw,upperdir=$T/root/upper,x 0 0" >"$T/mounts"; return; }
	# mounted, and not laid over the image: a volume that is full
	[ "$AT" != full ] || {
		mkdir -p "$T/flash/upper/etc"
		[ "$BAD" != 0 ] || echo mine >"$T/flash/upper/etc/mine"
		echo "full / overlay rw,upperdir=$T/root/upper,x 0 0" >"$T/mounts"
		return
	}
	MOUNTS=$((MOUNTS + 1))
	[ "$(command cat "$T/ro")" = 0 ] && [ $MOUNTS -gt $BAD ] && echo "flash / overlay rw,upperdir=/overlay/upper,x 0 0" >"$T/mounts"
	change "mount$MOUNTS"
}
mount() { mkdir -p "$T/saved/upper/etc"; echo mine >"$T/saved/upper/etc/mine"; }
ubiupdatevol() { echo emptied >"$T/emptied"; BAD=0; }
. "$T/hook"
# as preinit does it: mount_root first, then the hook
mkdir -p "$T/overlay" "$T/etc"
mount_root start
mt41p_overlay
echo "$(cut -d' ' -f1 "$T/mounts") $(command cat "$T/emptied" "$T/etc/mine" 2>/dev/null | xargs)"
END
sed "s|/tmp/|$T/|g; s|/proc/mounts|$T/mounts|g; s|/overlay/upper/etc|$T/flash/upper/etc|" "$FILES/lib/upgrade/mt41p-bank.sh" > "$T/lib/mt41p-bank.sh"
cat >> "$T/lib/mt41p-bank.sh" <<'END'
MT41P_RO=$T/ro
mt41p_vol() { echo /dev/ubi0_11; }
mt41p_bank() { echo 1; }
END

# want <what> <UBI's state> <mounts that fail> <when it is let write> <what comes out>
want() {
	local out
	rm -rf "$T"/{mounts,emptied,etc,saved,overlay,flash,kmsg}; : > "$T/mounts"; echo "$2" > "$T/ro"
	out=$(T=$T BAD=$3 AT=$4 "${SH[@]}" "$T/run" | sed 's/ *$//')
	if [ "$out" = "$5" ]; then echo "ok    $1: $out"; else echo "FAIL  $1: '$out', wanted '$5'"; FAILED=1; fi
}
want "a good start" 0 0 - flash
want "one page read wrong once" 0 1 - flash
want "a volume that is damaged" 0 9 - "flash emptied"
want "a start that is held" 2 0 - "ram mine"
want "held, and let write after the first try" 2 0 mount1 flash
want "held, and let write after the look at it" 2 0 look "ram mine"
want "held, and let write when the RAM disk is there" 2 0 ram "ram mine"
want "a flash that is read-only" 1 0 - ram
want "a volume that is mounted, but not laid over the image" 0 0 full "full mine"
if grep -q "the saved settings cannot be laid over the image" "$T/kmsg"; then echo "ok    and the kernel log says so"; else echo "FAIL  and the kernel log does not say so"; FAILED=1; fi

[ $FAILED = 0 ] && echo "The settings are never thrown away without need." || echo "SETTINGS CAN BE LOST."
exit $FAILED
