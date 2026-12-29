#!/usr/bin/env bash
# Does tools/try-image.sh restart into an image only when the way back is there?
# And only when stock will leave its WiFi alone afterwards?
# Does --no-restart do the same without the restart?
# Does it write nothing on another board, and with another boot script of U-Boot?
# Does it say what is missing on the PC?
# Runs it against a made-up router, a folder with bwrap as its walls:
#   tests/try-image.sh
# No router is contacted. Needs bwrap and flock. The image checks are left out.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
bad=0

LIB=device/files/lib/upgrade/mt41p-bank.sh
mkdir -p "$T"/top/{tools,tests,bin,python} "$T/top/${LIB%/*}"
cp "$here"/../tools/{try-image,stock-wifi}.sh "$T/top/tools/"
echo 'CONFIG_TARGET_PREINIT_IP="192.0.2.1"' >"$T/top/device/diffconfig"
printf '#!/bin/sh\necho "$*" >>"$R/checked"; echo ok; ! [ -e "$R/flags" ] || echo "ok    environment: fw_setenv is there"\n' >"$T/top/device/check-image.sh"
# U-Boot starts the names in $R/names
cat >"$T/top/tests/uboot-start.py" <<'EOF'
import os, sys
r = os.environ["R"]
name = sys.argv[sys.argv.index("--config") + 1] if "--config" in sys.argv else "en7523-sutlej-mt41p"
print(name, file=open(r + "/checked", "a"))
if name not in open(r + "/names").read().split():
    sys.exit("can't get kernel image")
print("ok")
EOF
# ssh to the computer next to the router: nothing to watch
printf '#!/bin/sh\necho "watched from $4"; [ ! -e "$R/no-key" ] || exit 255\n' >"$T/top/bin/ssh"
chmod +x "$T/top/device/check-image.sh" "$T/top/bin/ssh"
# The programs for the checks that are left out here, and a copy of U-Boot
for p in dtc fdtget fdtput xz unsquashfs; do ln -s /bin/true "$T/top/bin/$p"; done
: >"$T/top/python/unicorn.py"
echo U-Boot >"$T/uboot.bin"
# U-Boot's script that picks the bank, made up, and its sum where the tool looks for it.
# tests/bank-model.sh tries the real ones
BOOTCMD='run fallback_check; run bootcmd_proper' FALLBACK='if test ${boot_try} -eq 0; then env save; fi'
cp "$here/../$LIB" "$T/top/$LIB"
sum=$(. "$T/top/$LIB"; printf '%s\n' "$BOOTCMD" "$FALLBACK" | mt41p_script)
sed -i "s/^MT41P_SCRIPT=.*/MT41P_SCRIPT=$sum/" "$T/top/$LIB"
head -c 5000 /dev/urandom >"$T/boot.itb"
head -c 9000 /dev/urandom >"$T/rootfs"

# The router: one command per call, like ssh. $R holds its files.
cat >"$T/router" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
: "${R:?}"
[ ! -e "$R/gone" ] || exit 255
rc=0
bwrap --unshare-all --die-with-parent --ro-bind /usr /usr --symlink usr/bin /bin --symlink usr/lib /lib \
	--symlink usr/lib64 /lib64 --bind "$R" /r --bind "$R/dev" /dev --bind "$R/sys" /sys --bind "$R/run" /var/run \
	--bind "$R/proc" /proc --bind "$R/etc" /etc --bind "$R/tmp" /tmp --setenv PATH /r/bin:/usr/bin \
	bash -c "$1
r=\$?; wait; exit \$r" || rc=$?
exit $rc
EOF
chmod +x "$T/router"

new_router() {
	R=$T/r; rm -rf "$R"
	mkdir -p "$R"/{bin,dev,etc,run,tmp,proc/self,sys/class/block/ubiblock0_5,sys/class/ubi/ubi0_2,sys/class/ubi/ubi0_4}
	echo '30 1 254:5 / /rom ro - squashfs x ro' >"$R/proc/self/mountinfo"
	echo console=ttyS0 >"$R/proc/cmdline"
	: >"$R/proc/mounts"; : >"$R/dev/null"; : >"$R/dev/ubi0_2"; : >"$R/dev/ubi0_4"
	echo 254:5 >"$R/sys/class/block/ubiblock0_5/dev"
	echo boot1 >"$R/sys/class/ubi/ubi0_2/name"; echo 3682304 >"$R/sys/class/ubi/ubi0_2/data_bytes"
	echo rootfs1 >"$R/sys/class/ubi/ubi0_4/name"; echo 21839872 >"$R/sys/class/ubi/ubi0_4/data_bytes"
	echo "80.0 1.0" >"$R/run/boot_complete"
	printf 'active_image=2\nnew_image=-1\nboot_try=-1\nboot_try_max=-1\nboardid=en7523-sutlej-mt41p\n' >"$R/env"
	printf '%s\n' "bootcmd=$BOOTCMD" "fallback_check=$FALLBACK" >>"$R/env"
	cat >"$R/bin/fw_printenv" <<'EOF'
#!/bin/sh
[ "$1" != -n ] || { sed -n "s/^$2=//p" /r/env; exit; }
for v; do grep "^$v=" /r/env; done
EOF
	cat >"$R/bin/fw_setenv" <<'EOF'
#!/bin/sh
# a new name is added, a name without a value deleted
while read -r k v; do
	if [ -z "$v" ]; then sed -i "/^$k=/d" /r/env
	elif grep -q "^$k=" /r/env; then sed -i "s/^$k=.*/$k=$v/" /r/env
	else echo "$k=$v" >>/r/env; fi
done
echo flags >>/r/did
# stock's ack_boot_success comes just after us
[ ! -e /r/late ] || { rm /r/late; echo late >>/r/did; : >/r/late2; }
EOF
	cat >"$R/bin/sync" <<'EOF'
#!/bin/sh
[ ! -e /r/late2 ] || { rm /r/late2; sed -i 's/^boot_try=.*/boot_try=-1/' /r/env; }
EOF
	cat >"$R/bin/ubiupdatevol" <<'EOF'
#!/bin/sh
echo "wrote $1" >>/r/did
[ "$2" = --truncate ] && : >"$1" || cat "$2" >"$1"
EOF
	cat >"$R/bin/ubus" <<'EOF'
#!/bin/sh
[ ! -e /r/no-xpon ] || exit 4
[ "$1" != list ] || exit 0
printf '\t"ONUState": "O1",\n\t"RxPower": -40,\n\t"Bias": 0,\n'
EOF
	printf '#!/bin/sh\necho restart >>/r/did\n' >"$R/bin/reboot"
	chmod +x "$R"/bin/*
	: >"$R/did"
	echo en7523-sutlej-mt41p en7523-sutlej >"$R/names"
}

# try <name> <0 or 1: may it restart> <flags afterwards> [writes nothing]
# With OPT=--no-restart it never may, and 1 means that it ends well. Then stock's WiFi
# driver has to be kept out by extra. Otherwise extra has to be what it was.
OPT=
SEEN=--stock-was-seen-with-extra
KEPT_OUT=module_blacklist=mt_whnat
# what the owner of the router sets, and the programs of the PC
WATCH=(WATCH_FROM=me@pc) ROUTER=$T/router UBOOT=$T/uboot.bin PROGRAMS=$T/top/bin:$PATH
extra() { sed -n 's/^extra=//p' "$R/env"; }
try() {
	local rc=0 flags restarted extra
	extra=$([ "$2" = 1 ] && echo "$KEPT_OUT" || extra)
	env -u WATCH_FROM -u MAC "${WATCH[@]}" PATH="$PROGRAMS" PYTHONPATH="$T/top/python" R="$R" ROUTER="$ROUTER" UBOOT="$UBOOT" "$BASH" "$T/top/tools/try-image.sh" $OPT $SEEN "$T/boot.itb" "$T/rootfs" >"$T/log" 2>&1 || rc=$?
	for _ in 1 2 3 4 5; do grep -q restart "$R/did" && break; sleep 0.4; done
	restarted=$(grep -c restart "$R/did" || true)
	flags=$(sed -n 's/^\(active_image\|new_image\|boot_try\)=//p' "$R/env" | paste -sd/)
	if [ "$restarted" = "$([ -n "$OPT" ] && echo 0 || echo "$2")" ] && [ "$flags" = "$3" ] && [ "$((rc == 0))" = "$2" ] && [ "$(extra)" = "$extra" ] &&
		{ [ -z "${4:-}" ] || [ ! -s "$R/did" ]; }; then
		echo "ok    $1"
	else
		bad=1
		echo "FAIL  $1: exit $rc, restarts $restarted, flags $flags, extra $(extra)"
		sed 's/^/      /' "$T/log" "$R/did"
	fi
}
ok() { local what=$1; shift; if "$@"; then echo "ok    $what"; else bad=1; echo "FAIL  $what"; fi; }
said() { grep -qF -- "$1" "$T/log"; }
# "put back" is only said when the router has said so
back() { said ', put back.' && ! said 'NOT known'; }
not_back() { said 'NOT known that they are right again' && ! said ', put back.'; }

new_router
try "stock at rest: written, flags set, one restart" 1 1/1/1
grep -v restart "$R/did" >"$T/did"
cmp -s "$T/boot.itb" "$R/dev/ubi0_2" && cmp -s "$T/rootfs" "$R/dev/ubi0_4" && echo "ok    both files are in bank 1" ||
	{ bad=1; echo "FAIL  bank 1 is not what was given"; }
ok "and it was watched" said 'watched from me@pc'

# Is it this board, and does its U-Boot do what we know?
sister() { new_router; sed -i 's/^boardid=.*/boardid=en7523-sutlej-mt41e/' "$R/env"; }
sister
try "another board with the same volumes: nothing is written" 0 2/-1/-1 nothing
ok "and it says so" said 'does not say boardid=en7523-sutlej-mt41p'
sister; : >"$R/no-xpon"; printf '#!/bin/sh\necho started >>/r/did\n' >"$R/bin/start-stop-daemon"; chmod +x "$R/bin/start-stop-daemon"
try "another board, and stock's program for the light does not run: it is not started" 0 2/-1/-1 nothing
new_router; sed -i '/^boardid=/d' "$R/env"
try "no name of a board: nothing is written" 0 2/-1/-1 nothing
new_router; sed -i '/^fallback_check=/s/-eq 0/-eq 1/' "$R/env"
try "another script that picks the bank: nothing is written" 0 2/-1/-1 nothing
ok "and it says so" said 'U-Boot picks the bank here with another script than the one we know'
new_router; sed -i 's/^bootcmd=.*/bootcmd=run bootcmd_proper/' "$R/env"
try "a bootcmd that does not ask that script: nothing is written" 0 2/-1/-1 nothing
new_router; sed -i '/^bootcmd=/d; /^fallback_check=/d' "$R/env"
try "no script at all: nothing is written" 0 2/-1/-1 nothing

# Who watches after the restart
old=("${WATCH[@]}")
WATCH=(MAC=me@old)
new_router
try "MAC, the old name of WATCH_FROM: one restart" 1 1/1/1
ok "and it was watched from there" said 'watched from me@old'
WATCH=(MAC=me@old WATCH_FROM=me@new)
new_router
try "both names: one restart" 1 1/1/1
ok "and it was watched from the new one" said 'watched from me@new'
WATCH=()
new_router
try "nobody to watch from: one restart, and it ends well" 1 1/1/1
ok "and it says that nobody watches, and what to do" eval 'said "nobody watches from here (WATCH_FROM)" && said "The image should answer at 192.0.2.1" && said "Leave the plug in for five" && ! said "watched from"'
{ cat "$T/router"; echo '# ssh -J me@jump root@router'; } >"$T/router-jump"; chmod +x "$T/router-jump"
ROUTER=$T/router-jump
new_router
try "the login command goes through a computer: one restart" 1 1/1/1
ok "and it was watched from there" said 'watched from me@jump'
ROUTER=$T/router WATCH=("${old[@]}")
new_router; : >"$R/no-key"
try "the computer to watch from takes no key: one restart, and it ends well" 1 1/1/1
ok "and it says that nobody watches" eval 'said "nobody watches: me@pc did not take an SSH key" && said "Leave the plug in for five"'

# What is missing on the PC. The programs without some of them
lacks() { # <programs>...
	local d p
	rm -rf "$T/some"; mkdir "$T/some"
	IFS=: read -ra d <<<"$PATH"
	for p in "${d[@]}"; do ln -s "$p"/* "$T/some/" 2>/dev/null || true; done
	ln -sf "$T"/top/bin/* "$T/some/"
	for p; do rm -f "$T/some/$p"; done
	PROGRAMS=$T/some
}
new_router; lacks dtc unsquashfs
try "two programs are missing: nothing is written" 0 2/-1/-1 nothing
ok "and it names them and the place to read" said 'not on this PC: dtc, unsquashfs. See "Install" in README.md'
ok "and it had asked nobody before" [ ! -e "$R/checked" ]
new_router; lacks ssh; WATCH=()
try "no ssh, and nobody to watch from: one restart" 1 1/1/1
new_router; WATCH=("${old[@]}")
try "no ssh, but a computer to watch from: nothing is written" 0 2/-1/-1 nothing
ok "and it says so" said 'not on this PC: ssh.'
new_router; lacks stat; printf '#!/bin/sh\necho "stat: illegal option -- c" >&2; exit 1\n' >"$T/some/stat"; chmod +x "$T/some/stat"
try "the programs of a Mac: nothing is written" 0 2/-1/-1 nothing
ok "and it says so" said 'this needs the programs of a Linux PC'
PROGRAMS=$T/top/bin:$PATH
new_router; mv "$T"/top/python/unicorn.py "$T/"; echo 'raise ImportError' >"$T/top/python/unicorn.py"
try "Python without its module: nothing is written" 0 2/-1/-1 nothing
ok "and it says so" said 'python3 with the module unicorn'
mv "$T/unicorn.py" "$T/top/python/"
new_router; ROUTER=$T/no-such-file
try "no login command: nothing is written" 0 2/-1/-1 nothing
ok "and it says so, and where to read" eval 'said "there is no login command $T/no-such-file" && said "See \"Install\" in README.md"'
ROUTER=
try "nor one in backups/: nothing is written" 0 2/-1/-1 nothing
ok "and it says where it looked" said "there is no login command $T/top/backups/router/r"
ROUTER=$T/router UBOOT=
try "no copy of U-Boot in backups/: nothing is written" 0 2/-1/-1 nothing
ok "and it says so, and where to read" eval 'said "no copy of the router'"'"'s U-Boot. It is mtd0 of your own backup" && said "See \"Install\" in README.md"'
mkdir -p "$T/top/backups/flash-2026-01-01"; echo U-Boot >"$T/top/backups/flash-2026-01-01/mtd0-uboot.bin"
new_router
try "a copy of U-Boot in backups/: one restart" 1 1/1/1
UBOOT=$T/uboot.bin

# stock's program for the light gave up in a busy start
new_router; : >"$R/no-xpon"; printf '#!/bin/sh\n[ "$*" = "-S -b -x /userfs/bin/ponmgr_cfg" ] && rm /r/no-xpon\n' >"$R/bin/start-stop-daemon"; chmod +x "$R/bin/start-stop-daemon"
try "the fibre status program had given up: started again, then as always" 1 1/1/1
# it comes up only when stock knows a version of bank 1, as with a half written rootfs1
new_router; : >"$R/no-xpon"; mkdir -p "$R/tmp/fwbank/1"; echo old >"$R/tmp/fwbank/1/iop_version"
printf '#!/bin/sh\n[ -s /tmp/fwbank/1/iop_version ] && [ -e /tmp/fwbank/1/iop_version_sw ] && rm /r/no-xpon\n' >"$R/bin/start-stop-daemon"; chmod +x "$R/bin/start-stop-daemon"
try "a half written rootfs1: stock is told a version, then as always" 1 1/1/1
ok "and a version that was there stays" grep -qx old "$R/tmp/fwbank/1/iop_version"
new_router; : >"$R/no-xpon"; printf '#!/bin/sh\n' >"$R/bin/start-stop-daemon"; cp "$R"/bin/{start-stop-daemon,sleep}; chmod +x "$R"/bin/s*
try "the fibre status program does not come up: nothing is written" 0 2/-1/-1 nothing
ok "and it says why" said 'wanted: ONUState=O1'
# extra, that keeps stock's WiFi driver out
# stock runs without it already, and the start before ended with the line $1
kept_out() {
	new_router; echo "extra=$KEPT_OUT" >>"$R/env"; echo "console=ttyS0 $KEPT_OUT" >"$R/proc/cmdline"
	mkdir -p "$R"/sys/{fs/pstore,module/pstore/parameters}; echo ramoops >"$R/sys/module/pstore/parameters/backend"
	echo 'pstore /sys/fs/pstore pstore rw 0 0' >"$R/proc/mounts"
	printf 'x\n[   95.1] %s\n\nNo errors detected\n' "$1" >"$R/sys/fs/pstore/console-ramoops-0"
}
new_router; sed -i 's/^while.*/& [ $k != extra ] || continue/' "$R/bin/fw_setenv"
try "extra was not saved: no restart, flags put back" 0 2/2/-1
ok "and it says so" back
new_router; sed -i 's/^while.*/& [ $k = extra ] || continue/' "$R/bin/fw_setenv"
try "only extra was saved: no restart, and extra is out again" 0 2/-1/-1
new_router; echo extra=quiet >>"$R/env"
try "extra holds something else: nothing is written" 0 2/-1/-1 nothing
kept_out "reboot: Restarting system"
try "extra is there already, the start before ended by a restart: goes on" 1 1/1/1
kept_out "reboot: Restarting system"; : >"$R/late"
try "extra was there already, and the flags have to be put back: extra stays" 0 2/2/-1
ok "and it says so" back
kept_out "reboot: Restarting system"; echo ': >/r/gone' >>"$R/bin/fw_setenv"
try "no answer any more after the flags: no restart, nothing put back" 0 1/1/1
ok "and it does not say that it did" not_back
kept_out "reboot: Restarting system"; : >"$R/late"
sed -i 's/^while.*/& [ ! -e \/r\/stuck ] || continue/' "$R/bin/fw_setenv"; echo ': >/r/stuck' >>"$R/bin/fw_setenv"
try "the flags came out wrong and cannot be written again: no restart" 0 1/1/-1
ok "and it says that they are not right" not_back
ok "and what they are" said "The router says now: active_image=1 new_image=1 boot_try=-1 extra=$KEPT_OUT."
kept_out "a trace"
try "extra is there already, the start before broke off: nothing is written" 0 2/-1/-1 nothing
# Trial A: has stock been seen to finish a start with extra?
SEEN=
new_router
try "nobody has seen stock start with extra: nothing is written" 0 2/-1/-1 nothing
ok "and it says what comes first" said "First Trial A in notes/way-back.md"
kept_out "reboot: Restarting system"; echo console=ttyS0 >"$R/proc/cmdline"; mkdir -p "$R/sys/class/ieee80211/phy0"
try "extra is set, but stock was started before that: nothing is written" 0 2/-1/-1 nothing
kept_out "reboot: Restarting system"
try "stock runs with extra now: goes on without the word" 1 1/1/1
kept_out "reboot: Restarting system"; rm "$R/sys/fs/pstore/console-ramoops-0"
try "stock came up with extra only after a power cut: nothing is written" 0 2/-1/-1 nothing
ok "and it says what comes first" said "First Trial A in notes/way-back.md"
kept_out "reboot: Restarting system"; rm "$R/run/boot_complete"
try "it runs with extra, but has not finished: nothing is written" 0 2/-1/-1 nothing
SEEN=--stock-was-seen-with-extra
new_router; rm "$R/run/boot_complete"
try "stock is still starting: nothing is written" 0 2/-1/-1 nothing
new_router; : >"$R/late"
try "stock sets boot_try=-1 after the flags: no restart, flags put back" 0 2/2/-1
ok "and it says so" back
new_router; sed -i 's/^active_image=.*/active_image=1/' "$R/env"
try "bank 1 is the active one: nothing is written" 0 1/-1/-1 nothing
new_router; printf '#!/bin/sh\ncat >/dev/null; echo flags >>/r/did; sed -i "s/^boot_try=.*/boot_try=1/" /r/env\n' >"$R/bin/fw_setenv"
try "only one flag is saved: no restart" 0 2/-1/1
new_router; mkdir "$R/sys/class/ubi/ubi0_11"; echo rootfs_data >"$R/sys/class/ubi/ubi0_11/name"
try "there is a volume with settings: goes on" 1 1/1/1
grep -q "NOTE: OpenWrt has a volume for its settings" "$T/log" && echo "ok    and says so" || { bad=1; echo "FAIL  and says so"; }

# the same without the restart, for a start after a power cut
no_plug() { ! said 'Pull the power plug'; }
OPT=--no-restart
new_router
try "--no-restart: written, flags set, no restart" 1 1/1/1
ok "it did the same up to there, in the same order" cmp "$T/did" "$R/did"
ok "both files are in bank 1" eval 'cmp -s "$T/boot.itb" "$R/dev/ubi0_2" && cmp -s "$T/rootfs" "$R/dev/ubi0_4"'
ok "it says: fibre out, then the plug" eval 'sed -n "/Take the fibre out/,\$p" "$T/log" | grep -q "Pull the power plug"'
ok "by hand it takes extra out again, too" grep -qF 'boot_try -1\nextra\n' "$T/log"
new_router; rm "$R/run/boot_complete"
try "--no-restart, stock is still starting: nothing is written" 0 2/-1/-1 nothing
ok "no word of the plug" no_plug
new_router; sed -i 's/-40/-20/' "$R/bin/ubus"
try "--no-restart, light on the fibre: nothing is written" 0 2/-1/-1 nothing
ok "no word of the plug" no_plug
new_router; : >"$R/late"
try "--no-restart, stock sets boot_try=-1 after the flags: put back" 0 2/2/-1
ok "no word of the plug" no_plug
OPT=
# The image may write the flash
unset KERNEL_CONFIG
export WRITABLE=1
new_router
try "may write, without the kernel's .config: nothing is written" 0 2/-1/-1 nothing
export KERNEL_CONFIG=/some/.config
new_router; echo en7523-sutlej-mt41p >"$R/names"
try "may write, and U-Boot without its environment does not start it: nothing is written" 0 2/-1/-1 nothing
new_router
try "may write, everything is right: one restart" 1 1/1/1
[ "$(cat "$R/checked")" = "--writable $T/boot.itb $T/rootfs /some/.config
en7523-sutlej-mt41p
en7523-sutlej" ] && echo "ok    and it was checked for that, with both names" || { bad=1; echo "FAIL  checked:"; cat "$R/checked"; }
ok "and it says which image that is" grep -q "This image can write the flash, but not the boot flags" "$T/log"
ok "with the sums of both files" [ "$(sed -n 's/.* SHA-256 \([0-9a-f]\{16\}\) .*/\1/p' "$T/log" | xargs)" = "$(cat "$T/boot.itb" | sha256sum | cut -c1-16) $(cat "$T/rootfs" | sha256sum | cut -c1-16)" ]
new_router; : >"$R/flags"
try "may write the boot flags, too, and nobody said so: nothing is written" 0 2/-1/-1 nothing
WRITABLE=flags
new_router; : >"$R/flags"
try "may write the boot flags, too, with that word: one restart" 1 1/1/1
new_router
try "that word for an image that cannot: nothing is written" 0 2/-1/-1 nothing
unset WRITABLE KERNEL_CONFIG
new_router; echo en7523-sutlej-mt41p >"$R/names"
try "read-only, with one name as before: one restart" 1 1/1/1
[ $bad = 0 ] && echo "It restarts only with a way back." || exit 1
