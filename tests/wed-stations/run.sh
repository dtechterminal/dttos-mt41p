#!/bin/sh
# Flows to WiFi clients on the PC: may one ever go to the wrong client, to one
# that the chip does not know, or out without a key? And after a full reset of the
# chip: does anything go to a number that is somebody else's by now, do the
# clients still take what the chip sends, and does one reset lead to the next? The
# functions of mt76 and mac80211 are the real ones, taken from the sources. The
# chip, the packet engine and hostapd are made up. It shows that the driver does
# what we mean it to do, not that the chip likes it.
#   tests/wed-stations/run.sh <mt76 sources with our patches> <net/mac80211>
# Both are in OpenWrt's build_dir/target-*/linux-airoha_en7523: mt76-*, and
# mac80211-regular/backports-*/net/mac80211. Needs gcc and python3. In sources
# without support for the WED only the cases of mt76 itself are run.
#   cases.c   one case after the other
#   random.c  clients that come and go by chance, and two threads. SEED, LIVES and
#             STEPS are 1, 40 and 400 where not set: the same run each time
set -e
[ $# = 2 ] || { sed -n '2,17s/^# \{0,1\}//p' "$0" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
python3 -I "$here/extract.py" stations "$1" "$2" >"$work/real.c"
for t in cases random; do
	"${CC:-gcc}" -O1 -g -Wall -Wno-unused-function -Wno-unused-variable -Wno-main \
		-Wno-address-of-packed-member -fsanitize=address,undefined \
		-fno-sanitize-recover -pthread -I"$work" -I"$here" \
		-o "$work/$t" "$here/$t.c"
done
bad=0
"$work/cases" || bad=1
"$work/random" "${SEED:-1}" "${LIVES:-40}" "${STEPS:-400}" || bad=1
exit $bad
