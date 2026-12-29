#!/bin/sh
# The hardware NAT code of the Ethernet driver on the PC, as a program (User
# Mode Linux), with a made-up PPE.
#   tests/hwnat-ppe/run.sh <kernel tree with our patches> <new empty directory>
# The kernel tree is copied to the directory and not changed. It needs gcc, bc
# and about 3 GB. OpenWrt builds a bc of its own:
#   PATH=$PATH:<openwrt>/staging_dir/host/bin tests/hwnat-ppe/run.sh ...
set -e
command -v bc >/dev/null || { echo "bc is missing, see the top of $0" >&2; exit 1; }
here=$(cd "$(dirname "$0")" && pwd)
tree=$(cd "$1" && pwd)
work=$2
mkdir -p "$work"
[ -z "$(ls -A "$work")" ] || { echo "$work is not empty" >&2; exit 1; }

cp -a --reflink=auto "$tree/." "$work"
cd "$work"
make -s ARCH=arm mrproper
make -s ARCH=um mrproper
driver=drivers/net/ethernet/airoha
cp "$here"/*.[ch] $driver/
# airoha_eth.c as a whole needs the chip, these functions of it do not
sed -n '/^static int airoha_set_macaddr(/,/^}/p
	/^static bool airoha_qdma_is_keepalive_copy(/,/^}/p
	/^static int airoha_dev_setup_tc_block_cb(/,/^}/p
	/^static int airoha_dev_setup_tc_block(/,/^}/p' \
	$driver/airoha_eth.c >$driver/airoha_eth_test.h
# without patch 0022 the driver knows nothing of WiFi, and neither does the test
! grep -q airoha_ppe_wdma_flush $driver/airoha_ppe.c ||
	echo '#define HAVE_WIFI' >>$driver/airoha_eth_test.h
echo 'obj-$(CONFIG_KUNIT) += airoha_ppe_test.o' >>$driver/Makefile
exec python3 tools/testing/kunit/kunit.py run --jobs "${JOBS:-4}" \
	--kunitconfig "$here/kunitconfig" --build_dir .kunit airoha_ppe
