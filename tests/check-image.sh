#!/usr/bin/env bash
# Breaks a good MT41P image in one way at a time and expects
# device/check-image.sh to refuse every copy, for the right reason.
#   tests/check-image.sh <boot.itb> <rootfs.squashfs> <kernel .config> <mkimage>
# OPENWRT_DIR is the tree the image was built in (default ./openwrt).
# The first part is about an image that cannot write the flash, the second about one
# that can. Whichever is given, the other is made from it here.
set -u
[ $# = 4 ] || { sed -n '2,5s/^# //p' "$0" >&2; exit 2; }
TOP=$(realpath "$(dirname "$0")/..")
CHECK=$TOP/device/check-image.sh
OPENWRT_DIR=$(realpath "${OPENWRT_DIR:-$TOP/openwrt}")
FILES=$TOP/device/files
ITB=$(realpath "$1") ROOTFS=$(realpath "$2") CONFIG=$(realpath "$3") MKIMAGE=$(realpath "$4")
W=$(mktemp -d) && trap 'rm -rf "$W"' EXIT && cd "$W" || exit 2
FAILED=0 WRITABLE=
NAME=en7523-sutlej-mt41p LOAD=0x80200000
BOTH='en7523-sutlej { kernel = "kernel-1"; fdt = "fdt-1"; };' SECOND=$BOTH
GPIO=/gpio@1fbf0200 NAND=/spi@1fa10000/nand@0

fdtget -t r "$ITB" /images/kernel-1 data | head -c -1 > good.lzma
fdtget -t r "$ITB" /images/fdt-1 data | head -c -1 > good.dtb
cp good.dtb shipped.dtb
# the volumes that UBI may write, in a device tree: with this it writes none
no_writes() { fdtput -d "$1" $NAND/partitions/partition@100000 dttos,ubi-writes 2>/dev/null; }
if no_writes good.dtb; then
	echo "the image can write the flash: the first part takes that away from it"
	unsquashfs -q -n -d ro "$ROOTFS" >/dev/null 2>&1; rm ro/usr/sbin/fw_setenv || exit 2
	ROOTFS=$W/ro.sq; mksquashfs ro ro.sq -quiet -no-progress >/dev/null 2>&1; rm -rf ro
	truncate -s %64K ro.sq; truncate -s +4096 ro.sq
fi
HOG=$GPIO/$(fdtget -l good.dtb $GPIO)

# fit <kernel.lzma> <dtb>: new.itb
fit() {
	cat > new.its <<-EOF
	/dts-v1/;
	/ { description = "test"; #address-cells = <1>;
	images {
		kernel-1 { data = /incbin/("$1"); type = "kernel"; arch = "arm"; os = "linux";
			compression = "lzma"; load = <$LOAD>; entry = <$LOAD>; };
		fdt-1 { data = /incbin/("$2"); type = "flat_dt"; arch = "arm"; compression = "none"; };
	};
	configurations { default = "$NAME"; $NAME { kernel = "kernel-1"; fdt = "fdt-1"; };
		$SECOND }; };
	EOF
	"$MKIMAGE" -f new.its new.itb >/dev/null
}
# refuse <what is broken> <text the check must print as BAD> [boot] [rootfs] [config]
refuse() {
	local out; out=$("$CHECK" $WRITABLE --release "${3:-new.itb}" "${4:-$ROOTFS}" "${5:-$CONFIG}" 2>&1)
	if [ $? != 0 ] && grep -q "^BAD .*$2" <<<"$out"; then echo "ok    $1"
	else echo "FAIL  $1"; grep -E '^(BAD|All)' <<<"$out"; FAILED=1; fi
}
# tree <what is broken> <expected text> <fdtput arguments>
tree() {
	cp good.dtb t.dtb; fdtput "${@:3:$#-2}" || { echo "FAIL  cannot make: $1"; FAILED=1; return; }
	fit good.lzma t.dtb; refuse "$1" "$2"
}

# without <message> <out>: a kernel that lacks one
xz --format=lzma -dc good.lzma > Image
xz --format=lzma -0 < Image > good.lzma
without() { sed "s/$1/${1//?/x}/" Image | xz --format=lzma -0 > "$2"; }
# pass <what is good> [rootfs]: new.itb
pass() {
	"$CHECK" new.itb "${2:-$ROOTFS}" "$CONFIG" > log 2>&1 && echo "ok    $1" ||
		{ echo "FAIL  $1"; grep '^BAD' log; exit 1; }
}

fit good.lzma good.dtb
pass "the good image passes"

# without WED, and with its two nodes. The rest goes on with the nodes.
WED0=/wed@1fa02000 WED1=/wed@1fa03000
cp good.dtb none.dtb
for n in $WED0 $WED1; do fdtput -r none.dtb $n 2>/dev/null; done
for l in wed0 wed1; do fdtput -d none.dtb /__symbols__ $l 2>/dev/null; done
fit good.lzma none.dtb; pass "the good image without WED passes"
# wednode <node> <status> <registers> <interrupts>, in hexadecimal
wednode() {
	fdtput -c good.dtb "$1"
	fdtput -t s good.dtb "$1" compatible airoha,en7523-wed
	fdtput -t x good.dtb "$1" reg $3
	fdtput -t s good.dtb "$1" reg-names wed wdma
	fdtput -t x good.dtb "$1" interrupts $4
	fdtput -t s good.dtb "$1" interrupt-names wed wdma-port0 wdma-port1 wdma-woe
	fdtput -t x good.dtb "$1" airoha,eth "$(fdtget -t x good.dtb /ethernet@1fb50000 phandle)"
	fdtput -t s good.dtb "$1" status "$2"
}
cp none.dtb good.dtb
wednode $WED0 disabled "1fa02000 b00 1fa06000 400" "0 43 4 0 45 4 0 46 4 0 47 4"
wednode $WED1 okay "1fa03000 b00 1fa06400 400" "0 44 4 0 48 4 0 49 4 0 4a 4"
fdtput -t s good.dtb /__symbols__ wed0 $WED0
fdtput -t s good.dtb /__symbols__ wed1 $WED1
fit good.lzma good.dtb; pass "the good image with WED passes"

NAME=config-1; fit good.lzma good.dtb; refuse "FIT config with another name" "no FIT config"; NAME=en7523-sutlej-mt41p
LOAD=0x80208000; fit good.lzma good.dtb; refuse "another load address" "load address"; LOAD=0x80200000
xz --format=lzma -dc good.lzma | tail -c +32769 | xz --format=lzma -0 > bare.lzma; fit bare.lzma good.dtb
refuse "kernel without the guard" "boot guard: missing"
head -c 3000000 /dev/zero | xz --format=lzma > zero.lzma; fit zero.lzma good.dtb
refuse "kernel without the GPIO driver" "no GPIO driver"
refuse "kernel without the driver for the crash log" "crash log: the kernel has no driver"
{ xz --format=lzma -dc good.lzma; head -c 16777216 /dev/zero; } | xz --format=lzma -0 > big.lzma; fit big.lzma good.dtb
refuse "kernel over 16 MiB" "U-Boot takes"
for w in "a clean start: our own volumes" "NOT CLEAN in %d points" "is not ours, nothing is written" "every write is read back"; do
	without "$w" other.lzma; fit other.lzma good.dtb; refuse "a kernel without \"$w\"" "this UBI is not ours"
done
head -c 100000 good.lzma > cut.lzma; fit cut.lzma good.dtb; refuse "cut off kernel" "does not unpack"

{ xz --format=lzma -dc good.lzma; printf '\0console=ttyS0 airoha_eth.ppe_wifi=1\0'; } | xz --format=lzma -0 > args.lzma; fit args.lzma good.dtb
refuse "a kernel with a boot argument for flows to WiFi" "kernel's own boot arguments"

{ xz --format=lzma -dc good.lzma; printf '\0/home/someone/linux/init/main.c\0'; } | xz --format=lzma -0 > home.lzma; fit home.lzma good.dtb
refuse "a kernel with a folder of the PC" "PC: folders of it in the kernel"
sed 's/(builder@dttos) (/(somebody@mypc) (/' Image | xz --format=lzma -0 > who.lzma; fit who.lzma good.dtb
refuse "a kernel that names the PC" "PC: who built the kernel, and where: 'somebody@mypc'"

tree "another board" "board" t.dtb / compatible -t s nokia,g-2425g
tree "hog drives low" "drives high" -t s t.dtb "$HOG" output-low ""
tree "hog active low, as in stock" "active high" -t i t.dtb "$HOG" gpios 16 1
tree "hog on another pin" "active high" -t i t.dtb "$HOG" gpios 17 0
tree "hog disabled" "hog is on" -t s t.dtb "$HOG" status disabled
tree "no hog" "wanted one hog" -r t.dtb "$HOG"
tree "GPIO controller off" "it is on" -t s t.dtb $GPIO status disabled
tree "GPIO controller without a driver" "GPIO controller" -t s t.dtb $GPIO compatible airoha,none
tree "no watchdog" "watchdog: driver" -r t.dtb /watchdog@1fbf0100
tree "watchdog disabled" "watchdog: it is on" -t s t.dtb /watchdog@1fbf0100 status disabled
tree "more reserved areas than U-Boot takes" "too many for U-Boot" -c t.dtb /reserved-memory/a /reserved-memory/b
RAM=/reserved-memory/ramoops@8ff80000
tree "no crash log" "crash log: driver" -r t.dtb $RAM
tree "crash log off" "crash log: it is on" -t s t.dtb $RAM status disabled
tree "crash log in another place" "crash log: where" -t x t.dtb $RAM reg 8ff00000 80000
tree "crash log without the console" "crash log: room" -d t.dtb $RAM console-size
PH=$(fdtget -t i good.dtb $GPIO phandle)
tree "a second user of pin 16" "other users" -t i t.dtb /leds x-gpios "$PH" 16 1
tree "a second user, second in a list" "other users" -t i t.dtb /leds x-gpios "$PH" 4 0 "$PH" 16 1
tree "a fibre node" "fibre side" -c t.dtb /xpon@1fb64000
tree "a pin control node" "fibre side" -c t.dtb /system-controller@1fa20000/pinctrl
tree "another I2C node" "fibre side" -c t.dtb /i2c@1fbf8100
tree "an NPU node" "NPU: nodes" -c t.dtb /npu@1e900000
tree "an NPU under another name" "NPU: nodes" -t s t.dtb /chosen compatible airoha,en7581-npu
tree "memory for an NPU" "NPU: nodes" -c t.dtb /reserved-memory/npu_binary@84000000
tree "a third WED node" "WED: other nodes" -c t.dtb /wed@1fa04000
tree "a WED under another name" "WED: other nodes" -t s t.dtb /chosen compatible airoha,en7523-wed
tree "a WED node in another place" "WED: other nodes" -c t.dtb /chosen/wed@1fa02000
tree "a label that leads elsewhere" "WED: other nodes" -t s t.dtb /__symbols__ wed0 /chosen
tree "one WED node only" "WED: $WED0:" -r t.dtb $WED0
tree "WED with another driver" "WED: $WED1:" -t s t.dtb $WED1 compatible mediatek,mt7622-wed
tree "WED with a second driver" "WED: $WED1:" -t s t.dtb $WED1 compatible airoha,en7523-wed syscon
tree "WED range one page long" "WED: $WED1, registers" -t x t.dtb $WED1 reg 1fa03000 1000 1fa06400 400
tree "WED range over both WDMAs" "WED: $WED0, registers" -t x t.dtb $WED0 reg 1fa02000 b00 1fa06000 800
tree "WED at the GPIO pins" "WED: $WED1, registers" -t x t.dtb $WED1 reg 1fbf0000 b00 1fa06400 400
tree "WED with a third range" "WED: $WED1, registers" -t x t.dtb $WED1 reg 1fa03000 b00 1fa06400 400 1fbf0200 4
tree "WED ranges the wrong way round" "WED: $WED1, names" -t s t.dtb $WED1 reg-names wdma wed
tree "WED with another interrupt" "WED: $WED1, interrupts" -t x t.dtb $WED1 interrupts 0 44 4
tree "WED leads to something else" "WED: $WED1, Ethernet" -t x t.dtb $WED1 airoha,eth 1
tree "WED with a pin" "WED: $WED1, nothing else" -t x t.dtb $WED1 reset-gpios 1 2 3
tree "WED with a node inside" "WED: $WED1, nothing else" -c t.dtb $WED1/x
ARGS=$(fdtget good.dtb /chosen bootargs 2>/dev/null)
for a in airoha_eth.ppe_wifi=1 airoha-eth.ppe-wifi airoha_eth.ppe_wifi=Y mt7915e.wed_enable=1; do
	tree "$a in the boot arguments" "switched on in the device tree" -t s t.dtb /chosen bootargs "$ARGS $a"
done
tree "flows to WiFi in another place of the tree" "switched on in the device tree" \
	-t s t.dtb /chosen bootargs-override "airoha_eth.ppe_wifi=1"
tree "a second node with the hog's name" "fibre side" -p -t s t.dtb /pon-tx-disable-hog compatible airoha,en7523-pon
# The receiver's nodes of patch 0020 and the phone's of patch 0040: switched off
# they are fine, else not. The real patches, compiled as OpenWrt does it
# (Image/BuildDTB): -@ keeps the labels.
KERNEL_DIR=$(ls -d "$OPENWRT_DIR"/build_dir/target-arm*/linux-airoha_en7523/linux-6.*) &&
	[ -d "$OPENWRT_DIR/target/linux/airoha/dts" ] || { echo "FAIL  no built OpenWrt tree in $OPENWRT_DIR"; exit 1; }
cp -r "$OPENWRT_DIR/target/linux/airoha/dts" dts
DTS=dts/en7523-gxgroup-mt41p.dts
compile() {
	cpp -nostdinc -x assembler-with-cpp -Idts -I"$KERNEL_DIR/include" -I"$KERNEL_DIR/scripts/dtc/include-prefixes" \
		-undef -D__DTS__ $DTS | "$KERNEL_DIR/scripts/dtc/dtc" -q -O dtb -idts -@ -o "$1" -
}
compile same.dtb
cmp -s same.dtb shipped.dtb && echo "ok    the image's device tree is made this way" ||
	{ echo "FAIL  the device tree of $OPENWRT_DIR is not the image's"; FAILED=1; }
grep -q gpon-rxmon@ $DTS || patch -s -p5 -d dts < "$(ls "$TOP"/device/openwrt-patches/0020-*.patch)" || exit 1
grep -q phone.dtsi $DTS || patch -s -p5 -d dts < "$(ls "$TOP"/device/openwrt-patches/0040-*.patch)" || exit 1
cp good.dtb image.dtb
compile good.dtb || exit 1
no_writes good.dtb
[ "$(fdtget good.dtb /__symbols__ bosa)" = /i2c@1fbf8000/optical-frontend@70 ] ||
	{ echo "FAIL  the labels are not in the tree with patch 0020"; FAILED=1; }
[ "$(fdtget good.dtb /__symbols__ phone_chip)" = /spi@1fbd1000/slic@0 ] ||
	{ echo "FAIL  the labels are not in the tree with patch 0040"; FAILED=1; }
fit good.lzma good.dtb
"$CHECK" new.itb "$ROOTFS" "$CONFIG" >out 2>&1 && echo "ok    patches 0020 and 0040, everything switched off, pass" ||
	{ echo "FAIL  patch 0020 or 0040 is refused"; grep ^BAD out; FAILED=1; }
for p in /sif-clock /i2c@1fbf8000 /pon-phy@1faf0000 /gpon-rxmon@1fb64000 /pcm@1fbd0000 /spi@1fbd1000 /dxs-fxs; do
	tree "$p is on" "$p is switched off" -t s t.dtb $p status okay
	tree "$p without a status" "$p is switched off" -d t.dtb $p status
	tree "$p for another driver" ": $p:" -t s t.dtb $p compatible airoha,other
	tree "$p with pins" "pins of $p" -t i t.dtb $p pinctrl-0 1
done
tree "the PHY with the laser's pin" "pins of /pon-phy" -t i t.dtb /pon-phy@1faf0000 tx-disable-gpios 1 2 3
tree "a second chip on the bus" "below /i2c" -c t.dtb /i2c@1fbf8000/laser@51
BOSA=/i2c@1fbf8000/optical-frontend@70
tree "the optics chip for another driver" "receiver: $BOSA:" -t s t.dtb $BOSA compatible airoha,en7571-laser
tree "a node below the optics chip" "below $BOSA" -c t.dtb $BOSA/laser
tree "an optics chip in another place" "below /pon-phy" -c t.dtb /pon-phy@1faf0000/optical-frontend@70
tree "a pin at the optics chip" "pins of /i2c" -t i t.dtb /i2c@1fbf8000/optical-frontend@70 tx-disable-gpios 1 2 3
tree "another fibre node beside them" "fibre side" -c t.dtb /xpon@1fb64000
tree "another PON PHY" "fibre side" -p -t s t.dtb /pon-phy@1faf1000 compatible airoha,en7581-pon-phy
tree "a PON node" "fibre side" -p -t s t.dtb /pon@1fb60000 compatible airoha,en7523-pon
tree "a second node at the PHY" "fibre side" -p -t s t.dtb /phy@1faf0000 compatible airoha,en7523-phy
tree "the PHY's registers under another name" "fibre side" -p -t x t.dtb /other reg 1faf2000 100
tree "the MAC's registers under another name" "fibre side" -p -t x t.dtb /other reg 1fb66000 1000
tree "a laser" "fibre side" -p -t s t.dtb /tx compatible airoha,en7523-laser
tree "a laser's label" "fibre side" -t s t.dtb /__symbols__ laser_cal /tx
tree "optics on another bus" "fibre side" -p -t s t.dtb /bosa@70 compatible semtech,gn25l95
tree "a label of another node on the bus" "fibre side" -t s t.dtb /__symbols__ laser /i2c@1fbf8000/laser@51
tree "a label with one of the paths and more" "fibre side" -t s t.dtb /__symbols__ bosa /i2c@1fbf8000/optical-frontend@70/x
tree "a label with two paths" "fibre side" -t s t.dtb /__symbols__ bosa /i2c@1fbf8000 /sif-clock
tree "a label of the pins" "fibre side" -t s t.dtb /__symbols__ pon_pins /pinctrl@1fa20214/pon
# The driver of the bus sets the pin groups itself, by its name. "isi" and a second
# chip are other ways through the same registers, and pcm2 holds GPIO 16.
tree "a second line chip" "below /spi@1fbd1000" -c t.dtb /spi@1fbd1000/slic@1
tree "another line chip" "phone: /spi@1fbd1000/slic@0" -t s t.dtb /spi@1fbd1000/slic@0 compatible silabs,si32192
tree "the line chip with a reset pin" "pins of /spi@1fbd1000" -t i t.dtb /spi@1fbd1000/slic@0 reset-gpios 1 2 3
tree "the bus reaches the pins as raw registers" "line chip's bus" -t x t.dtb /spi@1fbd1000 reg 1fbd1000 1000 1fa20000 1000
tree "the PCM block somewhere else" "registers of the PCM block" -t x t.dtb /pcm@1fbd0000 reg 1fbf0000 1000
tree "the Nokia's converter" "converter of this board" -t s t.dtb /dxs-fxs maxlinear,dcdc-topology IBB12
tree "a second PCM block" "phone: other nodes" -p -t s t.dtb /pcm@1fbd2000 compatible airoha,en7523-pcm
tree "the PCM block under another name" "phone: other nodes" -p -t x t.dtb /other reg 1fbd0000 100
tree "the pins of the PCM block" "phone: other nodes\|fibre side" -p -t s t.dtb /pinctrl/pcm2 groups pcm2
cp image.dtb good.dtb
P=$NAND/partitions/partition
tree "ubi can be written" "ubi can be written" -d t.dtb $P@100000 read-only
tree "u-boot can be written" "u-boot can be written" -d t.dtb $P@0 read-only
tree "UBI may write a volume" "volumes UBI may write" -t s t.dtb $P@100000 dttos,ubi-writes boot1
tree "UBI does not know the volumes without a gap" "volumes without a gap" -d t.dtb $P@100000 dttos,ubi-whole
tree "bad block remapping" "remapping" -t s t.dtb $NAND mediatek,bmt-v2 ""
tree "a name that lets mtdparts win" "remapping" -t s t.dtb $NAND label spi_nand

fit good.lzma good.dtb
{ cat "$CONFIG"; echo CONFIG_MTD_CMDLINE_PARTS=y; } > c; refuse "partitions from the command line" "write below" new.itb "$ROOTFS" c
{ cat "$CONFIG"; echo CONFIG_MTD_UBI_FASTMAP=y; } > c; refuse "a kernel with UBI's fastmap" "UBI's fastmap" new.itb "$ROOTFS" c
{ cat "$CONFIG"; echo CONFIG_PCS_AIROHA_AN7581=y; } > c; refuse "a fibre driver in the kernel" "fibre: kernel options" new.itb "$ROOTFS" c
unsquashfs -q -n -d root "$ROOTFS" >/dev/null 2>&1
pack() { rm -f r.sq; mksquashfs root r.sq -quiet -no-progress >/dev/null 2>&1; truncate -s %64K r.sq; truncate -s +4096 r.sq; }
# files <what> <expected> <path> [content]
files() {
	rm -f kept; [ ! -e "root/$3" ] || mv "root/$3" kept
	mkdir -p "root/$(dirname "$3")"; printf '%b\n' "${4:-x}" > "root/$3"
	pack; refuse "$1" "$2" new.itb r.sq; rm "root/$3"; [ ! -e kept ] || mv kept "root/$3"
}
for m in phy spi mtd-rw xpon tcledctrl_stub; do files "module $m.ko" "dangerous modules" lib/modules/6.18.68/$m.ko; done
for m in en75xx-pcm en75xx-isi-spi en75xx-lec en75xx-voice en75xx-slic-dxs drv_tapi_dxs mt41p-phone pcm1; do
	files "module $m.ko" "phone: its modules" lib/modules/6.18.71/$m.ko
done
files "the maker's firmware of the line chip" "phone: the maker's firmware" lib/firmware/airoha-voice/DXS_FW.bin
rmdir root/lib/firmware/airoha-voice
files "fw_setenv" "tools for the environment" usr/sbin/fw_setenv
# A release: nothing of the PC in it, and no picture of Nokia's
for d in /home/someone /Users/someone /tmp/claude-1; do
	files "a folder of the PC: $d" "PC: files" lib/apk/db/x "o:$d/parent/packages/easycwmp"
done
echo /home/someone/x | gzip > root/etc/x.gz; pack; refuse "a folder of the PC in a packed file" "PC: files" new.itb r.sq; rm root/etc/x.gz
ln -s /home/someone/x root/etc/x; pack; refuse "a link to a folder of the PC" "PC: files" new.itb r.sq; rm root/etc/x
# places <what> <expected line> <folder> [--release]: these pass
places() {
	echo "o:$3/parent/packages/easycwmp" > root/lib/apk/db/x; pack; rm root/lib/apk/db/x
	"$CHECK" ${4:-} new.itb r.sq "$CONFIG" > out 2>&1 && grep -q "^$2" out && echo "ok    $1" ||
		{ echo "FAIL  $1"; grep -E '^BAD|PC: files' out; FAILED=1; }
}
# an image that was built below a home folder names it in the list of packages
sed -i -E 's,/(home|Users)/[^/]+/,/src/,g' root/lib/apk/db/installed
places "a folder of GitHub's in a release" "ok    PC: files" /home/runner/work --release
places "a folder of the PC in an image of one's own: only a note" "NOTE  PC: files" /home/someone
WEB=www/luci-static
files "another cortex/maker.json" "pictures: $WEB/cortex/maker.json is not ours" $WEB/cortex/maker.json '{ "maker": "Nokia", "photo": "G-2425G" }'
for f in cortex/router.webp cortex/brand-logo.svg cortex/logo.svg cortex/favicon.ico resources/cortex/router-sm.webp; do
	files "another $f" "pictures: $WEB/$f is not ours" $WEB/$f
	theirs=$(find "$OPENWRT_DIR/feeds/cortex/packages" -path "*/luci-static/$f")
	cp "$theirs" root/$WEB/other; pack; refuse "Nokia's $f under another name" "pictures: Nokia's" new.itb r.sq; rm root/$WEB/other
done
files "Nokia's letters in another file" "pictures: Nokia's" $WEB/x.svg '<path d="M0 0v77.263h11.455v-51.06L70.98 79.686V63.667z"/>'
F=usr/share/licenses/mediatek-firmware/LICENSE
files "another licence of the WiFi firmware" "licence: $F" $F
mv root/$F kept; pack; refuse "no licence of the WiFi firmware" "licence: $F" new.itb r.sq; mv kept root/$F
for m in airoha_thermal airoha-trng; do
	f=$(find root/lib/modules -name $m.ko); mv "$f" mod.ko; files "no $m.ko" "module: $m.ko is missing" x; mv mod.ko "$f"
done
files "the generator in the list of modules" "generator: files" etc/modules.d/random-airoha airoha-trng
files "the generator in the list for the early start" "generator: files" etc/modules-boot.d/random-airoha airoha-trng
files "a script that loads the generator" "generator: files" etc/uci-defaults/x "modprobe airoha_trng"
mkdir -p root/lib/upgrade/keep.d; cp "$FILES/lib/upgrade/keep.d/mt41p-wed" root/lib/upgrade/keep.d/
for f in mt41p-wed mt41p-wed-flows; do cp "$FILES/etc/$f" root/etc/; done
pack; pass "WED switched on by its own two files passes" r.sq
for f in "" -flows; do files "a WED switch with something else in it: mt41p-wed$f" "WED: etc/mt41p-wed$f" etc/mt41p-wed$f maybe; done
files "a third WED file" "switched on in the image" etc/mt41p-wed.running x
files "an upgrade that forgets the WED switches" "an upgrade forgets /etc/mt41p-wed-flows" lib/upgrade/keep.d/mt41p-wed /etc/mt41p-wed
files "WED switched on in modules.conf" "switched on in the image" etc/modules.conf '# x\noptions mt7915e wed_enable=1'
files "WED switched on in modules.d" "switched on in the image" etc/modules.d/mt7915e 'mt7915e wed_enable=Y'
files "the WED driver loads by itself" "switched on in the image" etc/modules.d/50-wed airoha-wed
files "flows to WiFi switched on at the start" "switched on in the image" etc/rc.local \
	'echo Y >/sys/module/airoha_eth/parameters/ppe_wifi'
files "a restart by itself switched on in the image" "switched on in the image" etc/mt41p-wed-restart on
files "a script that allows a full reset with the WED" "allow a full reset" etc/rc.local \
	'echo "one full reset with the WED attached, the router may stop" >/sys/kernel/debug/x'
files "a script that knows the file for it" "allow a full reset" sbin/x 'cat x >"$D/wed_reset_trial"'
files "flows to WiFi switched on in modules.conf" "switched on in the image" etc/modules.conf 'options airoha_eth ppe_wifi=1'
files "WiFi that needs the WED driver" "need its driver" lib/modules/x/mt7915e.ko 'x\0depends=mt76,airoha_wed\0y'
fit zero.lzma good.dtb
files "a kernel without the symbol that WiFi needs" "mtk_soc_wed_ops" lib/modules/x/y.ko mtk_soc_wed_ops
fit good.lzma good.dtb
# the driver, its service at another place in the start, and a comment
FILES=$(dirname "$CHECK")/files
find root/lib/modules \( -name mt7915e.ko -o -name airoha-wed.ko \) -exec rm {} +
mkdir -p root/lib/modules/x root/etc/hotplug.d/pci
A="the WiFi chip is lost" A2="no interrupt line of the PCIe port"
M=MT7915_CHIP=lost M2="no interrupt and no bus mastering"
echo "$A $A2" > root/lib/modules/x/airoha-wed.ko
echo "$M $M2" > root/lib/modules/x/mt7915e.ko
cp "$FILES/etc/init.d/mt41p-wed" root/etc/init.d/
cp "$FILES/etc/hotplug.d/pci/50-mt41p-wed" root/etc/hotplug.d/pci/
echo '# options mt7915e wed_enable=1' >> root/etc/modules.conf
rm -f root/etc/rc.d/S*mt41p-wed
pack; refuse "a WED driver whose service does not start" "WED: its service" new.itb r.sq
ln -s ../init.d/mt41p-wed root/etc/rc.d/S19mt41p-wed
pack; refuse "a WED service after the WiFi driver" "WED: its service" new.itb r.sq
mv root/etc/rc.d/S19mt41p-wed root/etc/rc.d/S09mt41p-wed
pack; pass "a WED driver that is switched off passes" r.sq
files "a WED driver from before the lost chip" "airoha-wed.ko does not leave" lib/modules/x/airoha-wed.ko "$A2"
files "a WiFi driver from before the lost chip" "mt7915e.ko does not leave" lib/modules/x/mt7915e.ko "$M2"
files "a WED driver that leaves the line of the port on" "airoha-wed.ko does not switch" lib/modules/x/airoha-wed.ko "$A"
files "a WiFi driver that leaves the interrupt on" "mt7915e.ko does not switch" lib/modules/x/mt7915e.ko "$M"
mv root/etc/hotplug.d/pci/50-mt41p-wed event
pack; refuse "nobody hears of a lost chip" "does not hear" new.itb r.sq
mv event root/etc/hotplug.d/pci/50-mt41p-wed
mv root/sbin/boot-guard guard; files "no return timer" "return timer: missing" x; mv guard root/sbin/boot-guard
# boot-guard needs it in an image that only reads the flash, too
LIB=root/lib/upgrade/mt41p-bank.sh
# not "kept": files() removes that one
mv $LIB lib.sh; files "no mt41p-bank.sh" "mt41p-bank.sh is missing" x
echo 'mt41p_next() {' > $LIB; files "a broken mt41p-bank.sh" "mt41p-bank.sh is missing or broken" x
sed '/^mt41p_next() {/,$d' lib.sh > $LIB
[ -s $LIB ] || { echo "FAIL  the cut off mt41p-bank.sh is empty"; exit 1; }
files "a cut off mt41p-bank.sh" "mt41p_next is not in" x; mv lib.sh $LIB
USED=$(od -An -tu8 -j40 -N8 "$ROOTFS" | tr -d ' '); head -c "$USED" "$ROOTFS" > short.sq; truncate -s %64K short.sq
refuse "no room behind the squashfs" "no spare room" new.itb short.sq

# --- an image that may write the flash -------------------------------------------
WRITABLE=--writable
cp good.dtb rw.dtb; fdtput -t s rw.dtb $P@100000 dttos,ubi-writes env1 env2 boot1 rootfs1 rootfs_data; mv good.dtb ro.dtb; cp rw.dtb good.dtb
cp -r "$FILES/." root/; rm -f root/usr/sbin/fw_setenv
printf '#!/bin/sh\n' > root/usr/sbin/fw_setenv; chmod 755 root/usr/sbin/fw_setenv
squash() { rm -f "$1"; mksquashfs root "$1" -quiet -no-progress >/dev/null 2>&1; truncate -s %64K "$1"; truncate -s +4096 "$1"; }
squash rw.sq; fit good.lzma rw.dtb
"$CHECK" --writable new.itb rw.sq "$CONFIG" > out 2>&1 && echo "ok    the good writable image passes" ||
	{ echo "FAIL  the good writable image is refused"; grep ^BAD out; exit 1; }
WRITABLE=; refuse "a writable image without --writable" "volumes UBI may write" new.itb rw.sq
refuse "and for its fw_setenv" "tools for the environment" new.itb rw.sq; WRITABLE=--writable
SECOND=; fit good.lzma rw.dtb; refuse "no second FIT config" "en7523-sutlej: missing" new.itb rw.sq
SECOND='en7523-sutlej { kernel = "kernel-1"; };'; fit good.lzma rw.dtb; refuse "a second FIT config without its device tree" "en7523-sutlej: missing" new.itb rw.sq
SECOND=$BOTH; fit good.lzma ro.dtb; refuse "a flash that is read-only after all" "volumes UBI may write" new.itb rw.sq
tree "UBI may write bank 2" "volumes UBI may write" -t s t.dtb $P@100000 dttos,ubi-writes env1 env2 boot1 rootfs1 rootfs_data boot2
tree "ubi can be written by everybody" "ubi can be written" -d t.dtb $P@100000 read-only
cp rw.dtb t.dtb; fdtput -d t.dtb $P@0 read-only; fit good.lzma t.dtb; refuse "u-boot can be written" "u-boot can be written" new.itb rw.sq
fit good.lzma rw.dtb
# spoil <what> <expected> <file> <sed command>
spoil() {
	cp -p "root/$3" kept; sed -i "$4" "root/$3"; squash r.sq; refuse "$1" "$2" new.itb r.sq; mv kept "root/$3"
}
spoil "another size of the environment" "environment: where" lib/upgrade/mt41p-fw_env.config 's/0x1f000/0x20000/'
spoil "ubihealthd on" "ubihealthd" etc/init.d/ubihealthd '$a PROG=/usr/sbin/ubihealthd'
spoil "a script that makes a volume" "make, remove or format" lib/upgrade/platform.sh '$a ubimkvol /dev/ubi0 -N x'
spoil "a script that writes past UBI" "make, remove or format" sbin/boot-guard '$a mtd write x ubi'
spoil "OpenWrt's own NAND upgrade" "make, remove or format" lib/upgrade/platform.sh '$a nand_do_upgrade "$1"'
spoil "a script that writes bank 2" "volumes written" lib/upgrade/platform.sh 's/root rootfs1/root rootfs2/'
# lose <file> <expected>
lose() {
	local f=$1
	mv "root/$f" kept; squash r.sq; refuse "no $f" "$2" new.itb r.sq; mv kept "root/$f"
}
lose lib/upgrade/platform.sh "platform.sh is missing"
lose lib/preinit/75_mt41p_overlay "75_mt41p_overlay is missing"
lose lib/upgrade/mt41p-whole.uc "mt41p-whole.uc is missing"
mv root/usr/sbin/fw_setenv kept; squash r.sq; mv kept root/usr/sbin/fw_setenv
"$CHECK" --writable new.itb r.sq "$CONFIG" 2>&1 | grep -q "NOTE  no fw_setenv" && echo "ok    without fw_setenv: only a note" ||
	{ echo "FAIL  without fw_setenv"; FAILED=1; }
lose lib/upgrade/mt41p-fw_env.config "environment: where"
files "module mtd-rw.ko there" "dangerous modules" lib/modules/6.18.68/mtd-rw.ko

[ $FAILED = 0 ] && echo "The check refused every broken image." || echo "SOME BROKEN IMAGES PASSED."
exit $FAILED
