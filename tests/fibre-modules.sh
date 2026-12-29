#!/bin/sh
# Looks into the built fibre test modules: is there code for the transmitter,
# and will they load.
#   tests/fibre-modules.sh <dir with the .ko files> <Module.symvers> <nm>
# What they write to the chip is checked on the source, by the parent's
# packages/g2425g-gpon/tests and packages/g2425g-optics-en7571/tests.
set -u
[ $# = 3 ] || { sed -n '2,6s/^# //p' "$0" >&2; exit 2; }
dir=$1 symvers=$2 nm=$3 bad=0
no() { echo "FAIL $*"; bad=1; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

want="en7571 gpon-rxmon i2c-en7528-sif mt41p-fibre optical_frontend phy-airoha-xpon phy-airoha-xpon-en7523"
have=$(cd "$dir" && for f in *.ko; do echo "${f%.ko}"; done | sort | tr '\n' ' ')
[ "$have" = "$(echo "$want" | tr ' ' '\n' | sort | tr '\n' ' ')" ] || no "modules: $have"

# everything the modules need comes from the kernel or from one of them
awk '{print $2}' "$symvers" | sort -u > "$tmp/known"
for m in $want; do "$nm" "$dir/$m.ko" 2>/dev/null | sed -n 's/.* __ksymtab_//p'; done | sort -u >> "$tmp/known"
sort -u -o "$tmp/known" "$tmp/known"

for m in $want; do
	ko=$dir/$m.ko
	[ -f "$ko" ] || { no "$m.ko is missing"; continue; }
	"$nm" "$ko" > "$tmp/sym"
	missing=$(sed -n 's/^ *U //p' "$tmp/sym" | sort -u | comm -23 - "$tmp/known")
	[ -z "$missing" ] || no "$m needs what nothing has: $missing"
	# Every name that has to do with sending. These are what the receive-only
	# sources have: they read a state, or refuse (the parent's tests call them).
	case $m in
	en7571) ok="en7571_laser_read en7571_tx_enable en7571_tx_rearm" ;;
	gpon-rxmon) ok="airoha_xpon_phy_get_gpon_tx_counters rxmon_txdis_asserted" ;;
	optical_frontend) ok="dev_attr_tx_enabled dev_attr_tx_fault optical_frontend_tx_enable
		optical_frontend_tx_rearm optical_frontend_tx_timing_calibrate tx_enabled_show tx_fault_show" ;;
	phy-airoha-xpon) ok="airoha_xpon_phy_get_gpon_tx_counters airoha_xpon_phy_set_gpon_extended_preamble
		airoha_xpon_phy_set_tx_calibration_mode airoha_xpon_phy_set_tx_enable airoha_xpon_phy_set_tx_gpio" ;;
	*) ok= ;;
	esac
	for s in $(awk '{print $NF}' "$tmp/sym" | grep -iE 'tx|laser|burst|preamble|bosa|apc' |
		sed 's/^__k\(sym\|str\)tab\(ns\)\?_//' | sort -u); do
		case " $(echo $ok) " in *" $s "*) ;; *) no "$m: $s, is that transmitter code?" ;; esac
	done
	strings -a "$ko" > "$tmp/text"
	grep -iE 'laser_unlock|ALLOW_LASER|laser_programmed|laser_released|set_bias_code|en7571-laser|gpon-onu|7570_bob|tx-disable-gpios' \
		"$tmp/text" && no "$m: transmitter texts"
	# who may touch a pin at all: the PHY's core, and only to hold the laser
	# off with a pin this board's device tree does not give it
	pins=$(sed -n 's/^ *U \(gpio.*\|pinctrl.*\|devm_gpio.*\|devm_pinctrl.*\)$/\1/p' "$tmp/sym" | tr '\n' ' ')
	case $m in
	phy-airoha-xpon) want_pins="devm_gpiod_get_optional devm_pinctrl_get gpiod_set_value_cansleep pinctrl_lookup_state pinctrl_select_state " ;;
	*) want_pins= ;;
	esac
	[ "$pins" = "$want_pins" ] || no "$m uses pins: $pins"
	# loaded by hand only
	grep -qx 'license=.*GPL.*' "$tmp/text" || no "$m has no licence"
done
grep -q 'build=rx-only' "$dir/en7571.ko" || no "en7571.ko is not the receive-only build"
grep -q 'rx-only' "$dir/gpon-rxmon.ko" || no "gpon-rxmon.ko is not the receive-only build"
grep -aq 'RX-only build: refusing' "$dir/phy-airoha-xpon.ko" || no "phy-airoha-xpon.ko is not the receive-only build"
[ $bad = 0 ] && echo "fibre modules: receive-only, every symbol is there"
exit $bad
