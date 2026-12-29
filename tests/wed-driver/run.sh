#!/bin/sh
# The driver for the WED (kmod-airoha-wed) on the PC, against made-up registers.
# It shows that the driver writes what we mean it to write and gives everything
# back after an error, not that the hardware likes it.
#   tests/wed-driver/run.sh <airoha_wed.c> <kernel tree with our patches> \
#                           <mt76 sources with our patches> [-v]
# In OpenWrt they are package/kernel/airoha-wed/src/airoha_wed.c and, in
# build_dir/target-*/linux-airoha_en7523, linux-6.* and mt76-*. Needs gcc and
# python3.
#   cases.c  the driver alone. With -v every write to a register after the probe,
#            and what the driver has to say
#   reset.c  the driver under the real functions of mt76: the first start, the
#            small reset of the chip, a chip that does not answer any more, and the
#            full reset for a trial. The WED and the chip move packets from ring to
#            ring. With -v what the kernel log says at each step
set -e
[ $# -ge 3 ] || { sed -n '2,16s/^# \{0,1\}//p' "$0" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/linux/soc/airoha" "$work/linux/soc/mediatek" "$work/net"
for h in linux/debugfs linux/dma-mapping linux/interrupt linux/io linux/iopoll linux/irq linux/kernel \
	linux/module \
	linux/netdevice linux/of linux/of_address linux/pci linux/platform_device \
	linux/rcupdate linux/regmap linux/seq_file linux/skbuff \
	linux/soc/airoha/airoha_offload net/flow_offload net/pkt_cls; do
	echo '#include "stub.h"' >"$work/$h.h"
done
cp "$1" "$work/airoha_wed.c"
cp "$2/include/linux/soc/mediatek/mtk_wed.h" "$work/linux/soc/mediatek/"
cp "$2/drivers/net/ethernet/mediatek/mtk_wed_regs.h" "$work/"
cp "$3/dma.h" "$3/mt7915/regs.h" "$work/"
python3 -I "$here/../wed-stations/extract.py" types "$3" >"$work/types.h"
python3 -I "$here/../wed-stations/extract.py" reset "$3" >"$work/real.c"
# the tests count the memory themselves: the driver keeps some on purpose when the
# hardware does not stop
export ASAN_OPTIONS=detect_leaks=0
bad=0
try() {
	name=$1; src=$2; shift 2
	"${CC:-gcc}" -O1 -g -Wall -Wno-unused -Wno-format -Wno-address \
		-Wno-address-of-packed-member "$@" \
		-DCONFIG_NET_MEDIATEK_SOC_WED -fsanitize=address,undefined \
		-fno-sanitize-recover -I"$work" -I"$here" -o "$work/$name" "$here/$src" ||
		{ bad=1; return; }
	echo "# $name"
	"$work/$name" $verbose || bad=1
}
verbose=$4
# the driver must also work in a kernel without patch 0026
try with-flow-unbind cases.c -DFLOW_UNBIND
try without-flow-unbind cases.c -DNO_FLOW_UNBIND
try reset reset.c -DFLOW_UNBIND
exit $bad
