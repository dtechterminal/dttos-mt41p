# GX Group MT41P: sysupgrade writes OpenWrt's own bank, one volume after the
# other, and nothing else. It never makes, removes or resizes a volume: U-Boot
# finds the root file system by its number. OpenWrt's usual way for NAND flash
# does all that, and formats the whole UBI when something goes wrong, with the
# stock firmware, the calibration and the U-Boot environment in it.
#
# Here and not in the OpenWrt patch, because it is one piece with
# mt41p-bank.sh and boot-guard, and tests/bank-model.sh runs them together.

REQUIRE_IMAGE_METADATA=1
# What stage2 does not take along into the RAM disk by itself. It takes
# /etc/fw_env.config, but that is ours only as long as no backup of the settings
# has put another one there.
RAMFS_COPY_BIN='head sha256sum tr'
RAMFS_COPY_DATA=$MT41P_ENV

MT41P_TAR=sysupgrade-gxgroup_mt41p

# 74: "sysupgrade -F" cannot force it
mt41p_no() { echo "$*"; return 74; }

# mt41p_fits <image> <file in it> <volume>
mt41p_fits() {
	local vol size

	vol=$(mt41p_vol "$3") || return 1
	size=$(tar xOf "$1" "$MT41P_TAR/$2" | wc -c)
	[ "$size" -gt 0 ] && [ "$size" -le "$(cat "/sys/class/ubi/${vol#/dev/}/data_bytes")" ]
}

platform_check_image() {
	[ "$(board_name)" = gxgroup,mt41p ] || { mt41p_no "This is no MT41P."; return; }
	nand_verify_tar_file "$1" cat 2>/dev/null || { mt41p_no "The image is damaged."; return; }
	[ "$(tar tf "$1" | grep -c '^sysupgrade-.*/$')" = 1 ] &&
		[ "$(get_magic_long_tar "$1" cat "$MT41P_TAR/kernel")" = d00dfeed ] &&
		[ "$(get_magic_long_tar "$1" cat "$MT41P_TAR/root")" = 68737173 ] &&
		tar xOf "$1" "$MT41P_TAR/kernel" | grep -q en7523-sutlej-mt41p ||
		{ mt41p_no "This image is not for the MT41P."; return; }
	[ "$(mt41p_bank)" = 1 ] || { mt41p_no "OpenWrt does not run from bank 1."; return; }
	mt41p_writable || { mt41p_no "$(mt41p_why_not) Install from the stock firmware."; return; }
	mt41p_fits "$1" kernel boot1 || { mt41p_no "The kernel does not fit the volume boot1."; return; }
	mt41p_fits "$1" root rootfs1 || { mt41p_no "The root file system does not fit the volume rootfs1."; return; }
	mt41p_env_ok || { mt41p_no "The U-Boot environment is damaged or not the one we know."; return; }
	mt41p_stock_ok read || { mt41p_no "The stock firmware in bank 2 is not whole ($MT41P_WHY): there would be no way back."; return; }
	# sysupgrade says 1 when it is to take the settings along. It would take those of
	# this start, and empty the volume with the others
	[ "$SAVE_CONFIG" != 1 ] || ! mt41p_lost || { mt41p_no "The saved settings are not in use in this start, and the upgrade would lose them: see 'boot-guard status'. Or without any settings: sysupgrade -n."; return; }
	mt41p_vol rootfs_data >/dev/null || echo "There is no volume for the settings: they will not be kept."
}

# mt41p_write <image> <file in it> <volume>, then read it back from the flash
mt41p_write() {
	local vol size

	case "$3" in boot1 | rootfs1) ;; *) return 1 ;; esac
	vol=$(mt41p_vol "$3") || return 1
	size=$(tar xOf "$1" "$MT41P_TAR/$2" | wc -c)
	echo "writing $3"
	nand_remove_ubiblock "${vol#/dev/}" || return 1
	tar xOf "$1" "$MT41P_TAR/$2" | ubiupdatevol "$vol" -s "$size" - || return 1
	sync
	echo 3 >/proc/sys/vm/drop_caches
	[ "$(head -c "$size" "$vol" | sha256sum)" = "$(tar xOf "$1" "$MT41P_TAR/$2" | sha256sum)" ] ||
		{ echo "$3 reads back differently"; return 1; }
}

# The new firmware starts with an empty volume for the settings, and with the
# saved ones when they are to be kept.
mt41p_settings() {
	local vol

	vol=$(mt41p_vol rootfs_data) || return 0
	ubiupdatevol "$vol" -t || return 1
	[ -z "$UPGRADE_BACKUP" ] || nand_restore_config "$UPGRADE_BACKUP"
}

# While bank 1 is written, the flags say that the next start is stock. Losing
# power at any moment therefore ends in the old OpenWrt, in stock, or in the
# new OpenWrt, which boot-guard then judges like every new image.
platform_do_upgrade() {
	platform_check_image "$1" || return 1
	mt41p_flags 1 0 "" || { echo "cannot write the boot flags, nothing was changed"; return 1; }
	if mt41p_write "$1" root rootfs1 && mt41p_write "$1" kernel boot1 &&
		mt41p_settings && sync && mt41p_flags 1 1 ""; then
		return 0
	fi
	mt41p_flags 1 0 ""
	echo "The upgrade failed: the next start is the stock firmware."
	return 1
}
