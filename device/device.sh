# GX Group MT41P (Airoha EN7523): what the parent's ci/build.sh needs to know to
# build our image for it. Sourced by bash.
# Hardware, flash and what is confirmed: notes/board-facts.md.

DEVICE=gxgroup_mt41p
# the name in the release title (build-child.yml reads this line)
PRODUCT="GX Group MT41P"
TARGET=airoha/en7523

# The board is not in OpenWrt: its profile, device tree and base-files
# entries are in openwrt-patches/, on top of the parent's.
PROFILES="gxgroup_mt41p"

# boot.itb goes into the UBI volume boot<bank>, rootfs.squashfs into
# rootfs<bank>. The sysupgrade image holds the same two.
IMAGES="boot.itb rootfs.squashfs sysupgrade.bin"

# Packages of the G-2425G config left out here:
# - everything of the fibre side: no other router's laser driver may go into an
#   image for this one (AGENTS.md);
# - the phone port's drivers and the calls on top of it: made for the Nokia's
#   line chip. The phone settings package itself stays, bridge mode and TR-069
#   need it;
# - the Nokia's lamps, and a crypto engine that this chip is not known to have.
DROP_PACKAGES='(kmod-)?g2425g-(gpon|omci|onu|optics|optical|pon|sif|fxs|ims|dxs|leds)[a-z0-9-]*|(kmod-)?en75xx-[a-z0-9-]+|asterisk[a-z0-9-]*|lib(opencore-amr|vo-amr)[a-z]*|kmod-crypto-hw-eip93'

kernel_config() { ls -d "$OPENWRT_DIR"/build_dir/target-*/linux-"${TARGET/\//_}"/linux-*/.config; }

# The checks of the finished images: device/check-image.sh, and that the
# sysupgrade image holds the same kernel and root file system.
device_check_images() {
	local kernel part file public=
	kernel=$(kernel_config) || return 1
	case ${RELEASE:-} in v*) public=--release ;; esac
	"$DEVICE_DIR/check-image.sh" --writable $public "$1-boot.itb" "$1-rootfs.squashfs" "$kernel" || return 1
	for part in kernel:boot.itb root:rootfs.squashfs; do
		file=$1-${part#*:}
		[ "$(tar -xOf "$1-sysupgrade.bin" "sysupgrade-$2/${part%:*}" | sha256sum)" = "$(sha256sum < "$file")" ] ||
			{ echo "the sysupgrade image does not hold $file" >&2; return 1; }
	done
}

# What a release has beside the images: the kernel's .config, which tools/try-image.sh
# asks for, the licence of the WiFi chip's firmware, as mt76 has it, and the source
# archives, with those of the compiler and the C library (about 440 MB; not for a
# build that is no release).
device_bundle() {
	local kernel ours=$DEVICE_DIR/files/usr/share/licenses/mediatek-firmware/LICENSE theirs
	kernel=$(kernel_config) && cp "$kernel" "$1/kernel.config" || return 1
	for theirs in "$OPENWRT_DIR"/build_dir/target-*/linux-"${TARGET/\//_}"/mt76-*/firmware/LICENSE; do
		cmp "$theirs" "$ours" || return 1
	done
	cp "$ours" "$1/LICENSE.mediatek-firmware" || return 1
	case ${RELEASE:-} in v*) ;; *) return 0 ;; esac
	"$DEVICE_DIR/../tools/release-sources.sh" --toolchain "$OPENWRT_DIR" \
		"$1"/*-squashfs-rootfs.squashfs "$1/dttos-mt41p-$RELEASE-sources.tar"
}
