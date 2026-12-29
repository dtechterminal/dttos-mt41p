#!/bin/sh
# For tests/nat-test.sh: the router's kernel options (.config in the tree) and what
# QEMU's "virt" board needs. The modules of the image go on fitting.
#   tests/nat-test/kernel-options.sh <copy of the built kernel tree>
#   make -C <copy> ARCH=arm CROSS_COMPILE=... olddefconfig zImage
set -e
cd "$1"
for o in ARCH_VIRT ARM_PSCI NET_CORE VIRTIO VIRTIO_MENU VIRTIO_MMIO VIRTIO_BLK VIRTIO_NET BLK_DEV BLK_DEV_LOOP \
	SERIAL_AMBA_PL011 SERIAL_AMBA_PL011_CONSOLE DEVTMPFS DEVTMPFS_MOUNT \
	EXT4_FS EXT4_FS_POSIX_ACL EXT4_FS_SECURITY; do
	./scripts/config -e "$o"
done
for o in WERROR DEBUG_INFO PCIE_MEDIATEK PCIE_MEDIATEK_GEN3; do ./scripts/config -d "$o"; done
