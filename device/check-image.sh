#!/usr/bin/env bash
# Checks an MT41P image on the PC before anybody thinks of flashing it.
#   device/check-image.sh [--writable] [--release] <boot.itb> <rootfs.squashfs> [<kernel .config>]
# --writable: an image that may write its own bank, its settings and the boot
# flags. Without it nothing in the flash may be writable.
# --release: it is for everybody, so it may not name a folder of the PC. Else a note says so.
# Needs dtc, fdtget, fdtput, xz and unsquashfs. Exit status 0: all checks passed.
set -u

WRITABLE='' PUBLIC=''
[ "${1:-}" != --writable ] || { WRITABLE=1; shift; }
[ "${1:-}" != --release ] || { PUBLIC=1; shift; }
[ $# = 2 ] || [ $# = 3 ] || { sed -n '2,7s/^# //p' "$0" >&2; exit 2; }
for t in dtc fdtget fdtput xz unsquashfs; do
	command -v $t >/dev/null || { echo "$0: $t is missing" >&2; exit 2; }
done
ITB=$(realpath "$1") ROOTFS=$(realpath "$2") CONFIG=${3:-}
T=$(mktemp -d) && trap 'rm -rf "$T"' EXIT
HERE=$(realpath "$(dirname "$0")")
BAD=0
ok()   { echo "ok    $*"; }
bad()  { echo "BAD   $*"; BAD=1; }
stop() { bad "$*"; echo "DO NOT FLASH THIS IMAGE."; exit 1; }
# is <what> <wanted> <found>
is()   { if [ "$2" = "$3" ]; then ok "$1: $3"; else bad "$1: '$3', wanted '$2'"; fi; }
# none <what> <pattern> <file>: a file that cannot be searched is bad, too
none() {
	grep -nEi -- "$2" "$3"
	case $? in
	1) ok "$1: none" ;;
	*) bad "$1" ;;
	esac
}
dt()    { fdtget "$T/dtb" "$@" 2>/dev/null; }
props() { fdtget -p "$T/dtb" "$1" 2>/dev/null; }

# U-Boot starts "bootm <addr>#en7523-sutlej-mt41p"
CONF=/configurations/en7523-sutlej-mt41p
KERNEL=$(fdtget "$ITB" $CONF kernel 2>/dev/null)
FDT=$(fdtget "$ITB" $CONF fdt 2>/dev/null)
[ -n "$KERNEL" ] && [ -n "$FDT" ] || stop "no FIT config en7523-sutlej-mt41p"
ok "FIT config en7523-sutlej-mt41p: $KERNEL, $FDT"
# What U-Boot asks for once its environment is lost: it goes back to a built-in
# one with another "boardid", and to bank 1, without a fallback to stock.
SECOND=/configurations/en7523-sutlej
if [ "$(fdtget "$ITB" $SECOND kernel $SECOND fdt 2>/dev/null | xargs)" = "$KERNEL $FDT" ]; then
	ok "FIT config en7523-sutlej: the same"
elif [ -n "$WRITABLE" ]; then bad "FIT config en7523-sutlej: missing, or not the same"
else echo "NOTE  no FIT config en7523-sutlej: with a lost U-Boot environment this image does not start"; fi
is "compression" lzma "$(fdtget "$ITB" "/images/$KERNEL" compression)"
is "load address" 80200000 "$(fdtget -t x "$ITB" "/images/$KERNEL" load)"
is "entry" 80200000 "$(fdtget -t x "$ITB" "/images/$KERNEL" entry)"

# fdtget ends raw data with a newline of its own
fdtget -t r "$ITB" "/images/$KERNEL" data | head -c -1 > "$T/kernel.lzma"
fdtget -t r "$ITB" "/images/$FDT" data | head -c -1 > "$T/dtb"
[ -s "$T/kernel.lzma" ] && [ -s "$T/dtb" ] || stop "cannot take the FIT apart"
dtc -q -I dtb -O dts -o "$T/dts" "$T/dtb" && [ -s "$T/dts" ] || stop "cannot read the device tree"
xz --format=lzma -dc "$T/kernel.lzma" > "$T/Image" && [ -s "$T/Image" ] || stop "the kernel does not unpack"

# U-Boot's CONFIG_SYS_BOOTM_LEN
SIZE=$(stat -c %s "$T/Image")
[ "$SIZE" -lt 16777216 ] && ok "unpacked kernel: $SIZE of 16777215 bytes" ||
	bad "unpacked kernel: $SIZE bytes, U-Boot takes 16777215"

# In front of the kernel, which needs 0x80208000: laser off, watchdog on. The
# device tree has to hand the watchdog to Linux, or it fires during the start.
# U-Boot starts nothing with more reserved areas than its table takes: 7 were
# refused on the router, stock has 3.
head -c 32768 "$T/Image" | grep -aqF "MT41P boot guard" && ok "boot guard: in front of the kernel" ||
	bad "boot guard: missing"
[ "$(tail -c +32769 "$T/Image" | head -c 4 | od -An -tx4 | tr -d ' ')" != 00000000 ] &&
	ok "boot guard: the kernel follows at 32 KiB" || bad "boot guard: no kernel behind it"
is "watchdog: driver" airoha,en7581-wdt "$(dt /watchdog@1fbf0100 compatible)"
is "watchdog: it is on" okay "$(dt -d okay /watchdog@1fbf0100 status)"
AREAS=$(fdtget -l "$T/dtb" /reserved-memory 2>/dev/null | grep -c .)
[ "$AREAS" -le 3 ] && ok "reserved memory: $AREAS areas" || bad "reserved memory: $AREAS areas, too many for U-Boot"

# the volumes of bank 1 as on the one router we know
fits() {
	local size; size=$(stat -c %s "$2")
	if [ "$size" -le "$3" ]; then ok "$1: $size of $3 bytes"
	else echo "NOTE  $1: $size bytes, the volume has $3. It has to be resized first"; fi
}
fits boot1 "$ITB" 3682304
fits rootfs1 "$ROOTFS" 21839872

# Whether the power was cut is told by the log of the kernel before, which only a
# restart leaves in RAM (mt41p-hwnat, tools/fibre-rx.sh). Stock keeps its log there.
LOG=/reserved-memory/ramoops@8ff80000
is "crash log: driver" ramoops "$(dt $LOG compatible)"
is "crash log: it is on" okay "$(dt -d okay $LOG status)"
is "crash log: where stock has it" "8ff80000 80000" "$(dt -t x $LOG reg)"
is "crash log: room for the console" 20000 "$(dt -t x $LOG console-size)"
grep -aqF ramoops.console_size "$T/Image" && ok "crash log: its driver is in the kernel" ||
	bad "crash log: the kernel has no driver for it"

is "board" gxgroup,mt41p "$(dt / compatible | cut -d' ' -f1)"

# The laser: GPIO 16 driven high by one hog, with a driver that acts on it, and
# used by nothing else.
GPIO0=/gpio@1fbf0200
NAND=/spi@1fa10000/nand@0
is "laser: GPIO controller" airoha,en7523-gpio "$(dt $GPIO0 compatible)"
is "laser: its registers" "1fbf0204 4 1fbf0200 4 1fbf0220 4 1fbf0214 4" "$(dt -t x $GPIO0 reg)"
is "laser: it is on" okay "$(dt -d okay $GPIO0 status)"
grep -aqF airoha,en7523-gpio "$T/Image" && ok "laser: its driver is in the kernel" ||
	bad "laser: the kernel has no GPIO driver"
HOGS=$(for n in $(fdtget -l "$T/dtb" $GPIO0 2>/dev/null); do
	props "$GPIO0/$n" | grep -qx gpio-hog && echo "$n"; done)
if [ "$(printf '%s\n' "$HOGS" | grep -c .)" = 1 ]; then
	is "laser: hog on pin 16, active high" "16 0" "$(dt "$GPIO0/$HOGS" gpios)"
	is "laser: hog drives high" output-high "$(props "$GPIO0/$HOGS" |
		grep -E '^(output-(high|low)|input)$' | tr '\n' ' ' | sed 's/ $//')"
	is "laser: hog is on" okay "$(dt -d okay "$GPIO0/$HOGS" status)"
else
	bad "laser: wanted one hog, found: ${HOGS:-none}"
fi
PHANDLE=$(dt -t x $GPIO0 phandle)
[ -n "$PHANDLE" ] || bad "laser: the GPIO controller has no phandle"
none "laser: other users of GPIO 16" "gpios? = .*[< ]0x0*${PHANDLE:-x} 0x0*10 " "$T/dts"
# The nodes of the receiver (patch 0020) and of the phone socket (patch 0040) may
# be there as long as they are switched off and name no pin: these seven, and one
# chip below each of the two buses. Anything else of the fibre side or of the
# phone may not. The phone's block can take GPIO 16 as well.
cp "$T/dtb" "$T/rest"
# The label of the unit's calibration says "laser". It may stay.
echo $NAND/partitions/partition@100000/volumes/ubi-volume-art/nvmem-layout/calibration@60000 > "$T/paths"
# switched_off <what> <node> <driver> [<the chip below it> <its first name>]
switched_off() {
	local P=$2 c
	props "$P" > "$T/node"
	[ -s "$T/node" ] || return 1
	is "$1: $P" "$3" "$(dt "$P" compatible)"
	is "$1: $P is switched off" disabled "$(dt -d okay "$P" status)"
	for c in $(fdtget -l "$T/dtb" "$P"); do
		is "$1: below $P" "${4:-nothing}" "$P/$c"
		is "$1: $P/$c" "${5:-nothing}" "$(dt "$P/$c" compatible | cut -d' ' -f1)"
		is "$1: below $P/$c" "" "$(fdtget -l "$T/dtb" "$P/$c")"
		props "$P/$c" >> "$T/node"
		[ "$P/$c" != "${4:-nothing}" ] || echo "$4" >> "$T/paths"
	done
	none "$1: pins of $P" 'gpio|pinctrl|disable' "$T/node"
	fdtput -r "$T/rest" "$P"
	echo "$P" >> "$T/paths"
}
I2C=/i2c@1fbf8000 CSI=/spi@1fbd1000
switched_off receiver /sif-clock fixed-clock
switched_off receiver $I2C airoha,en7523-i2c $I2C/optical-frontend@70 airoha,en7571
switched_off receiver /pon-phy@1faf0000 airoha,en7523-xpon-phy
switched_off receiver /gpon-rxmon@1fb64000 gxgroup,mt41p-gpon-rxmon
switched_off phone /pcm@1fbd0000 airoha,en7523-pcm &&
	is "phone: registers of the PCM block" "1fbd0000 1000" "$(dt -t x /pcm@1fbd0000 reg)"
if switched_off phone $CSI airoha,en7523-csi-spi $CSI/slic@0 maxlinear,pef31001; then
	is "phone: registers of the line chip's bus" "1fbd1000 1000 1fb00000 1000" "$(dt -t x $CSI reg)"
fi
switched_off phone /dxs-fxs airoha,en75xx-dxs-fxs &&
	is "phone: the converter of this board" IB12 "$(dt /dxs-fxs maxlinear,dcdc-topology)"
# Every label is in /__symbols__ too, with the path of its node. Those of exactly
# these nodes go with them, no other.
for l in $(fdtget -p "$T/rest" /__symbols__ 2>/dev/null); do
	fdtget "$T/rest" /__symbols__ "$l" | grep -qxF -f "$T/paths" && fdtput -d "$T/rest" /__symbols__ "$l"
done
dtc -q -I dtb -O dts -o "$T/rest.dts" "$T/rest" && [ -s "$T/rest.dts" ] || stop "cannot read the rest of the device tree"
# By the words, and by the addresses of the PHY (0x1faf....), the MACs (0x1fb6....)
# and the bus. The hog of pin 16, looked at above, has "pon" in its name.
sed '/^[[:space:]]*pon-tx-disable-hog {$/d; /^[[:space:]]*line-name = "pon-tx-disable";$/d' "$T/rest.dts" \
	> "$T/rest.txt" || stop "cannot read the rest of the device tree"
none "laser: other nodes of the fibre side, its bus or its pins" \
	'pon|laser|bosa|pinctrl|en7571|optic|i2c|pcs@|serdes|hsgmii|npu@|(@|0x)1f(af|b6)[0-9a-f]{4}|(@|0x)1fbf8[0-9a-f]{3}' "$T/rest.txt"
none "NPU: nodes" '(^|[^a-z])npu' "$T/dts"

# WED sends packets of the hardware NAT to the WiFi chip. The image has none of
# it, or exactly these two nodes: the range of the registers is what keeps the
# driver away from the rest of the chip. What is left without them must not
# mention WED.
# wed <node> <registers> <interrupts>
wed() {
	is "WED: $1" airoha,en7523-wed "$(dt "$1" compatible)"
	is "WED: $1, registers" "$2" "$(dt -t x "$1" reg)"
	is "WED: $1, names of the registers" "wed wdma" "$(dt "$1" reg-names)"
	is "WED: $1, interrupts" "$3" "$(dt -t i "$1" interrupts)"
	is "WED: $1, Ethernet" "$(dt $ETH phandle)" "$(dt "$1" airoha,eth)"
	is "WED: $1, nothing else in it" \
		"airoha,eth compatible interrupt-names interrupts reg reg-names" \
		"$({ props "$1" | grep -vxE 'phandle|status'; fdtget -l "$T/dtb" "$1"; } | sort | tr '\n' ' ' | sed 's/ $//')"
}
ETH=/ethernet@1fb50000 WED0=/wed@1fa02000 WED1=/wed@1fa03000
cp "$T/dtb" "$T/nowed.dtb"
if [ -n "$(props $WED0)$(props $WED1)" ]; then
	wed $WED0 "1fa02000 b00 1fa06000 400" "0 67 4 0 69 4 0 70 4 0 71 4"
	wed $WED1 "1fa03000 b00 1fa06400 400" "0 68 4 0 72 4 0 73 4 0 74 4"
	for n in $WED0 $WED1; do
		fdtput -r "$T/nowed.dtb" $n 2>/dev/null
		# the labels, if they lead there
		for l in $(props /__symbols__); do
			[ "$(dt /__symbols__ "$l")" != $n ] || fdtput -d "$T/nowed.dtb" /__symbols__ "$l"
		done
	done
fi
dtc -q -I dtb -O dts -o "$T/nowed.dts" "$T/nowed.dtb"
none "WED: other nodes" '(^|[^a-z])(wed|wdma)' "$T/nowed.dts"

none "phone: other nodes of it" 'pcm|slic|dxs|maxlinear|(@|0x)1fbd[0-9a-f]{4}' "$T/rest.txt"

# Flash: both partitions are read-only for everybody, in every image. Only UBI gets
# past that, and only for the volumes named here (kernel patch 940).
PARTS=$(fdtget -l "$T/dtb" $NAND/partitions 2>/dev/null)
is "flash: partitions" "partition@0 partition@100000" "$(echo $PARTS)"
is "flash: partitions come from the device tree" fixed-partitions "$(dt $NAND/partitions compatible)"
for n in $PARTS; do
	P=$NAND/partitions/$n
	props "$P" | grep -qx read-only && ok "flash: $(dt "$P" label) is read-only" ||
		bad "flash: $(dt "$P" label) can be written"
done
UBI=$NAND/partitions/partition@100000
is "flash: the partition with UBI" ubi "$(dt $UBI label)"
is "flash: the volumes UBI may write" "${WRITABLE:+env1 env2 boot1 rootfs1 rootfs_data}" "$(dt $UBI dttos,ubi-writes)"
is "flash: the volumes without a gap" "env1 env2 boot1 boot2 rootfs1 rootfs2" "$(dt $UBI dttos,ubi-whole)"
# A read-only image has the same UBI: it shows whether its starts are clean before
# one that can write goes on the router.
for w in "a clean start: our own volumes can be written" "NOT CLEAN in %d points: nothing is written until the next start" \
	"is not ours, nothing is written any more" "every write is read back"; do
	grep -aqF "$w" "$T/Image" && ok "flash: the kernel can say \"$w\"" || bad "flash: this UBI is not ours: \"$w\" is not in the kernel"
done
# These work on the chip below the partitions, or let U-Boot's mtdparts win.
props $NAND > "$T/nand"
none "flash: bad block remapping, or a name for mtdparts" 'bmt|bbt|nmbm|^label$' "$T/nand"
if [ -n "$CONFIG" ]; then
	none "flash: kernel options that write below the partitions" \
		'^CONFIG_(MTD_NAND_MTK_BMT|MTD_CMDLINE_PARTS|MTD_PARTITIONED_MASTER)=' "$CONFIG"
	# U-Boot has it, too, and would believe such a map without looking at the blocks
	none "flash: UBI's fastmap" '^CONFIG_MTD_UBI_FASTMAP=' "$CONFIG"
	none "fibre: kernel options" '^CONFIG_[A-Z0-9_]*(XPON|GPON|EN7571|PCS_AIROHA)[A-Z0-9_]*=' "$CONFIG"
else
	echo "NOTE  no kernel .config given: its options are not checked"
fi

unsquashfs -q -n -d "$T/root" "$ROOTFS" >/dev/null 2>&1
[ -x "$T/root/sbin/init" ] && ok "root file system unpacks" || bad "root file system does not unpack"
(cd "$T/root" 2>/dev/null && find . -name '*.ko') > "$T/modules"
[ -s "$T/modules" ] || bad "no kernel modules found"
# An OpenWrt tree from before patches 0018 and 0019 leaves both out without a
# word, until tmp/info/.targetinfo-airoha is deleted before "make defconfig".
for m in airoha_thermal airoha-trng; do
	grep -q "/$m\.ko$" "$T/modules" && ok "module: $m.ko is there" || bad "module: $m.ko is missing"
done
# The generator has not run on the router yet. If it hangs the bus, that must not
# happen at every start: it is loaded by hand.
(cd "$T/root" 2>/dev/null && grep -rlE 'airoha[-_]trng' etc lib/preinit) > "$T/trng"
none "generator: files that load it at the start" . "$T/trng"
[ -x "$T/root/sbin/boot-guard" ] && [ -f "$T/root/lib/preinit/04_boot_guard" ] &&
	ok "return timer: in the root file system" || bad "return timer: missing"
# It ends every start without this file too, but then no image can ever stay, and
# nobody is told where the next start leads.
LIB=$T/root/lib/upgrade/mt41p-bank.sh
sh -n "$LIB" 2>/dev/null || bad "return timer: ${LIB#"$T/root/"} is missing or broken"
for f in $(grep -oE 'mt41p_[a-z_]+' "$T/root/sbin/boot-guard" 2>/dev/null | grep -vx mt41p_start | sort -u); do
	grep -q "^$f() {" "$LIB" 2>/dev/null || bad "return timer: $f is not in ${LIB#"$T/root/"}"
done
none "laser and flash: dangerous modules" \
	'pon|en7571|optic|slic|tcled|mtd-rw|/(phy|spi|qdma[^/]*)\.ko$' "$T/modules"
# WED is switched on by the two files of its service and by nothing else: only the
# service switches it off again after a hang. WiFi starts without its driver.
# The switch for flows to WiFi, ppe_wifi, is part of the kernel. So it could also
# come in with the boot arguments, past the service that switches it off after a
# hang. The kernel takes "-" for "_" in such a name.
SWITCHES='(ppe[-_]wifi|wed[-_]enable)'
(cd "$T/root" 2>/dev/null && {
	find etc -name 'mt41p-wed*' ! -path etc/init.d/mt41p-wed ! -path 'etc/rc.d/*' ! -path etc/mt41p-wed ! -path etc/mt41p-wed-flows
	grep -rsE '^[^#]*(wed[-_]enable|airoha[-_]wed)' etc/modules.conf etc/modules.d etc/modules-boot.d
	grep -rsE --exclude=mt41p-wed '^[^#]*ppe[-_]wifi' etc lib/preinit
}) > "$T/wed"
none "WED: switched on in the image past its service" . "$T/wed"
# "off" after a hang has to outlive an upgrade, else the next image hangs again
for f in etc/mt41p-wed etc/mt41p-wed-flows; do
	[ -e "$T/root/$f" ] || continue
	is "WED: $f" on "$(cat "$T/root/$f")"
	grep -qxF "/$f" "$T/root/lib/upgrade/keep.d/mt41p-wed" 2>/dev/null && ok "WED: an upgrade keeps /$f" ||
		bad "WED: an upgrade forgets /$f"
done
none "WED: switched on in the device tree" "$SWITCHES" "$T/dts"
grep -aoE "$SWITCHES=[^[:cntrl:] ]*" "$T/Image" > "$T/wed"
none "WED: switched on in the kernel's own boot arguments" . "$T/wed"
find "$T/root" -name '*.ko' -exec grep -lazE 'depends=.*airoha[-_]wed' {} + > "$T/wed"
none "WED: modules that need its driver" . "$T/wed"
if find "$T/root" -name '*.ko' -exec grep -qaF mtk_soc_wed_ops {} \; -print | grep -q .; then
	grep -aqF mtk_soc_wed_ops "$T/Image" && ok "WED: WiFi finds its symbol in the kernel" ||
		bad "WED: WiFi needs mtk_soc_wed_ops, which the kernel does not have"
fi
# A full reset of the WiFi chip with the WED attached has stopped the router. Both
# drivers have to know that, and what allows it for a trial is for hands only.
(cd "$T/root" 2>/dev/null && grep -rlaE --exclude='*.ko' 'wed_reset_trial|one full reset with the WED' .) > "$T/wed"
none "WED: files that allow a full reset of the chip" . "$T/wed"
if grep -q '/airoha[-_]wed\.ko$' "$T/modules"; then
	# knows <driver> <a text in it>
	knows() { grep "/${1/-/[-_]}\.ko$" "$T/modules" | (cd "$T/root" && xargs -r grep -laF "$2") | grep -q .; }
	for m in "airoha-wed the WiFi chip is lost" "mt7915e MT7915_CHIP=lost"; do
		knows "${m%% *}" "${m#* }" &&
			ok "WED: ${m%% *}.ko leaves a chip alone that does not answer" ||
			bad "WED: ${m%% *}.ko does not leave a chip alone that does not answer"
	done
	# else the handler of the PCIe port is left alone with the interrupt of such a chip
	for m in "airoha-wed no interrupt line of the PCIe port" "mt7915e no interrupt and no bus mastering"; do
		knows "${m%% *}" "${m#* }" &&
			ok "WED: ${m%% *}.ko switches the interrupt of such a chip off" ||
			bad "WED: ${m%% *}.ko does not switch the interrupt of such a chip off"
	done
	[ -f "$T/root/etc/hotplug.d/pci/50-mt41p-wed" ] && ok "WED: its service hears of a lost chip" ||
		bad "WED: its service does not hear of a lost chip"
	[ -x "$T/root/etc/init.d/mt41p-wed" ] && [ -L "$T/root/etc/rc.d/S09mt41p-wed" ] &&
		ok "WED: its service runs before the WiFi driver" ||
		bad "WED: its service is missing, or runs after the WiFi driver"
fi

none "phone: its modules, which are loaded by hand (tools/phone.sh)" \
	'en75xx|tapi|dxs|mt41p[-_]phone|/pcm[^/]*\.ko$' "$T/modules"
(cd "$T/root" 2>/dev/null && find . -iname 'dxs_*' -o -name 'airoha-voice') > "$T/voice"
none "phone: the maker's firmware" . "$T/voice"

(cd "$T/root" 2>/dev/null && find . -name 'fw_setenv*' -o -name '*xpon*' -o -name 'tcapi*') |
	grep -vx "${WRITABLE:+./usr/sbin/fw_setenv}" > "$T/tools"
none "tools for the environment or the fibre" . "$T/tools"
if [ -n "$WRITABLE" ]; then
	# With another size fw_setenv would replace the environment by built-in values.
	is "environment: where it is" "/dev/ubi0:env1 0x0 0x1f000 0x1f000 /dev/ubi0:env2 0x0 0x1f000 0x1f000" \
		"$(sed 's/#.*//' "$T/root/lib/upgrade/mt41p-fw_env.config" 2>/dev/null | xargs)"
	[ -x "$T/root/usr/sbin/fw_setenv" ] && ok "environment: fw_setenv is there" ||
		echo "NOTE  no fw_setenv: every start is a trial, and sysupgrade refuses"
	# It reads the whole flash for nothing. Its settings do not count: they come
	# back with every backup of the settings.
	(cd "$T/root" && grep -rl sbin/ubihealthd etc lib/preinit usr/libexec 2>/dev/null) > "$T/health"
	none "ubihealthd: scripts that start it" . "$T/health"
	: > "$T/scripts"
	for f in lib/upgrade/platform.sh lib/upgrade/mt41p-bank.sh lib/upgrade/mt41p-whole.uc lib/preinit/75_mt41p_overlay sbin/boot-guard etc/init.d/boot-guard; do
		sed 's/^[[:space:]]*#.*//' "$T/root/$f" >> "$T/scripts" 2>/dev/null || bad "flash: $f is missing"
	done
	none "flash: commands that make, remove or format volumes" \
		'ubi(format|rmvol|mkvol|rsvol|rename|attach|detach)|nand_(do_)?upgrade|flash_erase|nandwrite|(^|[[:space:];&|(])mtd[[:space:]]' "$T/scripts"
	is "flash: the volumes written by sysupgrade" "boot1 rootfs1" \
		"$(grep -o 'mt41p_write "$1" [a-z]* [a-z0-9]*' "$T/scripts" | cut -d' ' -f4 | sort -u | xargs)"
fi

# A release must not say on whose PC it was built, or where on it: built below a home
# folder, the list of packages has the name of that folder. /home/runner is GitHub's.
PLACES='/(home(?!/runner/)|Users)/|/tmp/claude'
places() { # <what> <found>
	if [ -n "$PUBLIC" ] || [ ! -s "$2" ]; then none "$1" . "$2"
	else echo "NOTE  $1: $(wc -l < "$2"). Not for a release"; fi
}
(cd "$T/root" 2>/dev/null && {
	grep -rlaP "$PLACES" .
	find . -type l -printf '%p -> %l\n' | grep -aP -- "-> .*($PLACES)"
	find . -type f -name '*.gz' | while read -r f; do ! gzip -dc "$f" | grep -qaP "$PLACES" || echo "$f"; done
}) > "$T/places"
places "PC: files that name a folder of it" "$T/places"
for f in "$T/Image" "$ITB"; do grep -aoP "($PLACES)[[:graph:]]*" "$f"; done > "$T/places"
places "PC: folders of it in the kernel" "$T/places"
is "PC: who built the kernel, and where" \
	"$(sed -n 's/^CONFIG_KERNEL_BUILD_\(USER\|DOMAIN\)="\(.*\)"$/\2/p' "$HERE/diffconfig" | paste -sd@)" \
	"$(grep -aoE '\([^()@ ]+@[^()@ ]+\) \([a-z0-9_-]+-gcc ' "$T/Image" | sed 's/^(\(.*\)) .*/\1/' | sort -u | xargs)"

# The web UI's pictures show Nokia's letters, its site icon and its router. Here GX
# Group's logo and a picture of this router lie under the same names (device/pictures), and
# maker.json tells the web UI whose they are.
for f in cortex/maker.json cortex/router.webp cortex/brand-logo.svg cortex/logo.svg cortex/favicon.ico resources/cortex/router-sm.webp; do
	f=www/luci-static/$f
	cmp -s "$HERE/files/$f" "$T/root/$f" && ok "pictures: ${f##*/} is ours" || bad "pictures: $f is not ours"
done
# those of the web UI at luci-cortex 7321857, under any name, and the N of the letters
NOKIA='^(b0e8fcac4656dccc|0e0a6016550defcc|4ba30bb0553b1de3|15f7bf776a207413|4bb7a0efe3164f13)'
(cd "$T/root" 2>/dev/null && {
	find . -type f -exec sha256sum {} + | grep -E "$NOKIA"
	grep -rlaF '77.263h11.455v-51.06' www
}) > "$T/nokia"
none "pictures: Nokia's" . "$T/nokia"

# The licence of the WiFi chip's firmware wants its text beside every copy.
LICENCE=usr/share/licenses/mediatek-firmware/LICENSE
cmp -s "$HERE/files/$LICENCE" "$T/root/$LICENCE" && ok "licence: the WiFi firmware's is there" ||
	bad "licence: $LICENCE is missing or changed"

# fstools looks for its magic behind the squashfs, at the next 64 KiB + 0x438
USED=$(od -An -tu8 -j40 -N8 "$ROOTFS" | tr -d ' ')
[ $(( (USED + 65535) / 65536 * 65536 + 0x43a )) -le "$(stat -c %s "$ROOTFS")" ] &&
	ok "spare room behind the squashfs, so the overlay comes up" ||
	bad "no spare room behind the squashfs: no overlay, no network settings"

[ $BAD = 0 ] && echo "All checks passed." || echo "DO NOT FLASH THIS IMAGE."
exit $BAD
