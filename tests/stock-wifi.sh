#!/usr/bin/env bash
# Does tools/stock-wifi.sh give stock its WiFi driver back only when the chip is
# alive? Runs it against a made-up router, a folder with bwrap as its walls:
#   tests/stock-wifi.sh
# No router is contacted. Needs bwrap.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
# a copy of the tools, without anybody's backups/
TOP=$T/top HOME=$T/home
export HOME
mkdir -p "$TOP/tools" "$HOME"
cp "$here"/../tools/{try-image,stock-wifi}.sh "$TOP/tools/"
OUT=module_blacklist=mt_whnat
bad=0

# One command per call, like ssh. $R holds the router's files
cat >"$T/router" <<'EOF'
#!/bin/sh
[ ! -e "$R/gone" ] || exit 255
exec bwrap --unshare-all --die-with-parent --ro-bind /usr /usr --symlink usr/bin /bin --symlink usr/lib /lib --symlink usr/lib64 /lib64 \
	--bind "$R" /r --bind "$R/dev" /dev --bind "$R/sys" /sys --bind "$R/run" /var/run --bind "$R/proc" /proc --setenv PATH /r/bin:/usr/bin \
	sh -c "$1
r=\$?; wait; exit \$r"
EOF
chmod +x "$T/router"

# stock <extra in the environment> <in the command line> <WiFi: runs or none> <end of the start before> [<its message>]
stock() {
	export R=$T/r; rm -rf "$R"
	mkdir -p "$R"/{bin,dev,run,proc/self,sys/class/block/ubiblock0_5,sys/class/ieee80211,sys/module/pstore/parameters,sys/fs/pstore}
	: >"$R/dev/null"; : >"$R/did"
	echo '30 1 254:5 / /rom ro - squashfs x ro' >"$R/proc/self/mountinfo"
	echo 254:5 >"$R/sys/class/block/ubiblock0_5/dev"
	echo "80.0 1.0" >"$R/run/boot_complete"
	echo "console=ttyS0 root=/dev/ubiblock0_5 $2" >"$R/proc/cmdline"
	echo 'pstore /sys/fs/pstore pstore rw 0 0' >"$R/proc/mounts"
	echo ramoops >"$R/sys/module/pstore/parameters/backend"
	[ "$3" = none ] || mkdir "$R/sys/class/ieee80211/phy0"
	case $4 in
	power) ;;
	unknown) echo '(null)' >"$R/sys/module/pstore/parameters/backend" ;;
	restart) printf 'x\n<0>[   95.1] reboot: Restarting system\n\nNo errors detected\n' >"$R/sys/fs/pstore/console-ramoops-0" ;;
	chip) printf '[  700.1] %s\n<0>[   95.1] reboot: Restarting system\n\nNo errors detected\n' "$5" >"$R/sys/fs/pstore/console-ramoops-0" ;;
	broke) printf '<0>[   95.1] reboot: Restarting system\n1\n2\n3\n4\n[  730.6] a trace\n\nNo errors detected\n' >"$R/sys/fs/pstore/console-ramoops-0" ;;
	esac
	printf 'active_image=2\nnew_image=-1\nboot_try=-1\nboot_try_max=-1\n' >"$R/env"
	[ -z "$1" ] || echo "extra=$1" >>"$R/env"
	cat >"$R/bin/fw_printenv" <<'EOF'
#!/bin/sh
sed -n "s/^$2=//p" /r/env
grep -q "^$2=" /r/env || { echo "## Error: \"$2\" not defined" >&2; exit 1; }
EOF
	cat >"$R/bin/fw_setenv" <<'EOF'
#!/bin/sh
echo wrote >>/r/did
[ ! -e /r/stuck ] || exit 1
sed -i "/^$1=/d" /r/env
[ -z "$2" ] || echo "$1=$2" >>/r/env
EOF
	printf '#!/bin/sh\necho restart >>/r/did\n' >"$R/bin/reboot"
	printf '#!/bin/sh\n' >"$R/bin/sync"
	chmod +x "$R"/bin/*
}

ROUTER=$T/router
# try <name> <arguments> <0 or 1: ends well> <what it did> <extra afterwards> [<it says this>]
try() {
	local rc=0 did extra
	ROUTER=$ROUTER bash "$TOP/tools/stock-wifi.sh" $2 >"$T/log" 2>&1 || rc=$?
	[ "$4" != restart ] && [ "$4" != "wrote restart" ] || for _ in 1 2 3 4 5; do grep -q restart "$R/did" && break; sleep 0.4; done
	did=$(paste -sd' ' "$R/did") extra=$(sed -n 's/^extra=//p' "$R/env")
	if [ "$((rc == 0))" = "$3" ] && [ "$did" = "$4" ] && [ "$extra" = "$5" ] && grep -qF -- "${6:-}" "$T/log"; then
		echo "ok    $1"
	else
		bad=1
		echo "FAIL  $1: exit $rc, did '$did', extra '$extra'"
		sed 's/^/      /' "$T/log"
	fi
}
PULL="pull the plug, wait half a minute"

# After a freeze. extra was set before it, so stock came up
stock "$OUT" "$OUT" none broke
try "after a freeze: says so, with the plug" "" 0 "" "$OUT" "To bring WiFi back: $PULL"
try "and the log first" "" 0 "" "$OUT" "First keep the log"
try "after a freeze, on: nothing is changed" on 0 "" "$OUT" "Then $PULL"
try "and the log first" on 0 "" "$OUT" "First keep the log"
try "after a freeze, on --chip-was-fine: still nothing" "on --chip-was-fine" 0 "" "$OUT" "Then $PULL"
stock "$OUT" "$OUT" none power
try "the plug was pulled: says what comes next" "" 1 "" "$OUT" "To bring WiFi back: tools/stock-wifi.sh on"
try "and that removed files look the same" "" 1 "" "$OUT" "removed the files in /sys/fs/pstore: if nobody pulled the plug, do that first"
try "the plug was pulled, on: extra out, restart" on 1 "wrote restart" ""
# The chip failed, and then the restart was a proper one. The words of the drivers
for line in "mt7915e 0000:02:00.0: phy0 indicated firmware crash, attempting recovery" \
	"mt7915e 0001:01:00.0: Message 00005aed (seq 1) timeout" \
	"mt7915e 0001:01:00.0: chip full reset failed" \
	"airoha-wed 1fa03000.wed: the WiFi chip is lost: a full reset failed, the unit is off" \
	"mt7915e 0001:01:00.0: WiFi is off until the router is restarted: no answer to a command with the WED attached"; do
	stock "$OUT" "$OUT" none chip "$line"
	try "${line#*: }: the plug" "" 0 "" "$OUT" "To bring WiFi back: $PULL"
	try "the same, on --chip-was-fine: nothing is changed" "on --chip-was-fine" 0 "" "$OUT" "Then $PULL"
done
# Everything went well all the time
stock "$OUT" "$OUT" none restart
try "after a restart: says what comes next" "" 1 "" "$OUT" "To bring WiFi back: $PULL"
try "and that a freeze before that would not show" "" 1 "" "$OUT" "written over their log, also over that of a freeze"
try "after a restart, on: wants to know about older starts" on 0 "" "$OUT" "on --chip-was-fine"
try "after a restart, on --chip-was-fine: extra out, restart" "on --chip-was-fine" 1 "wrote restart" ""
stock "$OUT" "$OUT" none unknown
try "no log to look at, on: nothing is changed" on 0 "" "$OUT" "$PULL"
stock "$OUT" "" runs restart
try "WiFi runs, so the chip is alive, on: extra out, restart" on 1 "wrote restart" ""
stock "$OUT" "" runs broke
try "the same after a freeze, on: extra out, but the log before the restart" on 0 wrote "" "NOT restarted. First keep the log"
stock "" "" runs restart
try "stock as it is shipped: nothing to do" "" 1 "" "" "Nothing to do"
try "the same, on" on 1 "" "" "Nothing to do"
try "off: extra set, restart" off 1 "wrote restart" "$OUT"
stock "$OUT" "$OUT" none restart
try "off a second time: nothing to do" off 1 "" "$OUT" "Nothing to do"
# extra went out by hand, without the plug
stock "" "$OUT" none broke
try "extra was taken out after a freeze: the plug" "" 0 "" "" "To bring WiFi back: $PULL"
try "the same, on: no restart" on 0 "" "" "Then $PULL"
try "the same, off: extra set again, but the log before the restart" off 0 wrote "$OUT" "NOT restarted. First keep the log"
stock "" "" runs broke
try "a freeze, and WiFi came back: the log is still there to be kept" "" 1 "" "" "First keep the log"
try "a freeze, and WiFi came back, off: the log before the restart" off 0 wrote "$OUT" "$T/router 'cat /sys/fs/pstore/console-ramoops-0' >$HOME/mt41p-"
# keeps <folder>: the command it prints, as it is printed, puts the log in there
keeps() {
	local say=ok
	rm -f "$1"/*
	bash -c "$(sed -n 's/.*writes over it: \(.*\.txt\).*/\1/p' "$T/log" | head -n 1)" 2>&1 || say=FAIL
	cmp -s "$1"/mt41p-*.txt "$R/sys/fs/pstore/console-ramoops-0" || say=FAIL
	[ $say = ok ] || bad=1
	echo "$say    the command it prints keeps the log in ${1#"$T"/}"
}
keeps "$HOME"
mkdir -p "$TOP/backups/logs"
stock "" "" runs broke
try "the same, with a folder backups/logs: the log goes there" "" 1 "" "" "'cat /sys/fs/pstore/console-ramoops-0' >$TOP/backups/logs/mt41p-"
keeps "$TOP/backups/logs"
rm -r "$TOP/backups"
stock "" "" none restart
try "WiFi should be there and is not: the plug" "" 0 "" "" "To bring WiFi back: $PULL"
try "the same, off: what this start says about it before the restart" off 0 wrote "$OUT" "$T/router 'dmesg' >$HOME/mt41p-"
# Not the time or the place for it
stock "$OUT" "$OUT" none power; : >"$R/stuck"
try "extra cannot be written: no restart" on 0 wrote "$OUT" "NOT restarted"
stock "" "" runs restart; : >"$R/stuck"
try "the same, off: no restart" off 0 wrote "" "NOT restarted"
stock "$OUT" "$OUT" none power; rm "$R/run/boot_complete"
try "stock is still starting: nothing is changed" on 0 "" "$OUT" "still starting"
stock "$OUT" "$OUT" none power; sed -i 's/^active_image=.*/active_image=1/; s/^boot_try=.*/boot_try=1/' "$R/env"
try "the next start is not stock: nothing is changed" on 0 "" "$OUT" "1/1 and not 2/-1"
stock "$OUT" "$OUT" none power; : >"$R/env"
try "the environment cannot be read: nothing is changed" on 0 "" "" "Cannot get UBI information"
stock quiet quiet runs restart
try "extra holds something else: nothing is changed" on 0 "" quiet "something else"
stock "" "" runs restart; echo 254:4 >"$R/sys/class/block/ubiblock0_5/dev"
try "not stock: nothing is changed" off 0 "" "" "not stock"
stock "" "" runs restart; : >"$R/gone"
try "no answer: says when to pull the plug" "" 0 "" "" "five are over"
stock "" "" runs restart; ROUTER=
try "no login command: says so, and nothing of the plug" "" 0 "" "" "there is no login command $TOP/backups/router/r, a script of yours"
try "and where to read" "" 0 "" "" 'See "Install" in README.md'
[ $bad = 0 ] && echo "Stock gets its WiFi driver back only on a chip that is alive." || exit 1
