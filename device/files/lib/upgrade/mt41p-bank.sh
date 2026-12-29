# GX Group MT41P: the two firmware banks, and the flags U-Boot picks one by.
# Used by /sbin/boot-guard, platform.sh (sysupgrade) and the preinit part for
# the settings. Reading this file in does nothing.
#
# Bank 1 (UBI volumes boot1 and rootfs1) is OpenWrt's. Bank 2 (boot2, rootfs2)
# is the stock firmware and the way back: nothing of ours writes it.
#
# What U-Boot does at every start ("fallback_check" in its environment):
#   boot_try below 0   starts active_image
#   boot_try above 0   takes one off, saves that, starts active_image
#   boot_try 0         active_image = new_image: goes back to the other bank
#                      else: stops for good, and nothing helps from there
#
# So active_image and new_image are always written together and equal. And we
# never give bank 1 boot_try=-1: a start that fails would repeat for ever. Others
# can: the last thing the stock firmware does when it starts is boot_try=-1, for
# any bank, and U-Boot's built-in environment says so for bank 1. boot-guard
# therefore sets the flags anew at every start.
#
# mt41p_start is our own variable: "<image>:<crashes>" says that this image has
# worked before, and how often in a row it crashed after that (boot-guard).

MT41P_ENV=/lib/upgrade/mt41p-fw_env.config
# The two scripts that pick the bank, bootcmd and fallback_check, as we know them.
# U-Boot has them in two layouts.
MT41P_SCRIPT=76ad82f8be809f12
mt41p_script() { tr -d ' \001\n;' | sha256sum | cut -c1-16; }

# mt41p_vol <name>: the device of a UBI volume. procd empties /dev when it takes over
# from preinit, and boot-guard runs then: wait until the device is back.
mt41p_vol() {
	local dir n

	for dir in /sys/class/ubi/ubi0_*; do
		[ "$(cat "$dir/name" 2>/dev/null)" = "$1" ] || continue
		for n in 1 2 3 4 5; do [ ! -e "/dev/${dir##*/}" ] || break; sleep 1; done
		echo "/dev/${dir##*/}"
		return 0
	done
	return 1
}

# The bank we run from. U-Boot names its root volume on the kernel command
# line. Do not print that line: it holds the MAC address.
mt41p_bank() {
	local vol

	vol=$(sed -n 's|$| |; s|.* root=/dev/ubiblock\(0_[0-9]*\) .*|\1|p' /proc/cmdline)
	case "$(cat "/sys/class/ubi/ubi$vol/name" 2>/dev/null)" in
	rootfs1) echo 1 ;;
	rootfs2) echo 2 ;;
	*) return 1 ;;
	esac
}

# 0: UBI may write our volumes. 1: it writes nothing, because the image may not or
# because it has found an error. 2: "held": nothing is written in this start, because
# something was odd when UBI looked through the flash. Then "0" written here lets it
# write all the same: boot-guard
MT41P_RO=/sys/class/ubi/ubi0/ro_mode
mt41p_held() { [ "$(cat $MT41P_RO 2>/dev/null)" = 2 ]; }
# It has found an error: the image is one that writes, and nothing is saved any more
mt41p_error() {
	[ "$(cat $MT41P_RO 2>/dev/null)" = 1 ] &&
		[ "$(find /sys/firmware/devicetree/base/ -name dttos,ubi-writes 2>/dev/null)" ]
}

# What is changed in this start is gone at the next one
mt41p_ram() { grep -q ' / overlay .*upperdir=/tmp/root/' /proc/mounts; }
# And there are saved settings, which this start does not use. mount_root could mount
# the volume, but not lay it over the image. A full one does that, after a power cut
mt41p_lost() { [ -d /overlay/upper/etc ] && mt41p_ram; } 2>/dev/null

# Running from bank 1, on a flash that can be written, with the tool for it
mt41p_writable() {
	[ "$(mt41p_bank)" = 1 ] && [ "$(cat $MT41P_RO 2>/dev/null)" = 0 ] &&
		command -v fw_setenv >/dev/null
}

# Why the boot flags stay as they are, when mt41p_writable says no
mt41p_why_not() {
	if [ "$(mt41p_bank)" != 1 ]; then
		echo "OpenWrt does not run from bank 1."
	elif mt41p_held; then
		echo "Something on the flash was odd at this start (dmesg | grep 'not clean'), so nothing is written until the next one, the boot flags neither."
	elif ! command -v fw_setenv >/dev/null; then
		echo "This image cannot write the boot flags."
	else
		echo "UBI writes nothing to the flash any more until the next restart, so the boot flags cannot be written."
	fi
}

# mt41p_get <variable>
mt41p_get() {
	mkdir -p /var/lock
	fw_printenv -c $MT41P_ENV -n "$1" 2>/dev/null
}

# mt41p_copy <1|2>: one of the two copies of the environment, when it is whole. The
# first line is its counter, then a line for each variable, with \001 for a line
# break inside. Not with fw_printenv: images that cannot write have none, and it
# gives up on both when one copy cannot be read. Do not print any of this: it
# holds the router's identity.
mt41p_copy() {
	local dev

	dev=$(mt41p_vol "env$1") || return 1
	# gzip puts the check sum U-Boot uses, CRC-32, behind what it has packed
	[ "$(tail -c +6 "$dev" | gzip -c | tail -c 8 | hexdump -v -n 4 -e '1/1 "%02x"')" = \
		"$(hexdump -v -n 4 -e '1/1 "%02x"' "$dev")" ] || return 1
	hexdump -v -s 4 -n 1 -e '1/1 "%u\n"' "$dev"
	tail -c +6 "$dev" | tr '\n\000' '\001\n' | sed '/^$/,$d'
} 2>/dev/null

# mt41p_of <such a copy> <variable>
mt41p_of() { printf '%s\n' "$1" | sed -n "s/^$2=//p"; }

# The copy U-Boot takes: of two that are whole the one with the later counter,
# and that goes on with 0 after 255.
mt41p_env() {
	local one two

	one=$(mt41p_copy 1) two=$(mt41p_copy 2)
	case "$(printf '%s' "$one" | head -n 1) $(printf '%s' "$two" | head -n 1)" in
	" ") return 1 ;;
	" "* | "255 0") one=$two ;;
	*" " | "0 255") ;;
	*) [ "${one%%[!0-9]*}" -ge "${two%%[!0-9]*}" ] || one=$two ;;
	esac
	printf '%s\n' "$one"
}

# The bank U-Boot starts next, by the rules above, and "ever" behind it when it
# then starts that bank again and again. 0 when U-Boot would stop for good. Nothing
# when nobody can tell.
mt41p_next() {
	local env active new try

	if env=$(mt41p_env); then
		[ "$({ mt41p_of "$env" bootcmd; mt41p_of "$env" fallback_check; } | mt41p_script)" = "$MT41P_SCRIPT" ] || return 1
		active=$(mt41p_of "$env" active_image) new=$(mt41p_of "$env" new_image) try=$(mt41p_of "$env" boot_try)
	else
		# both copies lost: U-Boot goes on with the environment built into it
		mt41p_vol env1 >/dev/null && mt41p_vol env2 >/dev/null || return 1
		active=1 new=-1 try=-1
	fi
	case "$active $try" in
	[12]" 0") if [ "$active" = "$new" ]; then echo "$((3 - active)) ever"; else echo 0; fi ;;
	[12]" -"[1-9]*) echo "$active ever" ;;
	[12]" "[1-9]*) echo "$active" ;;
	*) return 1 ;;
	esac
}

# Losing power while one copy is written leaves it marked. UBI lets nobody read
# it then. U-Boot takes the other copy, and writes this one when it next saves. But
# with boot_try below 0 it never does, and fw_setenv writes nothing as long as one
# copy is bad. So write it here, from the other one. Not after a single bad look:
# the bad one may be the newer one, and all right.
mt41p_env_mend() {
	local n bad good try

	for n in 1 2; do
		bad=$(mt41p_vol env$n) && good=$(mt41p_vol env$((3 - n))) || return 1
		if [ "$(cat "/sys/class/ubi/${bad#/dev/}/upd_marker" 2>/dev/null)" != 1 ]; then
			for try in 1 2 3; do mt41p_copy $n >/dev/null && continue 2; done
		fi
		mt41p_copy $((3 - n)) >/dev/null || return 1
		ubiupdatevol "$bad" -s "$(cat "/sys/class/ubi/${bad#/dev/}/data_bytes")" - <"$good" &&
			mt41p_copy $n >/dev/null || return 1
		echo "copy $n of the U-Boot environment was damaged, and is mended"
	done
}

# Is the environment whole, and does U-Boot decide as written above? Do not print
# it: it holds the router's identity.
mt41p_env_ok() {
	local var

	mkdir -p /var/lock
	case "$(fw_printenv -c $MT41P_ENV 2>&1)" in *"Bad CRC"*) return 1 ;; esac
	for var in active_image new_image boot_try boardid bootcmd_proper ethaddr; do
		[ -n "$(mt41p_get "$var")" ] || return 1
	done
	[ "$(mt41p_get boot_try_max)" = -1 ] || return 1
	[ "$({ mt41p_get bootcmd; mt41p_get fallback_check; } | mt41p_script)" = "$MT41P_SCRIPT" ]
}

# A sum of everything in the environment but what mt41p_flags writes
mt41p_rest() { mt41p_env | sed '1d; /^\(active_image\|new_image\|boot_try\|mt41p_start\)=/d' | sort | sha256sum; }

# mt41p_flags <bank> <tries> <mt41p_start>: in one write, then read back. Only with
# two copies that are whole, and nothing else may have changed afterwards. The
# image's fw_setenv refuses in the first case, too: OpenWrt's writes the older copy
# over the newer one after one bad look, and built-in values after two.
#   1 0    OpenWrt runs, the next start is stock
#   1 1    the next start is OpenWrt, once
#   2 -1   stock from now on
mt41p_flags() {
	local rest

	case "$1 $2" in "1 0" | "1 1" | "2 -1") ;; *) return 1 ;; esac
	# UBI would mark the copy in memory all the same, and nobody could read it then
	[ "$(cat $MT41P_RO)" = 0 ] || return 1
	mt41p_env_mend >/dev/null
	mt41p_env_ok && mt41p_copy 1 >/dev/null && mt41p_copy 2 >/dev/null || return 1
	rest=$(mt41p_rest)
	printf '%s %s\n' active_image "$1" new_image "$1" boot_try "$2" mt41p_start "$3" |
		fw_setenv -c $MT41P_ENV -s - || return 1
	# twice, as every look can be wrong
	[ "$(mt41p_rest)" = "$rest" ] || [ "$(mt41p_rest)" = "$rest" ] || {
		echo "<3>mt41p: writing the boot flags has changed something else in the U-Boot environment" >/dev/kmsg
		return 1
	}
	[ "$(mt41p_get active_image) $(mt41p_get new_image) $(mt41p_get boot_try) $(mt41p_get mt41p_start)" = "$1 $1 $2 $3" ]
}

# mt41p_stock_ok [read]: bank 2 begins like the stock firmware. With "read" all of
# it is read, from the chip itself (mt41p-whole.uc). Sets MT41P_WHY to what is wrong.
mt41p_stock_ok() {
	local boot root

	MT41P_WHY="a volume is missing"
	boot=$(mt41p_vol boot2) && root=$(mt41p_vol rootfs2) || return 1
	# sysupgrade's RAM disk has no ucode. There all of it was read just before
	if [ "$1" = read ] && command -v ucode >/dev/null; then
		MT41P_WHY=$(ucode /lib/upgrade/mt41p-whole.uc "${boot##*_}" "${root##*_}" 2>/dev/null)
		# only 9 says that it is broken: a check that does not work is no reason
		# to keep anybody from the stock firmware
		case $? in
		0) ;;
		9) return 1 ;;
		*) echo "<3>mt41p: nobody can tell whether bank 2 is whole, the check does not work" >/dev/kmsg ;;
		esac
		return 0
	fi
	MT41P_WHY="it does not begin like one"
	[ "$(head -c 4 "$boot" | hexdump -v -e '1/1 "%02x"')" = d00dfeed ] &&
		[ "$(head -c 4 "$root")" = hsqs ]
}
