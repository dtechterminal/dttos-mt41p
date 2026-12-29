#!/usr/bin/env bash
# Try an image once on the router, from its running stock firmware:
#   tools/try-image.sh [--no-restart] [--stock-was-seen-with-extra] <boot.itb> <rootfs.squashfs>
#
# Writes boot1 and rootfs1, reads them back, sets the three boot flags and extra,
# restarts, and watches the LAN address until something answers again. Needs the
# owner's permission. It stops before the first write unless
#   - this is a Linux PC with dtc, fdtget, fdtput, xz, unsquashfs and Python with the
#     module unicorn, and there are a login command and a copy of the router's U-Boot
#     ("Install" in README.md),
#   - device/check-image.sh passes, and the router's own U-Boot starts the image
#     in the emulator (tests/uboot-start.py),
#   - the router is this board, and its U-Boot picks the bank with the script we know,
#   - the router runs stock from bank 2, with the flags at rest, and has finished
#     starting: the last thing stock does then is boot_try=-1, for any bank,
#   - no light arrives on the fibre and the laser is off,
#   - the variable extra is free, or already ours and the WiFi chip does not look
#     dead (tools/stock-wifi.sh),
#   - stock has been seen to finish a start with extra: it runs with it now, or you
#     say so with --stock-was-seen-with-extra. Every way back is such a start, and only
#     a running stock can take extra out again. That is Trial A in notes/way-back.md,
#   - the volumes are the right ones and the image fits them.
#
# extra keeps stock from starting its WiFi after the try. When our image leaves the
# WiFi chip dead, stock's driver hangs in every start until somebody pulls the plug
# (seen once, 2026-12-27, notes/way-back.md). It is set for every image: one more
# line in a call that is made anyway, and nobody has to know beforehand which image
# can do that. tools/stock-wifi.sh takes it out again.
#
# --no-restart does all of that but the restart, and says what to do next: for a
# start after a power cut, which the optics chip needs (notes/fibre.md).
#
#   UBOOT    a copy of the router's U-Boot partition (default: in backups/)
#   WRITABLE=1  the image may write the flash. That needs the owner's word for this
#            image, and tests/flash-vm.py must have passed on it. KERNEL_CONFIG has
#            to be set then
#   WRITABLE=flags  it can write the boot flags, too, so it stays when it runs well.
#            Only after all the write tests (notes/way-back.md)
#   KERNEL_CONFIG  the .config of the kernel, for device/check-image.sh
#   ROUTER   a command that runs its argument on the router over SSH
#            (default backups/router/r)
#   WATCH_FROM  user@host of a computer on the router's LAN, to watch from after the
#            restart. It has to take an SSH key, nobody is asked for a password.
#            Default: the one the login command goes through (-J), else nobody
#            watches. The old name MAC works, too
set -euo pipefail
TOP=$(cd "$(dirname "$0")/.." && pwd)
ROUTER=${ROUTER:-$TOP/backups/router/r}
WATCH_FROM=${WATCH_FROM:-${MAC:-$(sed -n 's/.* -J \([^ ]*\) .*/\1/p' "$ROUTER" 2>/dev/null | head -n 1 || true)}}
LAN=$(sed -n 's/^CONFIG_TARGET_PREINIT_IP="\(.*\)"$/\1/p' "$TOP/device/diffconfig")
# U-Boot puts extra at the end of the kernel's command line, for both banks. Our
# image has no module of that name.
EXTRA=module_blacklist=mt_whnat
GO='(sleep 1; reboot) >/dev/null 2>&1 &' SEEN=
while :; do
	case ${1:-} in
	--no-restart) GO=':;' ;;
	--stock-was-seen-with-extra) SEEN=yes ;;
	*) break ;;
	esac
	shift
done
[ $# = 2 ] || { sed -n '2,/^set /p' "$0" | sed 's/^# \{0,1\}//;$d' >&2; exit 2; }
BOOT=$1 ROOTFS=$2
UBOOT=${UBOOT:-$(ls "$TOP"/backups/flash-*/mtd0-uboot.bin 2>/dev/null | tail -n 1 || true)}
say() { printf '%s %s\n' "$(date +%T)" "$*"; }
die() { say "STOP: $*" >&2; exit 1; }
on() { "$ROUTER" "$1"; }

# Is everything there that the PC needs?
install='See "Install" in README.md'
[ "$(stat -c %s /dev/null 2>/dev/null)" = 0 ] && [ "$(printf ab | head -c -1 2>/dev/null)" = a ] ||
	die "this needs the programs of a Linux PC. Here stat or head is another one, as on a Mac. $install"
missing=
for p in dtc fdtget fdtput xz unsquashfs sha256sum ${WATCH_FROM:+ssh}; do
	command -v "$p" >/dev/null || missing="$missing, $p"
done
python3 -c 'import unicorn' 2>/dev/null || missing="$missing, python3 with the module unicorn"
[ -z "$missing" ] || die "not on this PC: ${missing#, }. $install"
command -v "$ROUTER" >/dev/null ||
	die "there is no login command $ROUTER, a script of yours that runs its argument on the router over SSH. ROUTER names another one. $install"
[ -s "$UBOOT" ] ||
	die "there is no copy of the router's U-Boot${UBOOT:+: $UBOOT}. It is mtd0 of your own backup of the whole flash, which has to be there before anything is written: backups/flash-<date>/mtd0-uboot.bin. UBOOT names another file. $install"

# What U-Boot asks for with its saved environment. When it has lost that it asks
# for en7523-sutlej, and only an image that may write can lose it.
BOARD=en7523-sutlej-mt41p
names=$BOARD
if [ -n "${WRITABLE:-}" ]; then
	[ -n "${KERNEL_CONFIG:-}" ] || die "an image that may write is only tried with the .config of its kernel (KERNEL_CONFIG)"
	names="$names en7523-sutlej"
fi
check=$("$TOP/device/check-image.sh" ${WRITABLE:+--writable} "$BOOT" "$ROOTFS" ${KERNEL_CONFIG:+"$KERNEL_CONFIG"}) ||
	die "the image check failed: $(grep -v '^ok' <<<"$check")"
grep -v '^ok' <<<"$check" || true
# Which of the images is it? They all have the same file names
if grep -q '^ok.*fw_setenv is there' <<<"$check"; then
	kind="can write the flash and the boot flags: it stays when it runs well"
	[ "${WRITABLE:-}" = flags ] || die "this image $kind. That is the last step of all, with WRITABLE=flags"
elif [ -n "${WRITABLE:-}" ]; then
	kind="can write the flash, but not the boot flags: stock comes after it"
	[ "$WRITABLE" != flags ] || die "this image $kind. It goes with WRITABLE=1"
else
	kind="cannot write the flash"
fi
# two images can have the same kernel and differ only in the root file system
for file in "$BOOT" "$ROOTFS"; do say "SHA-256 $(sha256sum <"$file" | cut -c1-16) $file"; done
say "This image $kind"
for name in $names; do
	python3 "$TOP/tests/uboot-start.py" --config "$name" "$UBOOT" "$BOOT" | tail -n 1 || die "U-Boot does not start $name in $BOOT"
done

# Which board is it, and does its U-Boot pick the bank as we know it? A sister model can
# have the same volumes. With another script the flags can mean something else, and the
# way back rests on them. Asked first and alone: on another board nothing is started.
. "$TOP/device/files/lib/upgrade/mt41p-bank.sh"
board=$(on "$(declare -f mt41p_script)"'
echo "boardid=$(fw_printenv -n boardid 2>/dev/null)"
echo "bootscript=$({ fw_printenv -n bootcmd; fw_printenv -n fallback_check; } 2>/dev/null | mt41p_script)"') || die "cannot reach the router"
echo "$board"
grep -qxF "boardid=$BOARD" <<<"$board" ||
	die "the router does not say boardid=$BOARD, as an MT41P does under its stock firmware. The image is for no other board. Nothing was written"
grep -qxF "bootscript=$MT41P_SCRIPT" <<<"$board" ||
	die "U-Boot picks the bank here with another script than the one we know, bootscript=$MT41P_SCRIPT. So nobody knows whether stock would come back. Nothing was written"

# Everything below is only read. One program of stock may be started for it: the one
# that knows the laser and the light. It gives up for good when six of its starts met a
# busy router (notes/board-facts.md), and what it does before that it has then done six
# times. If it does not come up, nothing is known about the light, and we stop.
# It waits 2 s for the versions of both banks. With a half written rootfs1 stock needs
# 2.7 s each time, because it cannot mount it and forgets that. So stock gets its own
# note about bank 1, in RAM, with the empty version that it would find in the end.
facts=$(on '
. /etc/openwrt_release 2>/dev/null
[ "$(awk '"'"'$5 == "/rom" { print $3 }'"'"' /proc/self/mountinfo)" = "$(cat /sys/class/block/ubiblock0_5/dev)" ] && echo "running from rootfs2"
[ -s /var/run/boot_complete ] && echo "stock has started"
echo "extra=$(fw_printenv -n extra 2>/dev/null)"
grep -qw "'"$EXTRA"'" /proc/cmdline && echo "started with extra"
tail -n 5 /sys/fs/pstore/console-ramoops-0 2>/dev/null | grep -q "reboot: Restarting system" && echo "after a restart"
for v in active_image new_image boot_try boot_try_max; do echo "$v=$(fw_printenv -n $v)"; done
for v in 2 4; do echo "ubi$v=$(cat /sys/class/ubi/ubi0_$v/name) $(cat /sys/class/ubi/ubi0_$v/data_bytes)"; done
grep -E "ubiblock0_4|ubi0_[24]|:boot1|:rootfs1" /proc/mounts | sed "s/^/mounted=/"
ubus list xpon >/dev/null 2>&1 || {
	echo "starting the fibre status program again"
	mkdir -p /tmp/fwbank/1
	for f in iop_version iop_version_sw; do [ -e /tmp/fwbank/1/$f ] || : >/tmp/fwbank/1/$f; done
	start-stop-daemon -S -b -x /userfs/bin/ponmgr_cfg
	for i in 1 2 3 4 5 6 7 8 9 10; do ubus list xpon >/dev/null 2>&1 && break; sleep 1; done
}
grep -lx rootfs_data /sys/class/ubi/ubi0_*/name 2>/dev/null | sed "s|/name$||; s|.*/|settings=|"
ubus -t 5 call xpon status | grep -E "\"(ONUState|RxPower|TxPower|Bias)\"" | tr -d " \t,\"" | sed "s/:/=/"
') || die "cannot reach the router"
echo "$facts"
want() { grep -qxF -- "$1" <<<"$facts" || die "wanted: $1"; }
want 'running from rootfs2'
want 'stock has started'
want 'active_image=2'
want 'boot_try=-1'
want 'boot_try_max=-1'
# for the put-back: what extra was, and a name without a value deletes the variable
was= clear='extra\n'
if grep -qxF "extra=$EXTRA" <<<"$facts"; then
	was=$EXTRA clear=
	"$TOP/tools/stock-wifi.sh" || die "no image is started on a WiFi chip that may be dead"
else
	want 'extra='
fi
# A start after a power cut proves nothing for the way back, which is a restart.
[ -n "$SEEN" ] || { grep -qxF 'started with extra' <<<"$facts" && grep -qxF 'after a restart' <<<"$facts"; } ||
	die "nobody has seen stock come up with extra after a restart, and the way back is such a start. First Trial A in notes/way-back.md. If it has passed on this router: --stock-was-seen-with-extra"
want 'ONUState=O1'
want 'RxPower=-40'
want 'Bias=0'
grep -q '^mounted=' <<<"$facts" && die "bank 1 is mounted"
! grep -q '^settings=' <<<"$facts" ||
	say "NOTE: OpenWrt has a volume for its settings here. An image that may write starts with what is in it, also when that locked an older one out. To empty it: notes/way-back.md"
size() { sed -n "s/^ubi$1=$2 //p" <<<"$facts"; }
room=$(size 2 boot1); [ -n "$room" ] || die "volume 2 is not boot1"
[ "$(stat -c %s "$BOOT")" -le "$room" ] || die "$BOOT does not fit boot1 ($room bytes)"
room=$(size 4 rootfs1); [ -n "$room" ] || die "volume 4 is not rootfs1"
[ "$(stat -c %s "$ROOTFS")" -le "$room" ] || die "$ROOTFS does not fit rootfs1 ($room bytes)"

# put <file> <volume number>
put() {
	local sum n
	sum=$(sha256sum < "$1" | cut -d' ' -f1) n=$(stat -c %s "$1")
	say "$1 ($n bytes) to volume $2"
	on "cat > /tmp/try.img" < "$1"
	[ "$(on 'sha256sum < /tmp/try.img' | cut -d' ' -f1)" = "$sum" ] || die "the copy in /tmp differs"
	on "ubiupdatevol /dev/ubi0_$2 --truncate && ubiupdatevol /dev/ubi0_$2 /tmp/try.img && rm /tmp/try.img" || die "writing volume $2 failed"
	[ "$(on "head -c $n /dev/ubi0_$2 | sha256sum" | cut -d' ' -f1)" = "$sum" ] || die "volume $2 reads back differently"
	say "volume $2 reads back the same"
}
put "$BOOT" 2
put "$ROOTFS" 4

say "boot flags: bank 1, one try, and stock without its WiFi after that"
flags=$(on "printf 'active_image 1\nnew_image 1\nboot_try 1\nextra $EXTRA\n' | fw_setenv --script - && fw_printenv active_image new_image boot_try boot_try_max extra") || true
put_back() {
	local now
	now=$(on "printf 'active_image 2\nnew_image 2\nboot_try -1\n$clear' | fw_setenv --script -; fw_printenv active_image new_image boot_try; echo \"extra=\$(fw_printenv -n extra 2>/dev/null)\"") || true
	now=${now//$'\n'/ }
	[ "$now" = "active_image=2 new_image=2 boot_try=-1 extra=$was" ] ||
		die "the flags came out wrong (${1:-no answer}), and it is NOT known that they are right again. The router says now: ${now:-nothing}. No restart and no plug before you have looked: \"If anything differs\" in notes/way-back.md"
	die "the flags came out wrong (${1:-no answer}), put back. Look at them before the next restart"
}
[ "$flags" = "$(printf "active_image=1\nnew_image=1\nboot_try=1\nboot_try_max=-1\nextra=$EXTRA")" ] || put_back "$flags"

# With boot_try=-1 the image would start for ever, whatever happens to it. So
# the flags are read once more in the command that restarts.
say "$([ "$GO" = ':;' ] && echo "no restart, a last look at the flags" || echo restart)"
last=$(on 'sync; sleep 2
f=$(fw_printenv -n active_image)/$(fw_printenv -n new_image)/$(fw_printenv -n boot_try)/$(fw_printenv -n extra)
echo "$f"
[ "$f" != "1/1/1/'"$EXTRA"'" ] || { '"$GO"' }') || true
[ "$last" = "1/1/1/$EXTRA" ] || put_back "$last"
if [ "$GO" = ':;' ]; then
	cat <<-EOF

	Everything is written and nothing was restarted. The next start is the new
	image, once, however it comes about. Now by hand:
	 1. Take the fibre out of the router and put the caps on both ends.
	 2. Pull the power plug, wait half a minute, plug it in again.
	 3. When the router is up, within 10 minutes: boot-guard keep
	To stay with stock instead, put the flags back in stock, before any restart:
	 printf 'active_image 2\nnew_image 2\nboot_try -1\n$clear' | fw_setenv --script -
	Stock starts without its WiFi after the try. To bring it back: tools/stock-wifi.sh
	EOF
	exit 0
fi
say "when stock comes back it has no WiFi. To bring that back: tools/stock-wifi.sh"
wait="The image should answer at $LAN in about two minutes. Leave the plug in for five, also when nothing answers: stock may be on its way back"
[ -n "$WATCH_FROM" ] || { say "nobody watches from here (WATCH_FROM). $wait"; exit 0; }
# One line per change, from the computer next to the router.
ssh -q -o BatchMode=yes "$WATCH_FROM" "LAN=$LAN; last=up; t0=\$(date +%s); up=0
while [ \$(( \$(date +%s) - t0 )) -lt ${WATCH:-420} ]; do
	if ping -c 1 -t 1 \$LAN >/dev/null 2>&1; then s=up; else s=down; fi
	if [ \$s != \$last ]; then echo \"after \$(( \$(date +%s) - t0 )) s: \$s\"; last=\$s; fi
	if [ \$s = up ] && [ \$(( \$(date +%s) - t0 )) -gt 20 ]; then
		b=\$( (sleep 1) | nc -w 2 \$LAN 22 2>/dev/null | head -c 60 | tr -d '\r\n')
		[ -n \"\$b\" ] && { echo \"after \$(( \$(date +%s) - t0 )) s: SSH answers: \$b\"; up=\$((up+1)); [ \$up -ge 2 ] && exit 0; }
	fi
	sleep 1
done; echo 'nothing answered in time'" ||
	say "nobody watches: $WATCH_FROM did not take an SSH key, or the connection was lost. The router was restarted all the same. $wait"
