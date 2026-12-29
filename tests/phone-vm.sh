#!/bin/sh
# Runs tools/phone.sh with the real modules in the real kernel, in an emulated
# router: does every step pass, does trouble stop it, is everything taken away
# again, what is the chip told, and does the kernel stay quiet. The kernel, its
# modules and the programs are those of the image.
#
# The line chip is made up (tests/phone-vm/chip.h), and there is no sound. This
# says nothing about whether the real chip does what we think.
#
#   tests/phone-vm.sh <dist-phone> <rootfs.squashfs> <kernel tree>
#
# The directory is what tools/phone/build.sh made, with the firmware in it; the
# kernel tree the one it used (with vmlinux), and the package en75xx-voip is
# still built beside it. Needs qemu-system-arm (QEMU, QEMU_ARGS), cpp, cpio and
# unsquashfs. OPENWRT_DIR as in build.sh. KEEP_LOG=<file> keeps the serial output.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
[ $# = 3 ] || { sed -n 's/^#   tests/usage: tests/p' "$0" >&2; exit 2; }
phone=$1 rootfs=$2 kernel=$(realpath "$3")
OPENWRT_DIR=$(realpath "${OPENWRT_DIR:-$here/../openwrt}")
gcc=$(ls "$OPENWRT_DIR"/staging_dir/toolchain-arm*/bin/arm-openwrt-linux-muslgnueabi-gcc)
voip=$(ls -d "${kernel%/*}"/en75xx-voip-*/)
export STAGING_DIR="$OPENWRT_DIR/staging_dir"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

"${gcc%gcc}objcopy" -O binary "$kernel/vmlinux" "$T/Image"
# RAM where the router has it, from 0x80000000: the PCM block reaches no other
high='s/0x40\(20[08]000\)/0x80\1/; s/0x5\([01][01]00000\|ff80000\)/0x9\1/; s/@4020/@8020/; s/@5ff8/@9ff8/'
sed "$high" "$here/fibre-vm/start.S" > "$T/start.S"
"$gcc" -c -o "$T/start.o" "$T/start.S"
"${gcc%gcc}objcopy" -O binary "$T/start.o" "$T/start.bin"

# the transport once more, with the made-up chip behind it
mkdir "$T/chip"
cp "$here/phone-vm/chip.h" "$voip"src/en75xx_isi_spi.c "$voip"src/*.h "$T/chip/"
cat > "$T/chip/Kbuild" <<-'END'
	obj-m := en75xx-isi-spi.o
	en75xx-isi-spi-y := en75xx_isi_spi.o
	ccflags-y := -I$(src) -include $(src)/chip.h
END
PATH=$PATH:$OPENWRT_DIR/staging_dir/host/bin make -s -C "$kernel" ARCH=arm CROSS_COMPILE="${gcc%gcc}" \
	M="$T/chip" modules 2>"$T/log" || { cat "$T/log" >&2; exit 1; }

# (it cannot make the device files, and need not)
unsquashfs -q -n -d "$T/root" "$rootfs" >/dev/null 2>&1 || [ -x "$T/root/bin/busybox" ]
mkdir "$T/root/t"
cp -r "$phone" "$T/root/t/phone"
"${gcc%gcc}strip" -g -o "$T/root/t/phone/en75xx-isi-spi.ko" "$T/chip/en75xx-isi-spi.ko"
# the script under test is the one of this tree
cp "$here/../tools/phone.sh" "$T/root/t/phone/"
(cd "$T/root/t/phone" && find . -type f ! -name SHA256SUMS -exec sha256sum {} + > SHA256SUMS)
cp "$phone/firmware/airoha-voice/DXS_FW.bin" "$T/"
cp "$here/phone-vm/init" "$T/root/init"
# the made-up chip can be another one
printf '#!/bin/sh\ncase $1 in *isi-spi.ko) set -- "$@" $(cat /tmp/chip 2>/dev/null) ;; esac\nexec /sbin/insmod "$@"\n' > "$T/root/t/insmod"
chmod +x "$T/root/init" "$T/root/t/insmod"
(cd "$T/root" && find . | cpio -o -H newc -R 0:0 2>/dev/null) > "$T/initrd"
rm -rf "$T/root"

awk '/^\+\/ \{/ { p = 1 } /^\+\+\+/ { p = 0 } p && /^\+/ { print substr($0, 2) }' \
	"$here"/../device/openwrt-patches/0040-*.patch > "$T/phone.dtsi"
end=$(printf '0x%x' $((0x91000000 + $(stat -c %s "$T/initrd"))))
sed "$high; s/INITRD_END/$end/; s/\"airoha,en7523-scu\"/&, \"syscon\"/; s/fibre.dtsi/phone.dtsi/; s/^#include <dt-bindings\/gpio.*/&\n#include <dt-bindings\/interrupt-controller\/arm-gic.h>/" \
	"$here/fibre-vm/board.dts" > "$T/board.dts"
cpp -nostdinc -undef -x assembler-with-cpp -I "$kernel/include" "$T/board.dts" |
	"$kernel/scripts/dtc/dtc" -q -O dtb -o "$T/board.dtb" -

# shellcheck disable=SC2086
python3 -I "$here/phone-vm/vm.py" "${QEMU:-qemu-system-arm}" "$T" ${QEMU_ARGS:-} && rc=0 || rc=$?
[ -z "${KEEP_LOG:-}" ] || cp "$T/serial.log" "$KEEP_LOG"
exit $rc
