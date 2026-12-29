#!/bin/sh
# Builds the receive-only fibre test modules on the PC. Nothing of this goes
# into an image, and it never talks to the router.
#
#   tools/fibre-rx/build.sh
#
#   PARENT_DIR   the parent checkout (default ./parent)
#   OPENWRT_DIR  the OpenWrt tree the image on the router was built in, after
#                that build (default ./openwrt)
#   KERNEL_DIR   its built kernel, when that is somewhere else
#   DIST         where the modules go (default ./dist-fibre)
#
# The files of the transmitter are not even copied to where this builds.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
top=$(cd "$here/../.." && pwd)
PARENT_DIR=${PARENT_DIR:-$top/parent}
OPENWRT_DIR=$(realpath "${OPENWRT_DIR:-$top/openwrt}")
DIST=${DIST:-$top/dist-fibre}
KERNEL_DIR=${KERNEL_DIR:-$(ls -d "$OPENWRT_DIR"/build_dir/target-arm*/linux-airoha_en7523/linux-6.*)}
CROSS=$(ls "$OPENWRT_DIR"/staging_dir/toolchain-arm*/bin/arm-openwrt-linux-muslgnueabi-gcc)
gpon=$PARENT_DIR/packages/g2425g-gpon/src
optics=$PARENT_DIR/packages/g2425g-optics-en7571/src
[ -f "$gpon/phy-xpon-en7523.c" ] || { echo "$PARENT_DIR has no EN7523 fibre code" >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/pon" "$tmp/optics" "$tmp/helper"
cp -r "$gpon/." "$tmp/pon/"
cp "$optics/Kbuild" "$optics/en7571-main.c" "$optics/en7571-hw.h" "$tmp/optics/"
cp -r "$gpon/include" "$tmp/optics/"
cp "$here/Kbuild" "$here/mt41p-fibre.c" "$tmp/helper/"

kmake() {
	STAGING_DIR=$OPENWRT_DIR/staging_dir PATH=$PATH:$OPENWRT_DIR/staging_dir/host/bin \
		make -s -C "$KERNEL_DIR" -j"${JOBS:-4}" ARCH=arm CROSS_COMPILE="${CROSS%gcc}" "$@" modules
}
kmake M="$tmp/pon"
kmake M="$tmp/optics" KBUILD_EXTRA_SYMBOLS="$tmp/pon/Module.symvers" EN7571_ALLOW_LASER_TRANSMIT=n
kmake M="$tmp/helper"

mkdir -p "$DIST"
rm -f "$DIST"/*.ko "$DIST/fibre-rx.sh" "$DIST/kernel" "$DIST/SHA256SUMS"
cp "$tmp"/*/*.ko "$here/../fibre-rx.sh" "$DIST/"
# fibre-rx.sh compares this with "uname -r; uname -v"
sed -n 's/^#define UTS_\(RELEASE\|VERSION\) "\(.*\)"$/\2/p' \
	"$KERNEL_DIR/include/generated/utsrelease.h" "$KERNEL_DIR/include/generated/utsversion.h" > "$DIST/kernel"
sh "$top/tests/fibre-modules.sh" "$DIST" "$KERNEL_DIR/Module.symvers" "${CROSS%gcc}nm"
(cd "$DIST" && sha256sum -- *.ko fibre-rx.sh kernel > SHA256SUMS)
echo "modules for kernel $(tr '\n' ' ' < "$DIST/kernel")in $DIST"
