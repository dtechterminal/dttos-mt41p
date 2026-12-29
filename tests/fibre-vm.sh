#!/bin/sh
# Runs tools/fibre-rx.sh with the real modules in the real kernel, in an
# emulated router: does every step pass, does trouble stop it, does the kernel
# stay quiet. The kernel, its modules and the programs are those of the image.
# The hardware is played by tests/fibre-vm/vm.py: this says nothing about
# whether the real chips do what we think.
#
#   tests/fibre-vm.sh <dist-fibre> <rootfs.squashfs> <kernel tree>
#
# The directory is what tools/fibre-rx/build.sh made, the kernel tree the one it
# used (with vmlinux). Needs qemu-system-arm (QEMU, QEMU_ARGS), cpp, cpio and
# unsquashfs. OPENWRT_DIR as in build.sh. KEEP_LOG=<file> keeps the serial
# output. 20 minutes on a busy PC.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
[ $# = 3 ] || { sed -n 's/^#   tests/usage: tests/p' "$0" >&2; exit 2; }
fibre=$1 rootfs=$2 kernel=$(realpath "$3")
OPENWRT_DIR=$(realpath "${OPENWRT_DIR:-$here/../openwrt}")
gcc=$(ls "$OPENWRT_DIR"/staging_dir/toolchain-arm*/bin/arm-openwrt-linux-muslgnueabi-gcc)
export STAGING_DIR="$OPENWRT_DIR/staging_dir"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

"${gcc%gcc}objcopy" -O binary "$kernel/vmlinux" "$T/Image"
"$gcc" -c -o "$T/start.o" "$here/fibre-vm/start.S"
"${gcc%gcc}objcopy" -O binary "$T/start.o" "$T/start.bin"

mkdir "$T/art"
cp "$here/fibre-vm/test-art.c" "$here/fibre-vm/test-pulse.c" "$T/art/"
echo 'obj-m := test-art.o test-pulse.o' > "$T/art/Kbuild"
PATH=$PATH:$OPENWRT_DIR/staging_dir/host/bin make -s -C "$kernel" ARCH=arm CROSS_COMPILE="${gcc%gcc}" \
	M="$T/art" modules 2>"$T/log" || { cat "$T/log" >&2; exit 1; }

# (it cannot make the device files, and need not)
unsquashfs -q -n -d "$T/root" "$rootfs" >/dev/null 2>&1 || [ -x "$T/root/bin/busybox" ]
mkdir "$T/root/t"
cp "$T/art/test-art.ko" "$T/art/test-pulse.ko" "$T/root/t/"
cp -r "$fibre" "$T/root/t/fibre"
# the script under test is the one of this tree
cp "$here/../tools/fibre-rx.sh" "$T/root/t/fibre/"
(cd "$T/root/t/fibre" && sha256sum -- *.ko fibre-rx.sh kernel > SHA256SUMS)
cp "$here/fibre-vm/init" "$T/root/init"
# a minute of watching is a second here
printf '#!/bin/sh\n[ "$1" -lt 10 ] || set -- 1\nexec busybox sleep "$1"\n' > "$T/root/t/sleep"
printf '#!/bin/sh\nshift\nexec busybox timeout 1 "$@"\n' > "$T/root/t/timeout"
chmod +x "$T/root/init" "$T/root/t/sleep" "$T/root/t/timeout"
(cd "$T/root" && find . | cpio -o -H newc -R 0:0 2>/dev/null) > "$T/initrd"
rm -rf "$T/root"

awk '/^\+\/ \{/ { p = 1 } p && /^\+/ { print substr($0, 2) }' "$here"/../device/openwrt-patches/0020-*.patch > "$T/fibre.dtsi"
end=$(printf '0x%x' $((0x51000000 + $(stat -c %s "$T/initrd"))))
sed "s/INITRD_END/$end/" "$here/fibre-vm/board.dts" > "$T/board.dts"
cpp -nostdinc -undef -x assembler-with-cpp -I "$kernel/include" "$T/board.dts" |
	"$kernel/scripts/dtc/dtc" -q -O dtb -o "$T/board.dtb" -

# shellcheck disable=SC2086
python3 -I "$here/fibre-vm/vm.py" "${QEMU:-qemu-system-arm}" "$T" ${QEMU_ARGS:-} && rc=0 || rc=$?
[ -z "${KEEP_LOG:-}" ] || cp "$T/serial.log" "$KEEP_LOG"
exit $rc
