#!/usr/bin/env bash
# Upgrades, first starts and restarts on the PC, with the power lost at every
# step on the way and every write failing once. Wherever that ends, U-Boot must
# not stop, and the stock firmware must be within reach.
#
#   tests/bank-model.sh <backup> <OpenWrt root> <fw_printenv> <busybox>
#
#   <backup>        directory with ubi0_0-env1.bin, ubi0_1-env2.bin and
#                   mtd0-uboot.bin of this router
#   <OpenWrt root>  an unpacked or built root file system (build_dir/target-*/
#                   root-airoha), for its upgrade functions and program names
#   <fw_printenv>, <busybox>  the ones of that OpenWrt, compiled for the PC
#
# Real are the scripts in device/files, fw_setenv, the environment and U-Boot's
# script in it. Made up are the flash, the clock and the network. The sandbox is
# bank-model-box.sh. The environment holds the router's identity: it is only
# copied into a directory that is removed at the end, and never printed.
set -u
[ $# = 4 ] || { sed -n '2,18s/^# \{0,1\}//p' "$0" >&2; exit 2; }
TOP=$(cd "$(dirname "$0")/.." && pwd)
BACKUP=$(realpath "$1") ROOT=$(realpath "$2") PRINTENV=$(realpath "$3") BUSYBOX=$(realpath "$4")
T=$(mktemp -d) && chmod 700 "$T" && trap 'rm -rf "$T"' EXIT || exit 2
FAILED=0
R=$T/template
mkdir -p "$R"/{bin,dev,env,env.ok,img,lib,overlay,proc/{sys/{kernel,vm},self,net},sys/firmware/devicetree/base/ubi,real,stubs,sys/class/ubi/ubi0,sys/fs/pstore,tmp/sysinfo,torn,usr/{lib,sbin,share/libubox},var/lock,sbin,etc/init.d}

# --- programs ------------------------------------------------------------------
cp "$BUSYBOX" "$R/bin/busybox"
find "$ROOT"/{bin,sbin,usr/bin,usr/sbin} -type l -lname '*busybox' -printf '%f\n' | while read -r a; do ln -s busybox "$R/bin/$a"; done
cp -r "$ROOT/lib/functions.sh" "$ROOT/lib/functions" "$ROOT/lib/config" "$R/lib/" 2>/dev/null
cp -r "$ROOT/lib/upgrade" "$R/lib/"; cp "$ROOT/usr/share/libubox/jshn.sh" "$R/usr/share/libubox/"
cp -r "$TOP/device/files/lib/upgrade/." "$R/lib/upgrade/"
cp "$TOP/device/files/sbin/boot-guard" "$R/sbin/"
cp "$PRINTENV" "$R/real/fw_printenv"; ln -s fw_printenv "$R/real/fw_setenv"
cp "$TOP/tests/bank-model-box.sh" "$R/box.sh"
touch "$R"/dev/{null,urandom,zero}
ln -s usr/lib "$R/lib64"

# stub <name>: a program that is made up, its script comes on stdin
stub() { { echo '#!/bin/sh'; cat; } > "$R/stubs/$1"; chmod 755 "$R/stubs/$1"; }
# Every command that changes the flash counts as a step. With the power gone
# (/dead) it does nothing any more.
cat > "$R/stubs/step" <<'EOF'
[ ! -e /dead ] || exit 1
n=$(($(cat /count 2>/dev/null || echo 0) + 1)); echo $n >/count
FAULT=; [ "$n" != "${CUT:-0}" ] || FAULT=$HOW
case "$FAULT" in
before) : >/dead; exit 1 ;;
fail) exit 1 ;;
esac
# done_: the end of a step that was done to the end
done_() { [ "$FAULT" != after ] || { : >/dead; exit 1; }; exit 0; }
# half: it was done by half
half() { [ "$FAULT" != half ] || : >/dead; exit 1; }
EOF
# U-Boot has files of its own (bank-model-box.sh). For everybody else a copy of the
# environment that UBI has marked is the end: the program gives up on both.
cat > "$R/stubs/marked" <<'EOF'
case "$*" in *" /tmp/uboot/config "*) exec /real/${0##*/} "$@" ;; esac
[ ! -e /torn/ubi0_0 ] && [ ! -e /torn/ubi0_1 ] || { echo "Cannot get UBI information" >&2; exit 1; }
EOF
stub fw_printenv <<'EOF'
. /stubs/marked
exec /real/fw_printenv "$@"
EOF
# a write that was cut short leaves the copy marked; the other one is not touched
stub fw_setenv <<'EOF'
. /stubs/marked
[ "$(cat /sys/class/ubi/ubi0/ro_mode)" = 0 ] || exit 1
. /stubs/step
cp -a /env /tmp/env.$$
/real/fw_setenv "$@" || exit 1
case "$FAULT" in
half | failhalf | wrong)
	for f in 1 2; do
		cmp -s /env/$f /tmp/env.$$/$f && continue
		{ head -c 3000 /env/$f; head -c 123976 /dev/zero; } >/tmp/torn.$$
		cat /tmp/torn.$$ >/env/$f
		[ "$FAULT" = wrong ] || echo 1 >/torn/ubi0_$((f - 1))
	done
	rm -rf /tmp/env.$$
	[ "$FAULT" = wrong ] && exit 0
	half
	;;
esac
rm -rf /tmp/env.$$
done_
EOF
# UBI marks a volume before it writes: one that is not finished cannot be read
stub ubiupdatevol <<'EOF'
[ "$(cat /sys/class/ubi/ubi0/ro_mode)" = 0 ] || exit 1
. /stubs/step
v=/torn/${1##*/}
case "$2" in
-t) case "$FAULT" in half | failhalf) echo 1 >$v; half ;; esac; : >$1; rm -f $v; [ "$1" != /dev/ubi0_11 ] || rm -rf /settings/*; done_ ;;
-s)
	case "$1" in /dev/ubi0_[0124]) ;; *) echo "ubiupdatevol $*" >>/bugs; exit 1 ;; esac
	echo 1 >$v
	case "$FAULT" in half | failhalf) head -c $(($3 / 2)) >$1; half ;; esac
	cat >$1
	[ "$(wc -c <$1)" = "$3" ] || exit 1
	[ "$FAULT" != wrong ] || printf XXXX | dd of=$1 bs=1 conv=notrunc 2>/dev/null
	rm -f $v
	done_ ;;
esac
exit 1
EOF
stub ubiblock <<'EOF'
[ "$*" = "-r /dev/ubi0_4" ] || echo "ubiblock $*" >>/bugs
. /stubs/step
rm -f /dev/ubiblock0_4
done_
EOF
stub mount <<'EOF'
[ "$*" = "-t ubifs /dev/ubi0_11 /tmp/new_root" ] || { echo "mount $*" >>/bugs; exit 1; }
. /stubs/step
[ ! -e /torn/ubi0_11 ] || exit 1
rmdir "$4"; ln -s /settings "$4"
case "$FAULT" in half | failhalf) half ;; esac
done_
EOF
stub umount <<'EOF'
[ ! -L "$1" ] || { rm "$1"; mkdir "$1"; }
exit 0
EOF
stub reboot <<'EOF'
echo reboot >>/events
kill "$PPID"
EOF
# mt41p-whole.uc, which runs in tests/flash-vm.py: /broken says what is wrong
stub ucode <<'EOF'
[ ! -s /broken ] || { cat /broken; exit 9; }
[ ! -e /broken ] || exit 255
[ "$(head -c 4 /dev/ubi0_3 | hexdump -v -e '1/1 "%02x"')" = d00dfeed ] || { echo "boot2 does not begin with a kernel image"; exit 9; }
[ "$(head -c 4 /dev/ubi0_5)" = hsqs ] || { echo "rootfs2 does not begin with a squashfs"; exit 9; }
EOF
for p in ubiformat ubirmvol ubimkvol ubirsvol ubiattach ubidetach mtd nandwrite flash_erase; do
	stub $p <<<"echo '$p' >>/bugs; exit 1"
done
# every sleep is ten seconds of the router's life. The long one is boot-guard's
# second timer: tests/boot-guard.sh
stub sleep <<'EOF'
[ "$1" -lt 100 ] || exit 1
u=$(cut -d. -f1 /proc/uptime); u=$((u + 10)); echo "$u.00 0" >/proc/uptime
[ ! -e /tmp/at ] || sh /tmp/at $u
exit 0
EOF
stub ip <<'EOF'
case "$*" in
*neigh*) cat /tmp/neigh ;;
*addr*) cat /tmp/addr ;;
*route*) echo "default via 10.0.0.1 dev wan" ;;
esac
EOF
stub pidof <<<'grep -qx "$1" /tmp/running'
stub uci <<<'cat /tmp/sshoff'
stub dmesg <<<'cat /dmesg'
for p in sync ping ubus jsonfilter logread ps uptime logger; do stub $p <<<'exit 0'; done

# --- the router ----------------------------------------------------------------------
cp "$BACKUP/ubi0_0-env1.bin" "$R/env/1"; cp "$BACKUP/ubi0_1-env2.bin" "$R/env/2"; chmod 600 "$R"/env/*
printf '/env/%s 0x0 0x1f000 0x1f000\n' 1 2 > "$R/lib/upgrade/mt41p-fw_env.config"
cp "$R/lib/upgrade/mt41p-fw_env.config" "$R/etc/fw_env.config"
echo gxgroup,mt41p > "$R/tmp/sysinfo/board_name"
echo 'console=ttyS0,115200 ubi.mtd=ubi ubi.block=0,rootfs1 rootfstype=squashfs root=/dev/ubiblock0_4 ethaddr=x' > "$R/proc/cmdline"
printf 'dev:    size   erasesize  name\nmtd0: 00100000 00020000 "u-boot"\nmtd1: 1ff00000 00020000 "ubi"\n' > "$R/proc/mtd"
echo "20.00 0" > "$R/proc/uptime"
echo 'overlayfs:/overlay / overlay rw,noatime,lowerdir=/,upperdir=/overlay/upper,workdir=/overlay/work 0 0' > "$R/proc/mounts"
# this image may write the flash
: > "$R/sys/firmware/devicetree/base/ubi/dttos,ubi-writes"
: > "$R/dev/kmsg"; : > "$R/events"; echo 0 > "$R/sys/class/ubi/ubi0/ro_mode"
i=0
for v in env1:126976 env2:126976 boot1:80000 boot2:80000 rootfs1:120000 rootfs2:120000 overlay1:9 overlay2:9 art:9 boarddata:9 lastlog:9 rootfs_data:9; do
	d=$R/sys/class/ubi/ubi0_$i; mkdir "$d"; echo "${v%:*}" > "$d/name"; echo "${v#*:}" > "$d/data_bytes"
	ln -s /torn/ubi0_$i "$d/upd_marker"
	i=$((i + 1))
done
echo 126976 > "$R/sys/class/ubi/ubi0_5/usable_eb_size"
echo 1 > "$R/sys/class/ubi/ubi0/mtd_num"
for f in old new stock; do
	# the size stands behind the first four bytes
	{ printf '\320\015\376\355\0\1\021\160'; printf '%-100s' "en7523-sutlej-mt41p $f"; head -c 69892 /dev/urandom; } > "$R/img/$f.kernel"
	{ printf 'hsqs %s\n' $f; head -c 60000 /dev/urandom; } > "$R/img/$f.root"
done
cp "$R/img/old.kernel" "$R/dev/ubi0_2"; cp "$R/img/old.root" "$R/dev/ubi0_4"
cp "$R/img/stock.kernel" "$R/dev/ubi0_3"; cp "$R/img/stock.root" "$R/dev/ubi0_5"
ln -s /env/1 "$R/dev/ubi0_0"; ln -s /env/2 "$R/dev/ubi0_1"
for i in 6 7 8 9 10 11; do echo "volume $i" > "$R/dev/ubi0_$i"; done
touch "$R/dev/ubiblock0_4"
mkdir -p "$T/tar/sysupgrade-gxgroup_mt41p" "$R/settings"
cp "$R/img/new.kernel" "$T/tar/sysupgrade-gxgroup_mt41p/kernel"; cp "$R/img/new.root" "$T/tar/sysupgrade-gxgroup_mt41p/root"
echo "BOARD=gxgroup_mt41p" > "$T/tar/sysupgrade-gxgroup_mt41p/CONTROL"
tar -C "$T/tar" --format=ustar -cf "$R/tmp/fw.bin" sysupgrade-gxgroup_mt41p
echo "old settings" > "$R/settings/old"; echo "saved settings" > "$R/tmp/settings.tgz"

# box <story> <step> <how> [<template>]: prints what it says. Its flash stays in
# $T/run.$BASHPID until the next one.
box() {
	local d=$T/run.$BASHPID rc
	rm -rf "$d"; cp -a "${4:-$R}" "$d"
	timeout -k 5 300 bwrap --unshare-all --die-with-parent --clearenv --bind "$d" / --ro-bind /usr/lib /usr/lib \
		--dev-bind /dev/null /dev/null --dev-bind /dev/urandom /dev/urandom --dev-bind /dev/zero /dev/zero \
		--setenv STORY "$1" --setenv CUT "$2" --setenv HOW "$3" /bin/sh /box.sh 2>"$d.err"
	rc=$?
	[ ! -s "$d/bugs" ] || { echo "BUG forbidden: $(sort -u "$d/bugs" | head -3)"; rc=1; }
	for v in 3:stock.kernel 5:stock.root; do
		[ -n "${ODD:-}" ] || cmp -s "$d/dev/ubi0_${v%:*}" "$d/img/${v#*:}" || { echo "BUG bank 2 was written"; rc=1; }
	done
	for v in 6 7 8 9 10; do
		[ "$(cat "$d/dev/ubi0_$v")" = "volume $v" ] || { echo "BUG volume $v was written"; rc=1; }
	done
	return $rc
}

# the first run also makes this image one that has worked before
box story_guard 0 - > "$T/out" || { cat "$T/out" "$T/run.$$.err"; echo "FAIL  a plain start does not work"; exit 1; }
cp "$T/run.$$/env/"* "$R/env/"; cp "$R/env/"* "$R/env.ok/"

# --- every step goes wrong in every way ------------------------------------------------
one() { # <story> <step> <how>
	local out rc
	out=$(box "$@"); rc=$?
	if [ $rc != 0 ] || grep -q BUG <<<"$out"; then
		echo "FAIL  $1, step $2, $3: $(tail -n 3 <<<"$out" | tr '\n' ' ') $(tail -n 2 "$T/run.$BASHPID.err" 2>/dev/null)"
	else
		echo "$1 $2 $3: $out"
	fi
	rm -rf "$T/run.$BASHPID"*
}
export -f one box 2>/dev/null
for story in story_upgrade story_early story_guard story_keep story_stock story_uboot1 story_uboot0 story_mend1 story_mend2; do
	read -r steps rc end _ < <(one $story 0 - | sed 's/^[^:]*: //')
	case $story in story_stock | story_uboot?) wanted=stock ;; *) wanted=openwrt ;; esac
	if [ "$end" = $wanted ]; then echo "ok    ${story#story_}: $steps steps, ends in $end"
	else echo "FAIL  ${story#story_}: '$steps $rc $end', wanted $wanted"; FAILED=1; continue; fi
	n=0
	for ((i = 1; i <= steps; i++)); do
		for how in before half after fail failhalf wrong; do
			one $story $i $how >> "$T/$story" &
			n=$((n + 1)); [ $((n % 8)) != 0 ] || wait
		done
	done
	wait
	if grep '^FAIL' "$T/$story"; then FAILED=1
	else echo "ok    ${story#story_}: $n ways to go wrong. Ends in OpenWrt $(grep -c 'openwrt' "$T/$story") times, in stock $(grep -c 'stock *$\|stock [^ ]*$' "$T/$story") times"; fi
done

# --- the rest, one story each -----------------------------------------------------------
for story in story_crash story_odd story_noway story_health story_broken story_readonly story_held story_env story_refuse; do
	echo "== ${story#story_}"
	ODD=1 box $story 0 - || { FAILED=1; tail -n 5 "$T/run.$$.err"; }
done

echo "== both copies of the environment lost"
cp -a "$R" "$T/lost"
python3 - "$TOP/tests/uboot-start.py" "$BACKUP/mtd0-uboot.bin" "$T/lost/env" <<'EOF'
import importlib.util, sys, zlib
spec = importlib.util.spec_from_file_location("uboot", sys.argv[1])
uboot = importlib.util.module_from_spec(spec)
spec.loader.exec_module(uboot)
code, at = uboot.unpack(open(sys.argv[2], "rb").read())
data = bytes(code[at:code.index(b"\0\0", at)]).ljust(0x1f000 - 5, b"\0")
# U-Boot saves it at once ("factory_check"): one copy has it then
open(sys.argv[3] + "/1", "wb").write(zlib.crc32(data).to_bytes(4, "little") + b"\1" + data)
open(sys.argv[3] + "/2", "wb").write(b"\xff" * 0x1f000)
EOF
ODD=1 box story_lost 0 - "$T/lost" || { FAILED=1; tail -n 5 "$T/run.$$.err"; }

# --- the made-up U-Boot against the real one ----------------------------------------------
echo "== the bank U-Boot picks, here and in the real U-Boot"
ODD=1 box story_table 0 - > "$T/table"
grep -v '^mt41p_next ' "$T/table" > "$T/ours"
if grep '^mt41p_next ' "$T/table" || [ ! -s "$T/ours" ]; then echo "FAIL  boot-guard would say something else"; FAILED=1
else echo "ok    mt41p_next says the same for all $(grep -c : "$T/ours") settings of the flags"; fi
if python3 -c 'import unicorn' 2>/dev/null; then
	python3 "$TOP/tests/uboot-start.py" --flags "$BACKUP/mtd0-uboot.bin" "$R/env/1" > "$T/real"
	if [ -s "$T/real" ] && diff "$T/real" "$T/ours"; then echo "ok    the same for all $(grep -c : "$T/real") settings of the flags"; else echo "FAIL  they differ"; FAILED=1; fi
else
	echo "NOTE  no python-unicorn: not compared"
fi

[ $FAILED = 0 ] && echo "Stock is always within reach." || echo "THERE IS A WAY TO LOSE THE ROUTER."
exit $FAILED
