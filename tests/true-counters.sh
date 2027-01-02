#!/bin/sh
# The counters of the devices above a switch port are true when the hardware
# forwards, or the devices are named as not counted. Runs the driver's own
# airoha_ppe_acct.h (from device/openwrt-patches) and the parent's flow_path_*()
# against a made-up switch and CPU on the PC.
#   tests/true-counters.sh [<parent>]    a checkout of DTTOS-wrt-main (default ./parent)
. "$(dirname "$0")/apart.sh"
set -eu
TOP=$(cd "$(dirname "$0")/.." && pwd)
PARENT=$(realpath "${1:-$TOP/parent}")
K=$PARENT/tools/test/true-counters/pc
[ -f "$K/kernel.h" ] || { echo "no $K/kernel.h: that parent does not count yet" >&2; exit 2; }
W=$(mktemp -d "${TMPDIR:-/tmp}/true-counters.XXXXXX")
trap 'rm -rf "$W"' EXIT

# the lines that a patch in the patch $1 gives the file $2
added() {
	awk -v f="+++ b/$2" '
		/^(diff --git|-- $)/ { on = 0; next }
		substr($0, 1, 1) != "+" { next }
		{ l = substr($0, 2) }
		l ~ /^--- / { on = 0; next }
		l ~ /^\+\+\+ / { on = (l == f); next }
		on && l ~ /^\+/ { print substr(l, 2) }' "$1"
}
P=$(grep -l '^++++ b/include/net/flow_path.h$' "$PARENT"/openwrt-patches/*.patch)
A=$(grep -l '^++++ b/drivers/net/ethernet/airoha/airoha_ppe_acct.h$' "$TOP"/device/openwrt-patches/*.patch)
mkdir -p "$W/net" "$W/linux"
added "$P" include/net/flow_path.h > "$W/net/flow_path.h"
added "$P" net/core/flow_offload.c > "$W/flow_path.c"
added "$A" drivers/net/ethernet/airoha/airoha_ppe_acct.h > "$W/airoha_ppe_acct.h"
for f in net/flow_path.h flow_path.c airoha_ppe_acct.h; do
	[ -s "$W/$f" ] || { echo "FAIL $f is in no patch"; exit 1; }
done
for h in types netdevice export if_arp if_ether if_pppox if_vlan; do : > "$W/linux/$h.h"; done
"${CC:-cc}" -g -O1 -Wall -Werror -Wno-unused-function -fsanitize=address,undefined -fno-sanitize-recover=all \
	-I"$W" -include "$K/kernel.h" -o "$W/test" "$TOP/tests/true-counters/test.c"
"$W/test"
