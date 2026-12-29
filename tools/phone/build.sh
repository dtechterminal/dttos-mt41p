#!/bin/sh
# Builds the test modules for the phone socket on the PC. Nothing of this goes
# into an image, and it never talks to the router.
#
#   tools/phone/build.sh
#
#   OPENWRT_DIR    the OpenWrt tree the image on the router was built in, after
#                  that build (default ./openwrt). The parent's package en75xx-voip
#                  is built in it
#   STOCK_MODULES  /lib/modules of this board's stock firmware (default: from the
#                  backup in ./backups). The chip's firmware and the settings of its
#                  converter are cut out of a module there. They belong to the
#                  maker: never commit them, never put them into an image
#   DIST           where everything goes (default ./dist-phone)
#
# Without the stock modules only the step "identity" can run.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
top=$(cd "$here/../.." && pwd)
OPENWRT_DIR=$(realpath "${OPENWRT_DIR:-$top/openwrt}")
DIST=${DIST:-$top/dist-phone}
STOCK_MODULES=${STOCK_MODULES:-$(ls -d "$top"/backups/flash-*/unpacked/rootfs2/lib/modules 2>/dev/null | head -n 1)}
KERNEL_DIR=$(ls -d "$OPENWRT_DIR"/build_dir/target-arm*/linux-airoha_en7523/linux-6.*)
CROSS=$(ls "$OPENWRT_DIR"/staging_dir/toolchain-arm*/bin/arm-openwrt-linux-muslgnueabi-gcc)
CROSS=${CROSS%gcc}

# DC/DC converter IB12: this board's (notes/phone.md). Another one's can be
# destroyed by the settings below, and the other way round.
grep -q '^DXS_DCDC_ib12:=IB12$' "$OPENWRT_DIR/package/en75xx-voip/Makefile" ||
	{ echo "$OPENWRT_DIR has no en75xx-voip with the variant ib12: update the parent" >&2; exit 1; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
make -C "$OPENWRT_DIR" package/en75xx-voip/clean package/en75xx-voip/compile V=s -j"${JOBS:-4}" \
	CONFIG_PACKAGE_kmod-en75xx-lec=m CONFIG_PACKAGE_kmod-en75xx-pcm=m \
	CONFIG_PACKAGE_kmod-en75xx-slic-serial=m CONFIG_PACKAGE_kmod-en75xx-slic-dxs-ib12=m \
	CONFIG_PACKAGE_kmod-en75xx-slic-dxs-ibb12= > "$tmp/log" 2>&1 || { tail -n 40 "$tmp/log" >&2; exit 1; }
voip=$(ls -d "${KERNEL_DIR%/*}"/en75xx-voip-*/)

mkdir "$tmp/helper" "$tmp/out"
cp "$here/Kbuild" "$here/mt41p-phone.c" "$tmp/helper/"
STAGING_DIR=$OPENWRT_DIR/staging_dir PATH=$PATH:$OPENWRT_DIR/staging_dir/host/bin \
	make -s -C "$KERNEL_DIR" ARCH=arm CROSS_COMPILE="$CROSS" M="$tmp/helper" modules
for m in "$voip"src/en75xx-lec.ko "$voip"src/en75xx-pcm.ko "$voip"src/en75xx-voice.ko "$voip"src/en75xx-isi-spi.ko \
	"$voip"dxs-build-ib12/src/drv_tapi_dxs.ko "$voip"src/en75xx-slic-dxs.ko "$tmp/helper/mt41p-phone.ko"; do
	"${CROSS}strip" -g -o "$tmp/out/${m##*/}" "$m"
done
cp "$voip"en75xx-test "$voip"en75xx-looptest "$here/../phone.sh" "$tmp/out/"
# phone.sh compares this with "uname -r; uname -v"
sed -n 's/^#define UTS_\(RELEASE\|VERSION\) "\(.*\)"$/\2/p' \
	"$KERNEL_DIR/include/generated/utsrelease.h" "$KERNEL_DIR/include/generated/utsversion.h" > "$tmp/out/kernel"

# cut <offset> <bytes> <SHA-256> <file>
cut_out() {
	tail -c +$(($1 + 1)) "$STOCK_MODULES/slic3_intel.ko" | head -c "$2" > "$tmp/out/firmware/airoha-voice/$4"
	echo "$3  $tmp/out/firmware/airoha-voice/$4" | sha256sum -c --quiet || { echo "slic3_intel.ko is not the one that is known" >&2; exit 1; }
}
if [ -f "$STOCK_MODULES/slic3_intel.ko" ]; then
	mkdir -p "$tmp/out/firmware/airoha-voice"
	cut_out 0x2d9d4 20168 779afa0255e079319ccb264acba714816505c7bcda60c73b967b0c2259dae824 DXS_FW.bin
	# stock has three of them. This is the one it takes for U-Boot's slic_type=IB
	cut_out 0x28118 498 a3d4abef377a48d717c49d357798a8a1d5bed624c612212ff8d89417b5fd33a8 DXS_BBD_IB12.bin
else
	echo "no stock modules: without the chip's firmware only the step identity can run" >&2
fi

sh "$top/tests/phone-modules.sh" "$tmp/out" "$KERNEL_DIR/Module.symvers" "${CROSS}nm"
(cd "$tmp/out" && find . -type f ! -name SHA256SUMS -exec sha256sum {} + > SHA256SUMS)
rm -rf "$DIST"
cp -r "$tmp/out" "$DIST"
echo "modules for kernel $(tr '\n' ' ' < "$DIST/kernel")in $DIST"
