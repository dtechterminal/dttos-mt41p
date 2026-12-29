# The inside of tests/bank-model.sh: runs in a sandbox that looks like the
# router, under the router's own busybox. Real: the scripts of device/files,
# OpenWrt's upgrade functions, fw_setenv, the environment, U-Boot's script that
# picks the bank. Made up: the flash (plain files), the clock, the network.
#
#   $STORY  the function to run
#   $CUT    the number of the step that goes wrong, 0: none
#   $HOW    before, half, after: power is lost there. fail, failhalf: the
#           command says it failed. wrong: it writes something else and says ok

export PATH=/stubs:/usr/sbin:/usr/bin:/sbin:/bin
export BOOT_GUARD_LIMIT=600 BOOT_GUARD_SETTLE=60 BOOT_GUARD_STEP=10

say() { echo "    $*"; }
bug() { echo "BUG $*"; exit 1; }
flags() { uboot_env; echo "$(uget active_image)/$(uget new_image)/$(uget boot_try)"; }

# --- U-Boot, with the script out of the saved environment ---------------------

# Its two copies of the environment, as files. A copy whose writing was cut short is
# marked by UBI, and nobody can read it. To U-Boot that is like a wrong check sum:
# it takes the other copy, and writes this one when it next saves. With boot_try
# below 0 it does not save, and the mark stays.
uboot_env() {
	local n

	mkdir -p /tmp/uboot
	for n in 0 1; do
		if [ "$(cat /sys/class/ubi/ubi0_$n/upd_marker 2>/dev/null)" = 1 ]; then
			head -c 126976 /dev/zero
		else
			# in full length, with a page that cannot be read, too
			{ cat /dev/ubi0_$n 2>/dev/null; cat /dev/zero; } | head -c 126976
		fi >/tmp/uboot/$n
		echo "/tmp/uboot/$n 0x0 0x1f000 0x1f000"
	done >/tmp/uboot/config
}
uget() { fw_printenv -c /tmp/uboot/config -n "$1" 2>/dev/null; }
# has this copy its check sum? The same way as in mt41p-bank.sh
uboot_whole() {
	[ "$(tail -c +6 "$1" | gzip -c | tail -c 8 | hexdump -v -n 4 -e '1/1 "%02x"')" = "$(hexdump -v -n 4 -e '1/1 "%02x"' "$1")" ]
}
uboot_save() {
	local n good=

	# U-Boot saves though one copy is bad, into that one. The fw_setenv of our image
	# does not. So give it two that are alike, and put them right afterwards
	for n in 0 1; do uboot_whole /tmp/uboot/$n || good=$((1 - n)); done
	if [ "$good" ]; then
		cp /tmp/uboot/$good /tmp/uboot/good
		cp /tmp/uboot/good /tmp/uboot/$((1 - good))
	fi
	printf '%s %s\n' active_image "$active_image" new_image "$new_image" boot_try "$boot_try" |
		fw_setenv -c /tmp/uboot/config -s - || bug "U-Boot cannot save"
	if [ "$good" ]; then
		cmp -s /tmp/uboot/$good /tmp/uboot/good || mv /tmp/uboot/$good /tmp/uboot/$((1 - good))
		mv /tmp/uboot/good /tmp/uboot/$good
	fi
	for n in 0 1; do
		cat /dev/ubi0_$n 2>/dev/null | cmp -s - /tmp/uboot/$n ||
			ubiupdatevol /dev/ubi0_$n -s 126976 - </tmp/uboot/$n || return 1
	done
}
setexpr() { # numbers are hexadecimal there
	case "$3" in
	-) eval "$1=$(printf %x $((0x$2 - 0x$4)))" ;;
	^) eval "$1=$(printf %x $((0x$2 ^ 0x$4)))" ;;
	*) bug "setexpr $*" ;;
	esac
}
env() {
	case "$1" in
	set) eval "$2=\$3" ;;
	save) uboot_save ;;
	*) bug "env $*" ;;
	esac
}
# prints the bank that starts, or stops
uboot() {
	local script v active_image new_image boot_try boot_try_max

	uboot_env
	for v in active_image new_image boot_try boot_try_max; do eval "$v=\$(uget $v)"; done
	script=$(uget fallback_check | sed 's/then;/then/g; s/else;/else/g')
	[ "$script" ] || bug "both copies of the environment are lost"
	if eval "$script" >/dev/null; then echo "$active_image"; else echo stops; fi
}

# --- one start after the other ------------------------------------------------

# whole <bank>: boot<bank> and rootfs<bank> belong together
whole() {
	local b=/dev/ubi0_$(($1 + 1)) r=/dev/ubi0_$(($1 + 3)) f
	[ ! -e /torn/${b##*/} ] && [ ! -e /torn/${r##*/} ] || return 1
	for f in old new stock; do
		cmp -s $b /img/$f.kernel && cmp -s $r /img/$f.root && return 0
	done
	return 1
}

# power <cut|crash|clean|stock>: how a start ends, and what it leaves in memory.
# stock: a restart by the stock firmware, whose log has no word of ours in it
power() {
	case "$1" in
	cut) rm -f /sys/fs/pstore/console-ramoops-0 ;;
	crash) cp /dev/kmsg /sys/fs/pstore/console-ramoops-0 ;;
	clean) boot-guard bye; cp /dev/kmsg /sys/fs/pstore/console-ramoops-0 ;;
	stock) printf '[  321.3] reboot: Restarting system\n\nNo errors detected\n' >/sys/fs/pstore/console-ramoops-0 ;;
	esac
	: >/dev/kmsg
	rm -f /dead /tmp/boot-guard.pid /tmp/boot-guard.keep
	echo "20.00 0" >/proc/uptime
}

# Let the router restart until it settles. $1: bank 1 works when it is whole
# (yes), it runs then but nobody can reach it (deaf), or it never works (no).
# Prints where it ends: openwrt or stock.
settle() {
	local n=0 bank
	while [ $n -lt 8 ]; do
		n=$((n + 1))
		bank=$(uboot)
		case "$bank" in
		stops) echo stops; return ;;
		2)
			[ "$(uget boot_try)" = -1 ] || { echo "stock without its try"; return; }
			whole 2 && echo stock || echo "stock is damaged"
			return
			;;
		esac
		whole 1 || { echo "a bank written by half is started"; return; }
		if [ "$1" != no ]; then
			[ "$1" = yes ] || : >/tmp/running
			run_openwrt
			good
			case "$(flags)" in 1/1/1) echo openwrt; return ;; esac
		fi
		power cut
	done
	echo "never settles"
}

run_openwrt() { boot-guard run >/dev/null 2>&1; }

# From here on, whatever happens, stock must be within reach: when bank 1 never
# works again ("deaf" as $1: when nobody can reach it), and when it works.
check() {
	local save=/tmp/save end

	# what is on the flash decides, not what was in memory
	rm -rf $save; mkdir $save; cp -a /env /torn /dev/kmsg $save/
	export CUT=0
	end=$(settle "${1:-no}")
	[ "$end" = stock ] || bug "bank 1 dead: $end"
	# and stock stays
	[ "$(uboot)$(uboot)" = 22 ] || bug "stock does not stay"
	cp -a $save/env/. /env/; rm -rf /torn/*; cp -a $save/torn/. /torn/; cat $save/kmsg >/dev/kmsg
	end=$(settle yes)
	case "$end" in
	openwrt)
		# a start that works leads to the next one, and one that does not to stock
		[ "$(uboot)" = 1 ] || bug "OpenWrt does not stay"
		power cut
		[ "$(settle no)" = stock ] || bug "no stock after a start that worked"
		;;
	stock) ;;
	*) bug "bank 1 works when whole: $end" ;;
	esac
	RESULT=$end
}

# --- what is tried -------------------------------------------------------------

upgrade() {
	(
		. /lib/functions.sh
		. /lib/functions/system.sh
		include /lib/upgrade
		platform_do_upgrade /tmp/fw.bin
	)
}

# the running system is killed at the step CUT: go on after that
step_story() {
	rm -f /count
	( "$@" ) >/tmp/out 2>&1
	RC=$?
	STEPS=$(cat /count 2>/dev/null || echo 0)
}

# $1: the tries left when it begins
story_upgrade() {
	set_flags 1 1 "${1:-1}"
	cp /tmp/settings.tgz /tmp/sysupgrade.tgz
	export UPGRADE_BACKUP=/tmp/sysupgrade.tgz
	step_story upgrade
	power cut
	check
	echo "$STEPS $RC $RESULT $(cat /dev/ubi0_11.name 2>/dev/null)"
	[ "$RESULT" != openwrt ] || cmp -s /dev/ubi0_2 /img/new.kernel || cmp -s /dev/ubi0_2 /img/old.kernel || bug "strange kernel"
}
# upgrade in the first minute, before the try was given back
story_early() { story_upgrade 0; }
story_guard() {
	set_flags 1 1 0
	step_story boot-guard run
	power cut
	check
	echo "$STEPS $RC $RESULT"
}
story_keep() {
	set_flags 1 1 0
	step_story boot-guard keep
	power cut
	check
	echo "$STEPS $RC $RESULT"
}
story_stock() {
	set_flags 1 1 1
	step_story boot-guard stock
	power cut
	check
	echo "$STEPS $RC $RESULT"
}
# U-Boot itself loses power while it saves
story_uboot() {
	set_flags 1 1 "$1"
	step_story uboot
	power cut
	check
	echo "$STEPS $RC $RESULT"
}
story_uboot0() { story_uboot 0; }
story_uboot1() { story_uboot 1; }
# Stock has left boot_try=-1, and the power went while somebody wrote the other
# copy. U-Boot starts bank 1 for ever and mends nothing. OpenWrt has to, first of all.
story_mend() {
	local f

	[ "$1" = 1 ] || set_flags 1 1 1
	cp /env/1 /env/2 /tmp/
	set_flags 1 1 -1
	for f in 1 2; do
		cmp -s /env/$f /tmp/$f || continue
		tear $f
		[ "$f $(flags) $(uboot)" = "$1 1/1/-1 1" ] || bug "copy $1 is not the old one"
		fw_printenv >/dev/null 2>&1 && bug "a marked copy can be read"
	done
	[ -e /torn/ubi0_$(($1 - 1)) ] || bug "U-Boot has mended copy $1 with boot_try below 0"
	step_story boot-guard run
	power cut
	check deaf
	echo "$STEPS $RC $RESULT"
}
story_mend1() { story_mend 1; }
story_mend2() { story_mend 2; }

# tear <1|2>: the writing of this copy was cut short
tear() {
	{ head -c 3000 /env/$1; head -c 123976 /dev/zero; } >/tmp/torn
	cat /tmp/torn >/env/$1
	echo 1 >/torn/ubi0_$(($1 - 1))
}
set_flags() { printf '%s %s\n' active_image "$1" new_image "$2" boot_try "$3" | CUT=0 fw_setenv -s -; }

# --- the crash counter -----------------------------------------------------------

# a start: U-Boot, then the guard
start() { BANK=$(uboot); [ "$BANK" != 1 ] || run_openwrt; }
want() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: '$2', wanted '$3'"; FAILED=1; fi; }
mark() { fw_printenv -n mt41p_start 2>/dev/null | cut -d: -f2; }

story_crash() {
	set_flags 1 1 1
	start; want "first start works" "$(flags) $(mark)" "1/1/1 0"
	want "scripts are told that a restart leads back here" "$(boot-guard settled && echo yes)" yes
	power crash; start; want "after one crash" "$BANK $(flags) $(mark)" "1 1/1/1 1"
	power crash; start; want "after two crashes" "$BANK $(flags) $(mark)" "1 1/1/1 2"
	power clean; start; want "a restart on purpose ends the count" "$BANK $(flags) $(mark)" "1 1/1/1 0"
	power crash; start; power crash; start
	power cut; start; want "so does a power cut" "$BANK $(flags) $(mark)" "1 1/1/1 0"
	power crash; start; power crash; start; power crash; start
	want "after three crashes the try is not given back" "$BANK $(flags)" "1 1/1/0"
	want "the web page is told" "$(boot-guard state | tr '\n' ' ')" "flash=rw flags=rw next=2 ever=1 known=1 crashes=0 watch=0 limit=600 stock=1 settings=saved "
	want "scripts are told that it does not" "$(boot-guard settled || echo no)" no
	boot-guard keep >/dev/null; want "keep gives it back" "$(flags) $(boot-guard settled && echo yes)" "1/1/1 yes"
	set_flags 1 1 0
	power crash; start; want "and the next start is stock" "$BANK $(flags)" "2 2/-1/-1"
	power stock; set_flags 1 1 1; start; want "back from stock it starts again, and that is no crash" "$BANK $(flags) $(mark)" "1 1/1/1 0"
	# a log that goes on after the restart line is of a start that crashed later
	power stock; seq 6 >>/sys/fs/pstore/console-ramoops-0; start; want "a crash after a restart is one" "$BANK $(flags) $(mark)" "1 1/1/1 1"
	exit ${FAILED:-0}
}

# --- flags as somebody else may have left them --------------------------------------

story_odd() {
	set_flags 1 2 0; run_openwrt; want "flags that would stop U-Boot are mended" "$(flags)" "1/1/1"
	power cut; set_flags 1 2 0; echo >/tmp/running; run_openwrt; want "also when the router cannot be reached" "$(flags)" "1/1/0"
	want "and it restarts" "$(grep -c reboot /events)" 1
	printf 'dropbear\nuhttpd\n' >/tmp/running
	power cut; set_flags 1 -1 -1; run_openwrt; want "no fallback becomes one try" "$(flags)" "1/1/1"
	exit ${FAILED:-0}
}

# what stock's /etc/init.d/ack_boot_success does at the end of every start: it
# does not look at the bank
ack_boot_success() {
	local max
	max=$(fw_printenv -n boot_try_max)
	[ "$(fw_printenv -n boot_try)" = "$max" ] || printf 'boot_try %s\n' "$max" | fw_setenv -s -
}

# Bank 1 was started, and nobody can ever reach it. Whatever the flags were, the
# next start has to be stock. $1/$2/$3: the flags before U-Boot runs
noway() {
	for image in new known; do
		set_flags "$1" "$2" "$3"
		[ -z "$4" ] || "$4"
		case $image in
		new) printf 'mt41p_start\n' ;;
		known) printf 'mt41p_start %s\n' "$KNOWN_MARK" ;;
		esac | fw_setenv -s -
		power cut; : >/events; : >/tmp/running
		before=$(flags); start
		want "$image image, nobody can reach it, started with $before: flags, restarts, next" \
			"$BANK $(flags) $(grep -c reboot /events) $(power cut; settle no)" "1 1/1/0 1 stock"
		good
	done
}
story_noway() {
	# this image has worked before: the first run of tests/bank-model.sh
	KNOWN_MARK=$(fw_printenv -n mt41p_start)
	noway 1 1 1
	# a lost environment
	noway 1 -1 -1
	# chosen in stock while stock is still starting
	noway 1 1 1 ack_boot_success
	want "that was" "$before" "1/1/-1"
	# the first write of the flags does not work, and nobody can reach OpenWrt
	good; set_flags 1 1 -1; uboot >/dev/null; power cut; : >/tmp/running
	rm -f /count; CUT=1 HOW=fail boot-guard run >/dev/null 2>&1
	want "the first write fails: done with the next" "$(flags) $(uboot)" "1/1/0 2"
	exit ${FAILED:-0}
}

# --- the health check -----------------------------------------------------------------

# guard <known|new> <what> <wanted flags> <wanted restarts>
guard() {
	set_flags 1 1 0
	[ "$1" = known ] || printf 'mt41p_start\n' | CUT=0 fw_setenv -s -
	power cut; rm -f /events; : >/events
	boot-guard run >/dev/null 2>&1
	want "$2" "$(flags) $(grep -c reboot /events)" "$3"
}
good() {
	rm -f /tmp/at; : >/tmp/sshoff
	printf 'dropbear\nuhttpd\n' >/tmp/running
	echo '3: br-lan inet 192.168.201.1/24' >/tmp/addr
	echo '192.168.201.10 lladdr 02:00:00:00:00:01 REACHABLE' >/tmp/neigh
}
story_health() {
	good; guard new "new image, a PC on the LAN: stays" "1/1/1 0"
	good; : >/tmp/neigh; guard new "new image, nobody answers: stock" "1/1/0 1"
	good; echo '10.0.0.1 lladdr 02:00:00:00:00:02 REACHABLE' >/tmp/neigh; guard new "new image, only the WAN's gateway answers: stays" "1/1/1 0"
	good; echo '192.168.201.10 lladdr 02:00:00:00:00:01 STALE' >/tmp/neigh; guard new "new image, the PC no longer answers: stock" "1/1/0 1"
	good; : >/tmp/addr; guard new "new image, no LAN address: stock" "1/1/0 1"
	good; echo dropbear >/tmp/running; guard new "new image, no web server: stock" "1/1/0 1"
	good; echo uhttpd >/tmp/running; guard new "new image, no SSH: stock" "1/1/0 1"
	good; echo uhttpd >/tmp/running; echo 0 >/tmp/sshoff; guard new "new image, SSH switched off by the owner: stays" "1/1/1 0"
	guard known "x" "x" >/dev/null; FAILED=; good; guard known "make it known" "1/1/1 0"
	good; : >/tmp/neigh; guard known "later start, nobody connected: stays" "1/1/1 0"
	good; echo dropbear >/tmp/running; guard known "later start, no web server: stays" "1/1/1 0"
	good; echo uhttpd >/tmp/running; guard known "later start, no SSH: stays" "1/1/1 0"
	good; : >/tmp/running; guard known "later start, no way in: stock" "1/1/0 1"
	good; : >/tmp/addr; guard known "later start, no address: stock" "1/1/0 1"
	good; : >/tmp/neigh; echo '[ "$1" -lt 400 ] || echo "192.168.201.10 lladdr 02:00:00:00:00:01 REACHABLE" >/tmp/neigh' >/tmp/at
	guard new "a PC plugged in after six minutes: stays" "1/1/1 0"
	good; echo 'if [ $(($1 % 60)) -lt 30 ]; then printf "dropbear\nuhttpd\n"; fi >/tmp/running' >/tmp/at
	guard known "services that keep dying: stock" "1/1/0 1"
	# a new kernel with the root file system of before: written by hand from stock
	good; : >/tmp/neigh; cp /dev/ubi0_2 /tmp/k
	printf XXXX | dd of=/dev/ubi0_2 bs=1 seek=69000 conv=notrunc 2>/dev/null
	guard known "only the kernel is new: judged like a new image" "1/1/0 1"
	cp /tmp/k /dev/ubi0_2
	good; exit ${FAILED:-0}
}

# --- bank 2 is not whole: nothing of ours may lead there ----------------------------------

story_broken() {
	echo "the part kernel-1 of boot2 does not have its check sum any more" >/broken
	set_flags 1 1 1; : >/events
	boot-guard stock >/tmp/out 2>&1
	want "boot-guard stock refuses, and says what to do" "$? $(flags) $(grep -c reboot /events) $(grep -c 'kernel-1 of boot2\|fails or loses power\|boot-guard keep\|notes/way-back.md' /tmp/out)" "1 1/1/1 0 4"
	boot-guard stock later >/dev/null 2>&1; want "and for later" "$? $(flags)" "1 1/1/1"
	good; : >/tmp/running; guard known "nobody can reach OpenWrt: it goes on, and so does the next start" "1/1/1 0"
	want "the log says why" "$(grep -c 'not whole: the part kernel-1.*So OpenWrt goes on' /dev/kmsg) $(ls /tmp/boot-guard.pid 2>/dev/null)" "1 "
	good; set_flags 1 1 1; power cut; start
	for n in 1 2 3; do power crash; start; done
	want "after three crashes OpenWrt starts again" "$BANK $(flags) $(mark)" "1 1/1/1 2"
	power clean; start
	echo 1 >/sys/class/ubi/ubi0/ro_mode; set_flags_ro() { echo 0 >/sys/class/ubi/ubi0/ro_mode; set_flags "$@"; echo 1 >/sys/class/ubi/ubi0/ro_mode; }
	set_flags_ro 1 1 0; : >/events
	boot-guard run; want "an image that cannot write the flags: it goes on" "$(grep -c reboot /events)" 0
	boot-guard stock >/dev/null 2>&1; want "and boot-guard stock refuses there, too" "$? $(grep -c reboot /events)" "1 0"
	: >/broken; boot-guard stock >/dev/null; want "a check that does not work keeps nobody from stock" "$(grep -c reboot /events)" 1
	rm /broken; : >/events; power cut
	boot-guard stock >/tmp/out; want "bank 2 is whole: it restarts, and says so" "$(grep -c reboot /events) $(cat /tmp/out)" \
		"1 Restarting into the stock firmware. When nothing answers after 5 minutes, pull the plug for half a minute."
	exit ${FAILED:-0}
}

# --- a start that was not clean: nothing is written, unless there is no way back else ------

story_held() {
	ro_mode=/sys/class/ubi/ubi0/ro_mode
	# held <flags>: a start of an image that is known, after U-Boot
	held() { echo 0 >$ro_mode; set_flags "$@"; uboot >/dev/null; echo 2 >$ro_mode; power cut; : >/events; sum=$(cat /env/* | sha256sum); }
	kept() { [ "$(cat /env/* | sha256sum)" = "$sum" ] && echo "nothing written" || echo written; }

	good; held 1 1 1; boot-guard run
	want "it works: it stays, nothing is written" "$(grep -c reboot /events) $(cat $ro_mode) $(kept), $(uboot)" "0 2 nothing written, 2"
	held 1 1 1; : >/tmp/running; boot-guard run; good
	want "nobody can reach it: it restarts, into stock" "$(grep -c reboot /events) $(cat $ro_mode) $(kept), $(uboot)" "1 2 nothing written, 2"
	held 1 1 1; boot-guard keep >/tmp/out; boot-guard stock later >>/tmp/out
	want "keep and stock write nothing, too" "$(kept) $(xargs </tmp/out)" "nothing written OpenWrt stays until the next restart. The next start is the stock firmware."
	held 1 1 1; boot-guard write >/dev/null && boot-guard keep >/dev/null
	want "boot-guard write, then keep: the next start is OpenWrt" "$(cat $ro_mode) $(uboot) $(flags)" "0 1 1/1/0"
	boot-guard write >/dev/null 2>&1; want "write where nothing is held" "$?" 1

	held 1 1 -1; boot-guard run; want "boot_try -1: it writes all the same" "$(cat $ro_mode) $(flags) $(uboot) $(uboot)" "0 1/1/1 1 2"
	held 1 1 -1; : >/tmp/running; boot-guard run; good
	want "and when nobody can reach it, too" "$(cat $ro_mode) $(flags) $(uboot)" "0 1/1/0 2"
	held 1 1 1; tear 1; tear 2; power cut; boot-guard run >/dev/null 2>&1
	want "both copies lost: nobody knows them any more, and it does not write" "$(cat /torn/ubi0_0 /torn/ubi0_1 | xargs)" "1 1"
	rm -f /torn/*; cp -a /env.ok/. /env/

	echo "block 7 of rootfs2 is lost" >/broken; held 1 1 1; boot-guard run
	want "bank 2 is broken: it writes, and the next start is OpenWrt" "$(grep -c reboot /events) $(cat $ro_mode) $(flags) $(uboot)" "0 0 1/1/1 1"
	held 1 1 1; : >/tmp/running; boot-guard run; good
	want "and when nobody can reach it, too" "$(grep -c reboot /events) $(cat $ro_mode) $(flags) $(uboot)" "0 0 1/1/1 1"
	rm /broken
	echo '[ $1 -lt 300 ] || echo "block 7 of rootfs2 is lost" >/broken' >/tmp/at
	held 1 1 1; : >/tmp/running; boot-guard run; good
	want "bank 2 breaks while the start is judged, and nobody can reach it: the same" "$(grep -c reboot /events) $(cat $ro_mode) $(flags) $(uboot)" "0 0 1/1/1 1"
	rm /broken /tmp/at

	held 1 1 1; echo 0 >$ro_mode; printf 'mt41p_start\n' | CUT=0 fw_setenv -s -; echo 2 >$ro_mode; sum=$(cat /env/* | sha256sum); boot-guard run
	want "an image that has never worked: it ends after its time" "$(grep -c reboot /events) $(kept), $(uboot)" "1 nothing written, 2"
	exit ${FAILED:-0}
}

# --- a flash that is read-only ----------------------------------------------------------

story_readonly() {
	# an image that never writes
	rm /sys/firmware/devicetree/base/ubi/dttos,ubi-writes
	echo 1 >/sys/class/ubi/ubi0/ro_mode
	echo 0 >/sys/class/ubi/ubi0/ro_mode; set_flags 1 1 0; echo 1 >/sys/class/ubi/ubi0/ro_mode
	sum=$(cat /env/* | sha256sum)
	boot-guard run; want "read-only: restarts after 600 s" "$(grep -c reboot /events) $(cut -d. -f1 /proc/uptime)" "1 600"
	: >/events; power cut
	boot-guard status; boot-guard state | tr '\n' ' '; echo
	want "read-only: it is not taken for an error" "$(boot-guard state | grep -c 'flash=ro') $(boot-guard status | grep -c 'found an error\|odd at this start')" "1 0"
	power cut; echo "ubi0: a NOT CLEAN start, and this image writes nothing here" >/dmesg; ( BOOT_GUARD_LIMIT=10 boot-guard run ); rm /dmesg
	want "read-only, a start that was not clean: status says so" "$(boot-guard status | grep -c 'odd at this start.*This image writes nothing there anyway')" 1
	rm -f /tmp/boot-guard.unclean; : >/events; power cut
	boot-guard keep; boot-guard run; want "read-only: keep holds the timer" "$(grep -c reboot /events)" 0
	boot-guard stock later; want "read-only: stock, later" "$(grep -c reboot /events)" 0
	boot-guard stock; want "read-only: stock restarts" "$(grep -c reboot /events)" 1
	want "read-only: environment untouched" "$(cat /env/* | sha256sum)" "$sum"
	# next <flags>: what is said about the next start after U-Boot has seen these
	ro_mode=/sys/class/ubi/ubi0/ro_mode
	next() { boot-guard state | sed -n 's/^next=//p; s/^ever=//p' | tr '\n' ' '; }
	left() { echo 0 >$ro_mode; "$@"; uboot >/dev/null; echo 1 >$ro_mode; power cut; }
	left set_flags 1 1 1; want "read-only: chosen in stock" "$(flags) $(next)" "1/1/0 2 1 "
	left set_flags 1 1 1; left ack_boot_success; echo 0 >$ro_mode; set_flags 1 1 1; ack_boot_success; echo 1 >$ro_mode
	want "read-only: stock has set boot_try=-1" "$(flags) $(next)" "1/1/-1 1 1 "
	: >/events; boot-guard stock >/tmp/out 2>&1; want "read-only: then no restart leads to stock, and it says so" "$? $(grep -c reboot /events) $(grep -c 'The next start is OpenWrt' /tmp/out)" "1 0 1"
	: >/events; boot-guard run; want "read-only: nor does the timer say that" "$(grep -c reboot /events) $(grep -c 'into the stock firmware' /dev/kmsg) $(grep -c 'but OpenWrt starts again' /dev/kmsg)" "1 0 1"
	power cut; cp -a /env /tmp/both; tear 1; tear 2; want "read-only: both copies lost" "$(next)" "1 1 "
	rm -f /torn/*; cp -a /tmp/both/. /env/
	left set_flags 1 1 1; want "read-only: and that was mended in stock" "$(flags) $(next)" "1/1/0 2 1 "
	sum=$(cat /env/* | sha256sum)
	( upgrade ); want "read-only: no upgrade" "$?" 1
	want "read-only: environment untouched" "$(cat /env/* | sha256sum)" "$sum"

	# UBI has found an error, in an image that could write until then
	: >/sys/firmware/devicetree/base/ubi/dttos,ubi-writes
	echo 0 >$ro_mode; set_flags 1 1 1; echo 1 >$ro_mode; : >/events
	want "gone read-only: the next start" "$(next)" "1 0 "
	want "gone read-only: status" "$(boot-guard status | grep -c 'The next start is OpenWrt. Pull the plug')" 1
	want "gone read-only: nothing is saved any more" "$(boot-guard state | grep '^flash=\|^settings=' | xargs) $(boot-guard status | grep -c 'found an error.*what is changed now is not saved')" "flash=error settings=ram 1"
	boot-guard stock >/tmp/out 2>&1; want "gone read-only: stock is not promised" "$? $(grep -c reboot /events) $(grep -c 'cannot be written. The next start is OpenWrt' /tmp/out)" "1 0 1"
	boot-guard stock later >/tmp/out 2>&1; want "gone read-only: nor for later" "$?" 1
	boot-guard keep >/tmp/out 2>&1; want "gone read-only: keep" "$? $(cat /tmp/out)" "0 OpenWrt stays until the next restart."
	power cut; echo 0 >$ro_mode; set_flags 1 1 0; : >/events
	echo "[ \$1 -lt 40 ] || echo 1 >$ro_mode" >/tmp/at
	boot-guard run; rm /tmp/at
	want "gone read-only while it is judged: it stays, and the log is right" "$(grep -c reboot /events) $(flags) $(grep -c 'cannot be written. The next start is the stock firmware' /dev/kmsg)" "0 1/1/0 1"
	exit ${FAILED:-0}
}

# --- the environment ------------------------------------------------------------------------

story_env() {
	. /lib/upgrade/mt41p-bank.sh
	set_flags 2 2 -1; echo mt41p_start | fw_setenv -s -
	fw_printenv >/tmp/before
	mt41p_flags 1 1 "0123abcd:0"; want "flags written" "$? $(flags)" "0 1/1/1"
	fw_printenv >/tmp/after
	want "only our four variables changed" "$(cat /tmp/before /tmp/after | sort | uniq -u | cut -d= -f1 | sort -u | tr '\n' ' ')" "active_image boot_try mt41p_start new_image "
	mt41p_flags 2 -1 ""; fw_printenv >/tmp/after
	want "and back again as before" "$(sort /tmp/before | sha256sum)" "$(sort /tmp/after | sha256sum)"
	mt41p_flags 1 -1 ""; want "bank 1 without a fallback is refused" "$? $(flags)" "1 2/2/-1"
	mt41p_flags 2 0 ""; want "so is stock without a try" "$? $(flags)" "1 2/2/-1"

	keep=/tmp/keep; rm -rf $keep; cp -a /env $keep
	# bad <what> : what was made of /env is refused, and nothing is written
	bad() {
		sum=$(cat /env/1 /env/2 | sha256sum)
		mt41p_flags 1 1 ""; rc=$?
		want "$1: refused, nothing written" "$rc $([ "$(cat /env/1 /env/2 | sha256sum)" = "$sum" ] && echo same)" "1 same"
		cp -a $keep/. /env/
	}
	harm() { printf '\377' | dd of="$1" bs=1 seek=3000 conv=notrunc 2>/dev/null; }
	harm /env/1; harm /env/2; want "both copies damaged: U-Boot's own values start OpenWrt for ever" "$(mt41p_next)" "1 ever"
	bad "both copies damaged"
	harm /env/1; tear 2; bad "one copy damaged, the other one marked"; rm -f /torn/*
	for f in 1 2; do
		tear $f; mt41p_flags 1 1 "x:0"
		want "copy $f marked: mended first" "$? $(flags) $(cat /torn/* 2>/dev/null) $(mt41p_copy 1 >/dev/null && mt41p_copy 2 >/dev/null && echo both whole)" "0 1/1/1  both whole"
		cp -a $keep/. /env/
	done
	for v in active_image new_image boot_try boot_try_max boardid bootcmd bootcmd_proper fallback_check ethaddr; do
		printf '%s\n' "$v" | CUT=0 fw_setenv -s -; printf '%s\n' "$v" | CUT=0 fw_setenv -s -
		bad "without $v"
	done
	printf 'boot_try_max 3\n' | fw_setenv -s -; bad "another boot_try_max"
	printf 'fallback_check true\n' | fw_setenv -s -; bad "another script that picks the bank"
	sed 's/0x1f000/0x20000/g' $MT41P_ENV >/tmp/cfg; cp $MT41P_ENV /tmp/cfg.ok
	for f in /env/1 /env/2; do head -c 4096 /dev/zero >>$f; done; cat /tmp/cfg >$MT41P_ENV
	sum=$(cat /env/1 /env/2 | sha256sum); mt41p_flags 1 1 ""
	want "a wrong size in fw_env.config: refused, nothing written" "$? $([ "$(cat /env/1 /env/2 | sha256sum)" = "$sum" ] && echo same)" "1 same"
	cat /tmp/cfg.ok >$MT41P_ENV; cp -a $keep/. /env/
	# a backup of the settings brings /etc/fw_env.config along
	echo "/dev/mtd1 0x0 0x4000 0x20000" >/etc/fw_env.config; mt41p_flags 1 1 "x:0"; rc=$?
	cat /tmp/cfg.ok >/etc/fw_env.config; want "/etc/fw_env.config of another router: does not matter" "$rc $(flags)" "0 1/1/1"
	cp -a $keep/. /env/

	for f in 1 2; do harm /env/$f; mt41p_flags 1 1 "x:0"; want "copy $f damaged: the other one is used" "$? $(flags)" "0 1/1/1"; cp -a $keep/. /env/; done
	n=0; while [ $n -lt 300 ]; do
		n=$((n + 1)); printf 'mt41p_start %s\n' $n | fw_setenv -s -
		[ "$(fw_printenv -n mt41p_start) $(mt41p_of "$(mt41p_env)" mt41p_start)" = "$n $n" ] || break
	done
	want "300 writes, more than the counter in it holds" $n 300
	exit ${FAILED:-0}
}

# --- both copies of the environment lost: U-Boot goes on with its built-in one ------------------

story_lost() {
	want "the built-in one starts OpenWrt, without a fallback" "$(uboot) $(flags)" "1 1/-1/-1"
	want "which is what boot-guard says" "$(boot-guard state | sed -n 's/^next=//p; s/^ever=//p' | xargs)" "1 1"
	run_openwrt; want "boot-guard makes one" "$(flags)" "1/1/1"
	want "stock is back within reach" "$(settle no)" stock
	exit ${FAILED:-0}
}

# --- images and states sysupgrade must refuse -------------------------------------------------------

story_refuse() {
	. /lib/functions.sh
	. /lib/functions/system.sh
	include /lib/upgrade
	cp -a /dev/ubi0_* /tmp/; cp /tmp/fw.bin /tmp/good.bin
	refuse() {
		local rc sum
		sum=$(cat /env/* /dev/ubi0_* | sha256sum); rm -f /count
		platform_check_image /tmp/fw.bin >/tmp/out 2>&1; rc=$?
		platform_do_upgrade /tmp/fw.bin >/dev/null 2>&1
		want "$1: $(tail -n 1 /tmp/out)" "$rc $([ "$(cat /env/* /dev/ubi0_* | sha256sum)" = "$sum" ] && echo untouched)" "74 untouched"
	}
	back() { cp /tmp/good.bin /tmp/fw.bin; echo gxgroup,mt41p >/tmp/sysinfo/board_name; }
	make() { # make <kernel> <root> [dir]
		rm -rf /tmp/i; mkdir -p "/tmp/i/${3:-sysupgrade-gxgroup_mt41p}"; cp "$1" "/tmp/i/${3:-sysupgrade-gxgroup_mt41p}/kernel"; cp "$2" "/tmp/i/${3:-sysupgrade-gxgroup_mt41p}/root"
		echo x >"/tmp/i/${3:-sysupgrade-gxgroup_mt41p}/CONTROL"; tar cf /tmp/fw.bin -C /tmp/i .; tar cf /tmp/fw.bin -C /tmp/i "${3:-sysupgrade-gxgroup_mt41p}"
	}
	platform_check_image /tmp/fw.bin >/tmp/out 2>&1; want "a good image passes" "$?" 0
	echo gxgroup,mt41e >/tmp/sysinfo/board_name; refuse "another router"; back
	head -c 5000 /tmp/good.bin >/tmp/fw.bin; refuse "cut off image"; back
	make /img/new.kernel /img/new.root sysupgrade-nokia_g-2425g; refuse "image for another router"; back
	make /img/new.root /img/new.root; refuse "no kernel in it"; back
	make /img/new.kernel /img/new.kernel; refuse "no root file system in it"; back
	{ printf '\320\015\376\355'; head -c 3000 /dev/urandom; } >/tmp/k; make /tmp/k /img/new.root; refuse "kernel for another board"; back
	{ cat /img/new.kernel; head -c 90000 /dev/zero; } >/tmp/k; make /tmp/k /img/new.root; refuse "kernel too large"; back
	{ cat /img/new.kernel; head -c 90000 /dev/zero; } | head -c 80001 >/tmp/k; make /tmp/k /img/new.root; refuse "kernel one byte too large"; back
	{ cat /img/new.kernel; head -c 90000 /dev/zero; } | head -c 80000 >/tmp/k; make /tmp/k /img/new.root
	platform_check_image /tmp/fw.bin >/tmp/out 2>&1; want "a kernel that fills the volume passes" "$?" 0; back
	{ cat /img/new.root; head -c 90000 /dev/zero; } >/tmp/k; make /img/new.kernel /tmp/k; refuse "root file system too large"; back
	line=$(cat /proc/cmdline)
	echo "${line%ubiblock0_4*}ubiblock0_5${line##*ubiblock0_4}" >/proc/cmdline; refuse "running from bank 2"
	echo "console=ttyS0" >/proc/cmdline; refuse "running from memory"; echo "$line" >/proc/cmdline
	echo 1 >/sys/class/ubi/ubi0/ro_mode; refuse "read-only flash"; echo 0 >/sys/class/ubi/ubi0/ro_mode
	echo 2 >/sys/class/ubi/ubi0/ro_mode; refuse "a start that was not clean"; echo 0 >/sys/class/ubi/ubi0/ro_mode
	printf 'fallback_check true\n' | fw_setenv -s -; refuse "another environment"
	cp -a /env.ok/. /env/
	echo "block 7 of rootfs2 is lost" >/broken; refuse "bank 2 is not whole"; rm /broken
	echo x >/dev/ubi0_3; refuse "boot2 is no kernel"; cp /tmp/ubi0_3 /dev/
	echo x >/dev/ubi0_5; refuse "rootfs2 is no file system"; cp /tmp/ubi0_5 /dev/
	echo rootfs3 >/sys/class/ubi/ubi0_5/name; refuse "no rootfs2"; echo rootfs2 >/sys/class/ubi/ubi0_5/name
	platform_check_image /tmp/fw.bin >/tmp/out 2>&1; want "and the good image still passes" "$?" 0
	# the saved settings are there, and this start has others
	mounts=$(cat /proc/mounts); mkdir -p /overlay/upper/etc; export SAVE_CONFIG=1
	platform_check_image /tmp/fw.bin >/tmp/out 2>&1; want "with the settings, and they are in use" "$?" 0
	echo 'overlayfs:/tmp/root / overlay rw,noatime,lowerdir=/,upperdir=/tmp/root/upper,workdir=/tmp/root/work 0 0' >/proc/mounts
	refuse "with the settings, and the saved ones are not in use"
	want "status and state say so" "$(boot-guard status | grep -c 'The saved settings are not in use in this start') $(boot-guard state | grep '^settings=')" "1 settings=lost"
	export SAVE_CONFIG=0; platform_check_image /tmp/fw.bin >/tmp/out 2>&1; want "to go without the settings passes" "$?" 0
	# a start that was held, and then let write: its settings are a copy of the saved ones
	rm -r /overlay/upper; export SAVE_CONFIG=1
	platform_check_image /tmp/fw.bin >/tmp/out 2>&1; want "nothing is there that could get lost: passes" "$?" 0
	want "status and state say that they are in RAM" "$(boot-guard status | grep -c 'The settings of this start are in RAM') $(boot-guard state | grep '^settings=')" "1 settings=ram"
	echo "$mounts" >/proc/mounts; unset SAVE_CONFIG
	exit ${FAILED:-0}
}

# what U-Boot makes of every setting of the flags, as tests/uboot-start.py --flags
# prints it, and whether mt41p_next knows that before
story_table() {
	. /lib/upgrade/mt41p-bank.sh
	for a in 1 2; do for n in -1 1 2; do for t in -1 0 1 2; do
		set_flags $a $n $t
		said=$(mt41p_next) sum=$(cat /env/1 /env/2 | sha256sum) bank=$(uboot)
		if [ "$bank" = stops ]; then echo "$a $n $t: stops"; right=0
		else
			now=$(flags) saved=saved right=$bank
			[ "$(cat /env/1 /env/2 | sha256sum)" != "$sum" ] || saved=kept
			echo "$a $n $t: $(echo $now | tr / ' ') $saved"
			# does the start after that do the same again?
			[ "$(uboot) $(flags)" != "$bank $now" ] || right="$bank ever"
		fi
		[ "$said" = "$right" ] || echo "mt41p_next says '$said' for $a $n $t, U-Boot: '$right'"
	done; done; done
}

good
"$STORY"
