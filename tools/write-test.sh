# Does our driver write this flash chip right, and can stock read it? For the
# first starts of an image that may write, before anything relies on it. Read this
# file into a shell there and call the tests, from the top. The first three only
# read. The others need the owner's permission.
#
#   read_test          in any image and in stock: the whole flash, how many bits had
#                      to be corrected, and whether empty pages read as empty. UBI's
#                      check of its writes needs that. No line about a block should
#                      come, and no new error. Also how many blocks do not begin
#                      with UBI's header: only bad ones may
#   read_volumes       in any image, soon after its start: was it clean? That is what
#                      our kernel says when it found nothing odd while it looked
#                      through the flash. When it did, an image that can write does
#                      not write. Also reads every volume, as UBI reads it
#   rest_sums          in any image and in stock: check sums of what no step may
#                      change: bank 2, art, boarddata, mtd0 and the environment
#                      without the boot flags, and the number of bad blocks. The same
#                      before and after each step. When it is not: notes/way-back.md,
#                      "When bank 2 is not whole", before any restart
#   write_test_block   writes one block of boot1, and nothing else of any volume
#   write_test_block same   the same, but with what is in that block already, the
#                      end of the kernel's image. Choose OpenWrt in stock again
#                      afterwards, without writing boot1: when it starts, U-Boot
#                      can read our writing, too
#   write_test         writes all of boot1 six times, 22 MB. Every round also makes
#                      UBI write its volume table twice, both copies: the list of
#                      all volumes, without which nothing starts any more
#
# Afterwards start stock, and there write_test_read_block or write_test_read has
# to print the same.
#
# The last round of write_test puts back what boot1 held before, so OpenWrt can be
# chosen again without writing it. write_test_block does not: stock has to find
# something there that was never in this block before, else it proves nothing.
# After that write boot1 again (tools/try-image.sh). Until then only stock starts.
#
# boot1 is free for this: OpenWrt runs from memory and rootfs1. But only as long as
# the next start is stock. The tests refuse unless both copies of U-Boot's
# environment lead there.

# the last block of boot1, and the size of one
WRITE_TEST_BLOCK=28
WRITE_TEST_LEB=126976

read_test() {
	local mtd=/sys/class/mtd/mtd1 b n was t empty=0 bare=0

	[ "$(cat $mtd/name)" = ubi ] || { echo "mtd1 is not ubi"; return 1; }
	was=$(cat $mtd/corrected_bits $mtd/ecc_failures | xargs); t=$(cut -d. -f1 /proc/uptime)
	cat /dev/mtd1ro >/dev/null || return 1
	echo "read in $(($(cut -d. -f1 /proc/uptime) - t)) s, corrected bits and errors: $was before, $(cat $mtd/corrected_bits $mtd/ecc_failures | xargs) after"
	for b in $(seq 0 $(($(cat $mtd/size) / 131072 - 1))); do
		# the last page of the block, without the bytes 0xff
		n=$(dd if=/dev/mtd1ro bs=2048 skip=$((b * 64 + 63)) count=1 2>/dev/null | tr -d '\377' | wc -c)
		[ "$n" -gt 0 ] || empty=$((empty + 1))
		[ "$n" = 0 ] || [ "$n" -ge 40 ] || echo "block $b: an empty page with $n wrong bytes?"
		[ "$(dd if=/dev/mtd1ro bs=4 skip=$((b * 32768)) count=1 2>/dev/null | tr -d '\000')" = 'UBI#' ] || bare=$((bare + 1))
	done
	echo "$empty blocks end with an empty page"
	n=$(cat /sys/class/ubi/ubi0/bad_peb_count)
	[ $bare -le "$n" ] || { echo "STOP: $bare blocks do not begin with UBI's header, and only $n are bad"; return 1; }
	echo "$bare blocks do not begin with UBI's header, $n are bad"
}

read_volumes() {
	local v n

	for v in /sys/class/ubi/ubi0_*; do
		cat "/dev/${v##*/}" >/dev/null || { echo "STOP: $(cat "$v/name") cannot be read"; return 1; }
	done
	n=$(dmesg | grep -c 'ubi0.*not clean: ')
	[ "$n" = 0 ] || { echo "STOP: this start was not clean"; dmesg | grep 'ubi0.*not clean: '; return 1; }
	dmesg | grep -q 'ubi0: a clean start' || { echo "STOP: the kernel log does not say that this start was clean, or no longer goes back that far. Restart, and call this first"; return 1; }
	echo "good: a clean start, $(dmesg | grep -c 'ubi0.*bit-flip') lines about bits that were corrected"
}

rest_sums() {
	local v name env

	for v in /sys/class/ubi/ubi0_*; do
		name=$(cat "$v/name")
		case "$name" in boot2 | rootfs2 | art | boarddata) echo "$name $(sha256sum <"/dev/${v##*/}" | cut -c1-16)" ;; esac
	done
	echo "mtd0 $(sha256sum </dev/mtd0ro | cut -c1-16)"
	echo "bad blocks $(cat /sys/class/ubi/ubi0/bad_peb_count)"
	# Never print the environment itself: it holds the router's identity
	if command -v fw_printenv >/dev/null; then
		env=$(fw_printenv 2>&1) || env=
	else
		. /lib/upgrade/mt41p-bank.sh
		env=$(mt41p_env | sed 1d | tr '\001' '\n')
	fi
	case "$env" in *"Bad CRC"*) env= ;; *boot_try=*) ;; *) env= ;; esac
	[ "$env" ] || { echo "environment CANNOT BE READ"; return 1; }
	echo "environment $(echo "$env" | grep -vE '^(active_image|new_image|boot_try|extra|mt41p_[a-z]*)=' | sort | sha256sum | cut -c1-16)"
}

write_test_read() { sha256sum </dev/ubi0_2 | cut -d' ' -f1; }
write_test_read_block() {
	dd if=/dev/ubi0_2 bs=$WRITE_TEST_LEB skip=$WRITE_TEST_BLOCK count=1 2>/dev/null | sha256sum | cut -d' ' -f1
}

write_test_ready() {
	local n env

	[ "$(cat /sys/class/ubi/ubi0_2/name)" = boot1 ] || { echo "volume 2 is not boot1"; return 1; }
	grep -q ' root=/dev/ubiblock0_4 ' /proc/cmdline || { echo "this is not OpenWrt from bank 1"; return 1; }
	[ "$(cat /sys/class/ubi/ubi0/ro_mode)" = 0 ] || { echo "the flash is read-only"; return 1; }
	# with fw_setenv boot-guard has made this bank the next one
	! command -v fw_setenv >/dev/null || { echo "for an image without uboot-envtools only"; return 1; }
	. /lib/upgrade/mt41p-bank.sh
	[ "$(mt41p_next)" = "2 ever" ] || { echo "the next start would not be stock. $(boot-guard status | tr "\n" " ")"; return 1; }
	# and if U-Boot had to take the other copy? 1/1/1 starts bank 1 once more
	for n in 1 2; do
		env=$(mt41p_copy $n) || { echo "copy $n of the U-Boot environment is damaged"; return 1; }
		case "$(mt41p_of "$env" active_image)/$(mt41p_of "$env" new_image)/$(mt41p_of "$env" boot_try)" in
		1/1/[0-9] | 2/*/-1) ;;
		*) echo "copy $n of the U-Boot environment does not lead to stock"; return 1 ;;
		esac
	done
}

write_test_bad() {
	echo "WRONG: $*. boot1 may not be whole now. The next start is stock: write boot1 again there"
	return 1
}

# write_test_same <name of the function that reads>: is it what /tmp/write-test holds?
write_test_same() {
	sync; echo 3 >/proc/sys/vm/drop_caches
	SUM=$(sha256sum </tmp/write-test | cut -d' ' -f1)
	[ "$($1)" = "$SUM" ] || { write_test_bad "it reads back differently"; return 1; }
	[ "$(cat /sys/class/ubi/ubi0/ro_mode)" = 0 ] || { write_test_bad "UBI has found an error, see dmesg"; return 1; }
}

write_test_end() {
	rm -f /tmp/write-test
	dmesg | grep -iE 'ubi.*(error|warn)|spi-nand.*(error|fail)|bad block'
	echo "good: $SUM"
}

# Not with ubiupdatevol, which always writes the volume table, too. Numbers of
# the two calls: include/uapi/mtd/ubi-user.h, direct writes and "erase a block".
write_test_block() {
	write_test_ready || return 1
	if [ "$1" = same ]; then
		dd if=/dev/ubi0_2 bs=$WRITE_TEST_LEB skip=$WRITE_TEST_BLOCK count=1 of=/tmp/write-test 2>/dev/null
		[ "$(tr -d '\377' </tmp/write-test | wc -c)" -gt 2048 ] || { echo "the kernel's image ends before this block"; return 1; }
	else
		head -c $WRITE_TEST_LEB /dev/urandom >/tmp/write-test
	fi
	ucode -e '
		import { open, readfile, IOC_DIR_WRITE } from "fs";
		const n = +ARGV[0], leb = +ARGV[1], none = "\0\0\0\0\0\0\0";
		const f = open("/dev/ubi0_2", "r+");
		const ok = f && f.ioctl(IOC_DIR_WRITE, 0x4f, 6, "\x01" + none + "\x01" + none) != null &&
			f.ioctl(IOC_DIR_WRITE, 0x4f, 1, chr(n) + "\0\0\0") != null &&
			f.seek(n * leb) && f.write(readfile("/tmp/write-test")) == leb && f.flush();
		if (!ok) print("UBI said no: ", f?.error() ?? "cannot open it", "\n");
		exit(ok ? 0 : 1);
	' $WRITE_TEST_BLOCK $WRITE_TEST_LEB || { write_test_bad "the block was not written"; return 1; }
	write_test_same write_test_read_block && write_test_end
}

write_test() {
	local n size

	write_test_ready || return 1
	size=$(cat /sys/class/ubi/ubi0_2/data_bytes)
	cat /dev/ubi0_2 >/tmp/boot1 && [ "$(wc -c </tmp/boot1)" = "$size" ] || { echo "boot1 cannot be read, nothing was written"; return 1; }
	for n in 1 2 3 4 5 6; do
		if [ $n = 6 ]; then mv /tmp/boot1 /tmp/write-test; else head -c "$size" /dev/urandom >/tmp/write-test; fi
		ubiupdatevol /dev/ubi0_2 /tmp/write-test || { write_test_bad "round $n was not written"; return 1; }
		write_test_same write_test_read || { echo "that was round $n"; return 1; }
	done
	write_test_end
	echo "boot1 holds again what it held before"
}
