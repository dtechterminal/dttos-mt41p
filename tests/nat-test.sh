#!/usr/bin/env bash
# tools/nat-test.sh on this PC, with the image's own system in an emulator (QEMU) in
# the place of the router: does it switch the router to every kind of WAN, do the
# program's provider and its computer in the LAN talk to the real pppd, netifd,
# firewall and kernel, do all packets come through right, and are the router's
# settings the same afterwards? There is no hardware NAT here, the kernel's software
# forwards. So this says nothing about speed or about the chip.
#
#   tests/nat-test.sh <zImage> <openwrt/build_dir/target-*/root-airoha> [<case>...]
#   tests/nat-test.sh         only "limits" and the way back, without the emulator
#
# The kernel is the image's own source with its own options, and for QEMU's board
#   tests/nat-test/kernel-options.sh <copy of the kernel tree>    (then: make zImage)
#
# Needs qemu-system-arm (QEMU, QEMU_ARGS), dtc, mksquashfs, mkfs.ext4, ssh, cc, tun.
# Runs in a network of its own (unshare), nothing on the PC is changed.
# KEEP=<directory> keeps the logs. ONE=yes tries it with one cable.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)

if [ "${1:-}" != inside ]; then
	[ $# = 0 ] || { [ $# -ge 2 ] && [ -x "$2/bin/busybox" ] && [ ! "$2" -ef / ]; } ||
		{ sed -n '9,10p' "$0" >&2; exit 2; }
	T=$(mktemp -d)
	trap 'chmod -R u+rwX "$T"; rm -rf "$T"' EXIT
	export T
	unshare -Urnmpf --kill-child "$0" inside "$@"
	exit
fi
shift
kernel=${1:-} root=${2:-}; [ $# = 0 ] || shift 2
mount -t proc none /proc
ip link set lo up
say() { printf '%s %s\n' "$(date +%T)" "$*"; }

# ---- "limits" against a router of paper, whose hardware counts 18 bytes more than the
# IP packet. With a VLAN tag: on the way up what is over limit 1 goes to the CPU, and over
# limit 3 a fifth is lost. On the way down what is over limit 2 is dropped. With PPPoE
# nothing goes through the hardware.
mkdir "$T/paper"
cat > "$T/paper/router" <<'E2'
#!/bin/bash
cd "$(dirname "$0")"
case $1 in
*' facts') printf '%s\n' driver=yes table=yes mtu=yes switch=Y lan4=192.0.2.1 lan=br-lan cable=lan1 cable=lan4 ;;
*' mtus') cat limits; echo drop 0x00000640 ;;
*' mtu all') cp first limits ;;
*' mtu '*) set -- $1; sed -i "s/^$4 .*/$4 $5/" limits ;;
*' set '*) echo "${1##* }" >> switched ;;
*' look '*)
	sleep 0.2
	grep -q CPU went && echo packets 8900 || echo packets 3 ;;
esac
E2
cat > "$T/paper/computer" <<'E2'
#!/bin/bash
cd "$(dirname "$0")"
over() { [ $((size + 18)) -gt "$(sed -n "s/^$1 //p" limits)" ]; }
case $1 in
*' hello'*) echo LAN a WAN b ;;
*' pppoe') echo session 5 ;;
*' run '*)
	eval "$(grep -oE '(dir|size)=[a-z0-9]+' <<<"$1")"
	lost=0 to=hardware
	case $1 in
	*pppoe=1*dir=up*) lost=25000 ;;
	*pppoe=1*) to=CPU ;;
	*dir=up*) if over 1; then to=CPU; elif over 3; then lost=5000; fi ;;
	*) ! over 2 || lost=25000 ;;
	esac
	echo $to > went
	echo "size $size"
	echo "$dir mbit=100 sent=25000 lost=$lost order=0" ;;
esac
E2
printf '#!/bin/sh\n[ "$1" = 0.2 ] && exec /bin/sleep 0.2\nexec /bin/sleep 0.05\n' > "$T/paper/sleep"
printf '%s\n' '0 2000' '1 1534' '2 2008' '3 2012' '4 2016' '5 2020' '6 2024' | tee "$T/paper/first" > "$T/paper/limits"
chmod +x "$T/paper"/{router,computer,sleep}
said=$(PATH=$T/paper:$PATH ROUTER=$T/paper/router COMPUTER=$T/paper/computer "$here/../tools/nat-test.sh" limits vlan pppoe)
while read -r want; do
	grep -qxF "$want" <<<"$said" && echo "ok   $want" || { echo "BAD  $want: $said"; exit 1; }
done <<'E2'
limits before the test: 0 2000,1 1534,2 2008,3 2012,4 2016,5 2020,6 2024,drop 0x00000640
vlan up: limits that count: 1: to the CPU (0.00% lost, 8900 packets/s at the CPU); 3: unclear (20.00% lost, 3 packets/s at the CPU)
vlan down: limits that count: 2: dropped (100.00% lost, 3 packets/s at the CPU)
vlan up: with limit 1 at 1400, IP packets of up to 1382 bytes go through the hardware (it counts 18 more). Longer ones: to the CPU
vlan down: with limit 2 at 1400, IP packets of up to 1382 bytes go through the hardware (it counts 18 more). Longer ones: dropped
pppoe up: 1400 bytes do not go through the hardware at all: dropped (100.00% lost, 3 packets/s at the CPU)
pppoe down: 1400 bytes do not go through the hardware at all: to the CPU (0.00% lost, 8900 packets/s at the CPU)
E2
cmp "$T/paper/first" "$T/paper/limits" && [ "$(tail -n 1 "$T/paper/switched")" = N ] ||
	{ echo "BAD  the limits do not come back"; exit 1; }

# ---- the router's part here, with this PC's shell and programs of paper: a "back" that
# dies after it has taken the copy off /etc/config. $T/half/etc is the router's flash.
mkdir -p "$T"/half/{etc/{config,init.d},tmp/{bin,ppe}}
cp "$here/../tools/nat-test/router.sh" "$T/half/tmp/nat-test.sh"
cat > "$T/half/run" <<'E2'
#!/bin/bash
# in a mount namespace of its own
set -e
cd "$(dirname "$0")"
mount --bind etc /etc
mount --bind tmp /tmp
cd /tmp
for f in network firewall dhcp; do echo "the router's own" > /etc/config/$f; done
cat > bin/uci <<'E3'
#!/bin/bash
d=/etc/config t=/tmp/.uci
while [[ $1 = -* ]]; do case $1 in -c) d=$2; shift ;; -t) t=$2; shift ;; esac; shift; done
# the real settings' place for changes that are not saved
[ $d = /etc/config ] || [ $t != /tmp/.uci ] || exit 1
case $1 in
get) echo br-lan ;;
batch) cat > /dev/null ;;
commit) echo "the test's" >> $d/$2 ;;
esac
E3
echo 'echo "{ \"up\": true, \"device\": \"lan4\" }"' > bin/ifstatus
echo 'echo true' > bin/jsonfilter
echo 'exec /bin/sleep 0.05' > bin/sleep
echo '[ ! -e /tmp/die ] || { rm /tmp/die; kill -9 $PPID; }' > /etc/init.d/dnsmasq
echo 'echo $1 >> /tmp/doh.log' > /etc/init.d/https-dns-proxy
for f in bin/{ubus,nft,logread} /etc/init.d/{network,firewall}; do : > $f; done
sed -i '1{/^#!/!s/^/#!\/bin\/sh\n/}' bin/* /etc/init.d/*
chmod +x bin/* /etc/init.d/*
export PATH=/tmp/bin:$PATH NAT_TEST_PPE=/tmp/ppe
nat() { sh /tmp/nat-test.sh "$@"; }
lies() { grep -c ' /etc/config ' /proc/mounts || true; }
want() { [ "$2" = "$3" ] && echo "ok   $1" || { echo "BAD  $1: $2"; exit 1; }; }
die_half() {
	touch die
	nat back > /dev/null 2>&1 || true
	want "a way back that died: the folder is there, the copy is off" "$(ls -d /tmp/nat-test) $(lies)" "/tmp/nat-test 0"
}
touch before; /bin/sleep 0.05
nat wan lan4 static > /dev/null
want "the test's settings are in the copy" "$(lies) $(tail -n 1 /etc/config/network)" "1 the test's"
printf '1 1534\ndrop 0x00000640\n' > ppe/mtu
nat mtu 1 1000
want "the limits to put back" "$(cat nat-test/mtu)" "1 1534"
die_half
want "encrypted DNS stands still then" "$(tail -n 1 doh.log)" stop
nat wan lan4 static > /dev/null
want "the next WAN lays a new copy there" "$(lies) $(tail -n 1 /etc/config/network)" "1 the test's"
want "encrypted DNS runs again" "$(tail -n 1 doh.log)" boot
die_half
want "nothing has written to the router's own files" "$(find /etc/config -newer before)" ""
echo "the owner's" > /etc/config/network
want "the next way back ends it" "$(nat back) $(ls -d nat-test 2>/dev/null) $(lies)" "the real settings are back  0"
want "it leaves what the owner has saved since then" "$(cat /etc/config/network)" "the owner's"
E2
unshare -m bash "$T/half/run"
[ -n "$kernel" ] || { echo "without the emulator, see the top of $0"; exit 0; }

# ---- the emulated router
cp -a "$root" "$T/root"
chmod -R u+rwX "$T/root"
# by the last byte of the address that QEMU gives
cat > "$T/root/lib/preinit/00_vm" <<'E2'
vm_ports() {
	local d a
	for d in /sys/class/net/eth*; do
		a=$(cat $d/address)
		ip link set ${d##*/} name vm${a##*:}
	done
	ip link set vm10 name eth0
	for a in 1 2 3 4; do ip link set vm1$a name lan$a; done
}
boot_hook_add preinit_main vm_ports
E2
ssh-keygen -q -t ed25519 -N '' -C test -f "$T/key"
mkdir -p "$T/root/etc/dropbear"
cp "$T/key.pub" "$T/root/etc/dropbear/authorized_keys"
chmod 700 "$T/root/etc/dropbear"; chmod 600 "$T/root/etc/dropbear/authorized_keys"
mksquashfs "$T/root" "$T/disk" -comp xz -no-xattrs -noappend -all-root -quiet -no-progress
# behind it, from the next 64 KB on, the place for the settings
truncate -s %65536 "$T/disk"
truncate -s 64M "$T/overlay"
mkfs.ext4 -q -L rootfs_data -O ^orphan_file,^metadata_csum_seed "$T/overlay"
cat "$T/overlay" >> "$T/disk"
rm "$T/overlay"

# the board is QEMU's own, only its name is the router's
# shellcheck disable=SC2086
qemu() { "${QEMU:-qemu-system-arm}" ${QEMU_ARGS:-} -cpu cortex-a7 -smp 2 -m 512 -display none -nodefaults "$@"; }
qemu -M virt,highmem=off,gic-version=3,dumpdtb="$T/virt.dtb" 2>/dev/null || true
dtc -q -I dtb -O dts "$T/virt.dtb" |
	sed 's/compatible = "linux,dummy-virt"/compatible = "gxgroup,mt41p", "airoha,en7523", "linux,dummy-virt"/
		s/model = "linux,dummy-virt"/model = "GX Group MT41P"/' |
	dtc -q -I dts -O dtb -o "$T/board.dtb"

net=()
for n in 4 3 2 1 0; do	# the kernel numbers them from behind
	ip tuntap add tap$n mode tap
	ip link set tap$n up
	net+=(-netdev "tap,id=n$n,ifname=tap$n,script=,downscript="
		-device "virtio-net-device,netdev=n$n,mac=02:00:00:00:00:1$n")
done
qemu -M virt,highmem=off,gic-version=3 -kernel "$kernel" -dtb "$T/board.dtb" \
	-drive "file=$T/disk,format=raw,if=none,id=d0" -device virtio-blk-device,drive=d0 \
	"${net[@]}" -serial "file:$T/console" \
	-append "console=ttyAMA0 root=/dev/vda rootfstype=squashfs ro panic=1" &
keep() { [ -z "${KEEP:-}" ] || { mkdir -p "$KEEP"; cp "$T/console" "$T"/*.log "$KEEP/" 2>/dev/null; }; }
trap keep EXIT

lan=$(sed -n 's/^CONFIG_TARGET_PREINIT_IP="\(.*\)"$/\1/p' "$here/../device/diffconfig")
ip addr add "${lan%.*}.2/24" dev tap1
cat > "$T/router" <<E2
#!/bin/sh
exec ssh -q -F none -i $T/key -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 root@$lan "\$1"
E2
printf '#!/bin/sh\nexec sh -c "$1"\n' > "$T/computer"
chmod +x "$T/router" "$T/computer"
export ROUTER=$T/router COMPUTER=$T/computer
say "the router starts"
for i in $(seq 60); do
	"$ROUTER" true 2>/dev/null && break
	! grep -q 'Kernel panic' "$T/console" || break
	sleep 2
done
"$ROUTER" 'boot-guard keep' || { tail -n 20 "$T/console"; exit 1; }
# the first start writes settings, and services go on starting for a while
"$ROUTER" 'until [ -z "$(ls /etc/uci-defaults)" ]; do sleep 2; done; sleep 40; md5sum /etc/config/*' > "$T/before.log"

# ---- the test itself, slowly: this is an emulator
fail=0
ok() { echo "ok   $*"; }
bad() { echo "BAD  $*"; fail=1; }
tool=$here/../tools/nat-test.sh
export RATE=${RATE:-5} SECS=${SECS:-6}
one=${ONE:-}
if [ -n "$one" ]; then
	export LAN_IF=tap1 NEAR=lan1
else
	export LAN_IF=tap1 WAN_IF=tap4 NEAR=lan1
fi
"$tool" start | sed -n 's/^ *sudo //p' > "$T/how"
say "the program: $(cat "$T/how")"
sh -c "exec $(cat "$T/how")" > "$T/ends.log" 2>&1 &
sleep 1
"$tool" cases "$@" 2>&1 | tee "$T/cases.log" || bad "the tool stops"

# every line of the table: what was sent came through right, and nothing in vain
lines=$(grep -cE ' (TCP|UDP) (up|down) ' "$T/cases.log" || true)
[ "$lines" -gt 0 ] || bad "no result at all"
while read -r l; do
	case $l in
	*" 0.00% "*"no table") ok "$l" ;;
	*) bad "$l" ;;
	esac
done < <(grep -E ' (TCP|UDP) (up|down) ' "$T/cases.log" | tr -s ' ')
grep -E 'first wrong frame|warning' "$T/cases.log" && bad "wrong frames, or the LAN heard of the test"
while read -r _ kind sent got; do
	# IPv6 is never split, the sender is told
	case $kind$got in
	ttl*) [ "$got" = got=0 ] ;;
	longgot=0) grep -q "toobig n=${sent#sent=} mtu=1492" "$T/cases.log" ;;
	*) [ "${sent#sent=}" = "${got#got=}" ] ;;
	esac ||
		bad "$kind: $sent $got"
done < <(grep -E '^  (up|down) ' "$T/cases.log")
# A way back that dies between its umount and its end, then the test once more: the
# router's own files, below the copy, have to stay as they are.
"$ROUTER" 'sh /tmp/nat-test.sh wan lan4 static
	printf "#!/bin/sh\nkill -9 \$PPID\n" > /tmp/die; chmod +x /tmp/die
	mount --bind /tmp/die /etc/init.d/dnsmasq
	sh /tmp/nat-test.sh back
	umount /etc/init.d/dnsmasq; rm /tmp/die
	ls -d /tmp/nat-test; ! grep " /etc/config " /proc/mounts || echo "still there"
	NAT_TEST_ALONE=15 sh /tmp/nat-test.sh wan lan4 static
	mkdir /tmp/under; mount --bind / /tmp/under
	(cd /tmp/under; md5sum etc/config/* | sed "s,  ,  /,"); umount /tmp/under; rmdir /tmp/under' > "$T/half.log" 2>&1 || true
if grep -qx /tmp/nat-test "$T/half.log" && ! grep -q 'still there' "$T/half.log" &&
	diff "$T/before.log" <(grep '/etc/config/' "$T/half.log"); then
	ok "a way back that died: the next test does not touch the router's own files"
else
	bad "after a way back that died: $(cat "$T/half.log")"
fi
# with the mark of a way back that died halfway: 99999 is above all process numbers there
"$ROUTER" 'echo 99999 > /tmp/nat-test/back; mount' > "$T/alone.log"
grep -q ' on /etc/config ' "$T/alone.log" || bad "the test's settings are not there: $(head -n 3 "$T/alone.log")"
sleep 75
# after the tool, and after a tool that was never heard of again
"$ROUTER" 'md5sum /etc/config/*; mount' > "$T/after.log"
if diff "$T/before.log" <(grep -v ' on ' "$T/after.log") && ! grep -q ' on /etc/config' "$T/after.log"; then
	ok "the router's settings are the old ones"
else
	bad "the router's settings have changed"
fi
# What does it say about the table of the hardware? Made-up lines, as the driver prints
# them (tests/hwnat-ppe checks that): two right ones, of which one is in use, and one
# without its VLAN tag
lines_() {
	local pc=${lan%.*}.250 e=02:00:00:00:00:10 way=203.0.113.9
	cat <<-E2
	04123 BND IPv4 5T orig=$pc:40000->$way:5001 new=198.51.100.2:40000->$way:5001 eth=$e->02:00:5e:10:00:02 etype=8010 data=007f1800 vlan=100,0 pppoe=4660 ib1=6151$1 ib2=00000223 packets=0 bytes=0
	04234 BND IPv4 5T orig=$way:5001->198.51.100.2:40000 new=$way:5001->$pc:40000 eth=$e->02:00:5e:10:00:01 etype=8002 data=007f1800 vlan=0,0 pppoe=0 ib1=61100001 ib2=00000223 packets=0 bytes=0
	04345 BND IPv4 5T orig=$pc:40001->$way:5002 new=198.51.100.2:40001->$way:5002 eth=$e->02:00:5e:10:00:02 etype=8010 data=007f1800 vlan=0,0 pppoe=4660 ib1=61510001 ib2=00000223 packets=0 bytes=0
	04346 BND IPv4 5T orig=$pc:3000->192.0.2.77:443 new=198.51.100.2:3000->192.0.2.77:443 eth=$e->02:00:5e:10:00:02 etype=8010 data=007f1800 vlan=0,0 pppoe=0 ib1=61510001 ib2=00000223 packets=0 bytes=0
	E2
}
look() {	# <the table before>
	"$ROUTER" "mkdir -p /tmp/f; cat > /tmp/f/bind <<'E3'
$1
E3
cat > /tmp/f/new <<'E3'
$(lines_ 0009)
E3
(sleep 1; cp /tmp/f/new /tmp/f/bind) &
NAT_TEST_DIR=/tmp/f NAT_TEST_PPE=/tmp/f sh /tmp/nat-test.sh look 2 4 100 0 4660 ${lan%.*}.250; rm -rf /tmp/f /tmp/nat-test.heard"
}
for used in 1 0; do	# 0: nothing in the table before, so nobody knows
	[ $used = 1 ] && said=$(look "$(lines_ 0001)") || said=$(look "")
	if grep -qx "table up right=1 wrong=1 used=$used" <<<"$said" &&
		grep -qx 'table down right=1 wrong=0 used=0' <<<"$said" &&
		[ "$(grep -c '^wrong 04345 ' <<<"$said")" = 1 ]; then
		ok "it tells right entries from wrong ones, used=$used"
	else
		bad "the table: $said"
	fi
done
"$ROUTER" 'sleep 12; pgrep -af "nat-test.s[h]"; ls -d /tmp/nat-test /tmp/nat-test.heard; uci changes' > "$T/left.log" 2>/dev/null || true
[ ! -s "$T/left.log" ] && ok "nothing is left on the router" || bad "left on the router: $(cat "$T/left.log")"
[ $fail = 0 ] && say "all well, $lines measurements" || say "NOT well"
exit $fail
