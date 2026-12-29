#!/usr/bin/env bash
# Two things about a lost WiFi chip that only a real kernel can show, in an emulated
# router with the kernel, the modules and the programs of the image:
# 1. An interrupt line with a chained handler that nobody serves. Does it keep a
#    processor busy without end, does tools/cpu-time.sh show that, and does the way of
#    airoha_wed.c switch it off? With the interrupt controller of the router (GICv3).
# 2. The event of the WiFi driver. Does it come through procd to mt41p-wed, also while
#    the modules are loaded, and does that switch the WED off for the next start?
# There is no WED, no PCIe and no WiFi chip in it: this says nothing about the hardware.
#
#   tests/wed-vm.sh <boot.itb> <rootfs.squashfs> <kernel tree>
#
# The kernel tree is the one of the image, for the two test modules. Needs
# qemu-system-arm (QEMU, QEMU_ARGS), dtc, fdtget, cpio and unsquashfs. OPENWRT_DIR as in
# build.sh. KEEP_LOG=<file> keeps the serial output. A few minutes.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
[ $# = 3 ] || { sed -n 's/^#   tests/usage: tests/p' "$0" >&2; exit 2; }
itb=$1 rootfs=$2 kernel=$(realpath "$3")
OPENWRT_DIR=$(realpath "${OPENWRT_DIR:-$here/../openwrt}")
gcc=$(ls "$OPENWRT_DIR"/staging_dir/toolchain-arm*/bin/arm-openwrt-linux-muslgnueabi-gcc)
export STAGING_DIR="$OPENWRT_DIR/staging_dir"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

# the first 32 KiB are the guard of the image, which needs the watchdog of the router
fdtget -t r "$itb" /images/kernel-1 data | head -c -1 | xz --format=lzma -dc | tail -c +32769 >"$T/Image"
"$gcc" -c -o "$T/start.o" "$here/fibre-vm/start.S"
"${gcc%gcc}objcopy" -O binary "$T/start.o" "$T/start.bin"
mkdir "$T/mod"
cp "$here"/wed-vm/test-*.c "$T/mod/"
echo 'obj-m := test-line.o test-event.o' >"$T/mod/Kbuild"
PATH=$PATH:$OPENWRT_DIR/staging_dir/host/bin make -s -C "$kernel" ARCH=arm CROSS_COMPILE="${gcc%gcc}" \
	M="$T/mod" modules 2>"$T/log" || { cat "$T/log" >&2; exit 1; }

# (it cannot make the device files, and need not)
unsquashfs -q -n -d "$T/root" "$rootfs" >/dev/null 2>&1 || [ -x "$T/root/bin/busybox" ]
mkdir "$T/root/t"
cp "$T"/mod/test-*.ko "$here/../tools/cpu-time.sh" "$T/root/t/"

# run <what>: starts the root file system as it is now
run() {
	local end l
	(cd "$T/root" && find . | cpio -o -H newc -R 0:0 2>/dev/null) >"$T/initrd"
	end=$(printf '0x%x' $((0x51000000 + $(stat -c %s "$T/initrd"))))
	sed "s/INITRD_END/$end/" "$here/wed-vm/board.dts" | dtc -q -I dts -O dtb -o "$T/board.dtb" -
	truncate -s 0 "$T/regs"; truncate -s 16M "$T/regs"; : >"$T/serial"
	l=
	for f in Image,0x40208000 board.dtb,0x50100000 initrd,0x51000000 start.bin,0x50000000; do
		l="$l -device loader,addr=${f#*,},file=$T/${f%,*},force-raw=on"
	done
	# shellcheck disable=SC2086
	timeout 900 "${QEMU:-qemu-system-arm}" ${QEMU_ARGS:-} -M virt,highmem=off,gic-version=3 -cpu cortex-a7 \
		-smp 2 -m 512 -nic none -display none -monitor none -no-reboot \
		-object "memory-backend-file,id=regs,share=on,mem-path=$T/regs,size=16M" \
		-device ivshmem-plain,memdev=regs,addr=1.0 -chardev "file,id=serial,path=$T/serial" \
		-device pci-serial,chardev=serial,addr=2.0 $l \
		-device loader,addr=0x50000000,cpu-num=0 </dev/null || echo "the emulator ended with $?"
	[ -z "${KEEP_LOG:-}" ] || cp "$T/serial" "$KEEP_LOG.$1"
	echo "# $1"
	tr -d '\r' <"$T/serial" | sed -n 's/^= FAIL/BAD  /p; s/^= OK/ok   /p; s/^= /#    /p'
	grep -aq '^= END' "$T/serial" || { echo "BAD   $1: did not come to its end"; tail -n 20 "$T/serial"; }
	! tr -d '\r' <"$T/serial" | grep -aq '^= FAIL' && grep -aq '^= END' "$T/serial"
}
rc=0
cp "$here/wed-vm/init-line" "$T/root/init"
chmod +x "$T/root/init"
run line || rc=1

# The start of the image with procd, but only with the two services that belong to it
printf '#!/bin/sh\nexport INITRAMFS=1\nexec /sbin/init\n' >"$T/root/init"
rm -f "$T"/root/etc/rc.d/S*
ln -s ../init.d/mt41p-wed "$T/root/etc/rc.d/S09mt41p-wed"
ln -s ../init.d/boot "$T/root/etc/rc.d/S10boot"
cp "$here/wed-vm/last" "$T/root/etc/init.d/last"
chmod +x "$T/root/etc/init.d/last"
ln -s ../init.d/last "$T/root/etc/rc.d/S99last"
echo on >"$T/root/etc/mt41p-wed"
echo on >"$T/root/etc/mt41p-wed-flows"
modules=$(dirname "$(find "$T/root/lib/modules" -name airoha-wed.ko)")
cp "$T/mod/test-event.ko" "$modules/"
echo test-event >"$T/root/etc/modules.d/zz-test"
# what the modules are loaded with: between the two services
printf '#!/bin/sh /etc/rc.common\nSTART=09\nboot() { cp /etc/modules.conf /etc/before; }\n' >"$T/root/etc/init.d/zz-before"
chmod +x "$T/root/etc/init.d/zz-before"
ln -s ../init.d/zz-before "$T/root/etc/rc.d/S09zz-before"
run event || rc=1
exit $rc
