#!/bin/sh
# Builds mt41p-pse.ko on the PC, a module that prints three registers of the
# packet buffer and writes none. It is not in the image, and this never talks to
# the router.
#
#   tools/pse-regs/build.sh [<folder for the module>]      (default .)
#
#   OPENWRT_DIR  the OpenWrt tree the image on the router was built in, after
#                that build (default ./openwrt)
#
# On the router, from /tmp:  insmod mt41p-pse.ko; rmmod mt41p-pse; dmesg | tail -3
set -eu
here=$(cd "$(dirname "$0")" && pwd)
OPENWRT_DIR=$(realpath "${OPENWRT_DIR:-$here/../../openwrt}")
out=$(realpath "${1:-.}")
kernel=$(ls -d "$OPENWRT_DIR"/build_dir/target-arm*/linux-airoha_en7523/linux-6.*)
gcc=$(ls "$OPENWRT_DIR"/staging_dir/toolchain-arm*/bin/arm-openwrt-linux-muslgnueabi-gcc)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp "$here/Kbuild" "$here/mt41p-pse.c" "$tmp/"
STAGING_DIR=$OPENWRT_DIR/staging_dir PATH=$PATH:$OPENWRT_DIR/staging_dir/host/bin \
	make -s -C "$kernel" ARCH=arm CROSS_COMPILE="${gcc%gcc}" M="$tmp" modules
"${gcc%gcc}strip" --strip-debug "$tmp/mt41p-pse.ko"
cp "$tmp/mt41p-pse.ko" "$out/"
echo "$out/mt41p-pse.ko, for the kernel in $kernel"
