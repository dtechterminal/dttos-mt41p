#!/bin/sh
# Looks into the built test modules for the phone socket: will they load, do they
# reach for a pin, are they for this board's converter, and does the driver say whether
# the line is off.
#   tests/phone-modules.sh <dir with the .ko files> <Module.symvers> <nm>
# What the transport writes is checked by tests/phone-stock.py --ours.
set -u
[ $# = 3 ] || { sed -n '2,6s/^# //p' "$0" >&2; exit 2; }
dir=$1 symvers=$2 nm=$3 bad=0
no() { echo "FAIL $*"; bad=1; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

want="drv_tapi_dxs en75xx-isi-spi en75xx-lec en75xx-pcm en75xx-slic-dxs en75xx-voice mt41p-phone"
have=$(cd "$dir" && for f in *.ko; do echo "${f%.ko}"; done | sort | tr '\n' ' ')
[ "$have" = "$(echo "$want" | tr ' ' '\n' | sort | tr '\n' ' ')" ] || no "modules: $have"

awk '{print $2}' "$symvers" | sort -u > "$tmp/known"
for m in $want; do "$nm" "$dir/$m.ko" 2>/dev/null | sed -n 's/.* __ksymtab_//p'; done | sort -u >> "$tmp/known"
sort -u -o "$tmp/known" "$tmp/known"
for m in $want; do
	ko=$dir/$m.ko
	[ -f "$ko" ] || { no "$m.ko is missing"; continue; }
	"$nm" "$ko" > "$tmp/sym"
	missing=$(sed -n 's/^ *U //p' "$tmp/sym" | sort -u | comm -23 - "$tmp/known")
	[ -z "$missing" ] || no "$m needs what nothing has: $missing"
	# Who may touch a pin at all: the chip's driver, its reset pin, which this
	# board's device tree does not give it.
	pins=$(sed -n 's/^ *U \(.*gpio.*\|.*pinctrl.*\)$/\1/p' "$tmp/sym" | tr '\n' ' ')
	case $m in
	drv_tapi_dxs) want_pins="devm_gpiod_get_optional gpiod_set_value_cansleep " ;;
	*) want_pins= ;;
	esac
	[ "$pins" = "$want_pins" ] || no "$m uses pins: $pins"
	grep -aq 'license=.*GPL' "$ko" || no "$m has no licence"
done
# the converter it was built for: it keeps its configure line
grep -aqF "'--enable-dcdc-hw=IB12'" "$dir/drv_tapi_dxs.ko" || no "drv_tapi_dxs.ko is for another converter than IB12"
# phone.sh believes only these two sentences when it is about the voltage on the socket
for say in 'off, the chip has confirmed it' 'THERE MAY BE VOLTAGE ON IT'; do
	grep -aqF "DXS line: $say" "$dir/en75xx-slic-dxs.ko" || no "en75xx-slic-dxs.ko cannot say 'DXS line: $say' (needs en75xx-voip r11)"
done
[ ! -d "$dir/firmware" ] || [ "$(cd "$dir/firmware" && find . -type f | sort | tr '\n' ' ')" = \
	"./airoha-voice/DXS_BBD_IB12.bin ./airoha-voice/DXS_FW.bin " ] || no "firmware files: $(find "$dir/firmware" -type f)"
[ $bad = 0 ] && echo "phone modules: every symbol is there, no module has a pin"
exit $bad
