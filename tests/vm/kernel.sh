#!/usr/bin/env bash
# The kernel for tests/flash-vm.py: OpenWrt's, for QEMU's "virt" board, with a
# NAND chip made of memory (simnand.c). It changes the tree: give it a copy.
#
#   cp -a openwrt/build_dir/target-*/linux-airoha_en7523/linux-6.18.* /tmp/linux
#   tests/vm/kernel.sh /tmp/linux <path>/arm-openwrt-linux-muslgnueabi-
#
# The kernel is <tree>/arch/arm/boot/zImage then. Needs bc.
#
# flash-vm.py wants a second one beside it, <name>.plain, whose UBI is as Linux has
# it: that one plays U-Boot and stock. For it take our patch out of the tree and build
# again:
#
#   patch -R -p1 -d /tmp/linux < openwrt/target/linux/airoha/patches-6.18/940-*.patch
set -euo pipefail
[ $# = 2 ] || { sed -n '2,/^set /p' "$0" | sed 's/^# \{0,1\}//;$d' >&2; exit 2; }
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$1"
export STAGING_DIR=${STAGING_DIR:-$(dirname "$(dirname "$2")")}
make=(make ARCH=arm CROSS_COMPILE="$2")

cp "$HERE/simnand.c" drivers/mtd/
grep -q simnand drivers/mtd/Makefile || echo 'obj-y += simnand.o' >> drivers/mtd/Makefile
on=(ARCH_VIRT ARM_PSCI POWER_RESET BLK_DEV NET_CORE VIRTIO VIRTIO_MMIO VIRTIO_BLK VIRTIO_NET HW_RANDOM HW_RANDOM_VIRTIO
	SERIAL_AMBA_PL011 SERIAL_AMBA_PL011_CONSOLE RTC_CLASS RTC_DRV_PL031 DEVTMPFS DEVTMPFS_MOUNT)
off=(WERROR DEBUG_INFO MODULE_SIG BLK_DEV_INITRD)
./scripts/config $(printf -- '-e %s ' "${on[@]}") $(printf -- '-d %s ' "${off[@]}") --set-str INITRAMFS_SOURCE ""
"${make[@]}" olddefconfig </dev/null >/dev/null
for o in ARCH_VIRT VIRTIO_BLK VIRTIO_NET SERIAL_AMBA_PL011_CONSOLE MTD_UBI MTD_UBI_BLOCK UBIFS_FS PSTORE_RAM PSTORE_CONSOLE OVERLAY_FS; do
	grep -q "^CONFIG_$o=y" .config || { echo "CONFIG_$o is off" >&2; exit 1; }
done
"${make[@]}" -j"${JOBS:-4}" zImage </dev/null
