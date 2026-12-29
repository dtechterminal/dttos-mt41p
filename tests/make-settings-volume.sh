#!/usr/bin/env bash
# Does tools/make-settings-volume.sh make its volume only on a router like the one
# we know, and say what is different on another one? Runs it against a made-up
# router, a folder with bwrap as its walls:
#   tests/make-settings-volume.sh
# No router is contacted. Needs bwrap. tests/flash-vm.py runs the tool with a real UBI.
set -euo pipefail
TOP=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
bad=0
ROUTER=$T/router

# One command per call, like ssh. $R holds the router's files
cat >"$T/router" <<'EOF'
#!/bin/sh
exec bwrap --unshare-all --die-with-parent --ro-bind /usr /usr --symlink usr/bin /bin --symlink usr/lib /lib --symlink usr/lib64 /lib64 \
	--bind "$R" /r --bind "$R/dev" /dev --bind "$R/sys" /sys --bind "$R/proc" /proc --setenv PATH /r/bin:/usr/bin sh -c "$1"
EOF
chmod +x "$T/router"

# volume <number> <name> <bytes>
volume() { local d=$R/sys/class/ubi/ubi0_$1; mkdir -p "$d"; echo "$2" >"$d/name"; echo "$3" >"$d/data_bytes"; }
router() {
	export R=$T/r; rm -rf "$R"
	mkdir -p "$R"/{bin,dev,proc/self,sys/class/block/ubiblock0_5,sys/class/ubi/ubi0}
	: >"$R/dev/null"; : >"$R/did"
	echo '30 1 254:5 / /rom ro - squashfs x ro' >"$R/proc/self/mountinfo"
	echo 254:5 >"$R/sys/class/block/ubiblock0_5/dev"
	echo 0 >"$R/sys/class/ubi/ubi0/ro_mode"; echo 3000 >"$R/sys/class/ubi/ubi0/avail_eraseblocks"
	while read -r n name size; do volume "$n" "$name" "$size"; done <<-EOF
		0 env1 126976
		1 env2 126976
		2 boot1 3682304
		3 boot2 3682304
		4 rootfs1 21839872
		5 rootfs2 23236608
		6 overlay1 21078016
		7 overlay2 21078016
		8 art 1650688
		9 boarddata 4317184
		10 lastlog 3174400
	EOF
	printf 'active_image=2\nnew_image=-1\nboot_try=-1\n' >"$R/env"
	printf '#!/bin/sh\nsed -n "s/^$2=//p" /r/env\n' >"$R/bin/fw_printenv"
	# ubimkvol /dev/ubi0 -N <name> -s <bytes>
	cat >"$R/bin/ubimkvol" <<-'EOF'
		#!/bin/sh
		echo "made $3 $5" >>/r/did
		mkdir /sys/class/ubi/ubi0_11 && echo "$3" >/sys/class/ubi/ubi0_11/name && echo "$5" >/sys/class/ubi/ubi0_11/data_bytes
	EOF
	chmod +x "$R"/bin/*
}

# try <name> <0 or 1: makes the volume> <it says this>
try() {
	local rc=0
	ROUTER=$ROUTER "$BASH" "$TOP/tools/make-settings-volume.sh" >"$T/log" 2>&1 || rc=$?
	if [ "$((rc == 0))" = "$2" ] && [ "$(cat "$R/did")" = "$([ "$2" = 0 ] || echo "made rootfs_data 134340608")" ] && grep -qF -- "$3" "$T/log"; then
		echo "ok    $1"
	else
		bad=1
		echo "FAIL  $1: exit $rc, did '$(cat "$R/did")'"
		sed 's/^/      /' "$T/log"
	fi
}

router
try "the volumes we know: it is made" 1 "Done. The other volumes are as before."
: >"$R/did"
try "a second time: it is there already" 0 "there is a volume rootfs_data already"
# Another MT41P, where stock was updated in another way
router; volume 4 rootfs1 23236608; volume 6 overlay1 30000000
try "two volumes have another size: nothing is made, and it names them" 0 \
	"volumes with another size than on the one router we know: 4 rootfs1 23236608, 6 overlay1 30000000. That need not be a fault"
try "and it asks for a report" 0 "Please report them in an issue"
router; volume 4 rootfs2 21839872; volume 5 rootfs1 23236608
try "other names: nothing is made" 0 "other numbers or names than on the one router we know"
router; mv "$R/sys/class/ubi/ubi0_10" "$R/sys/class/ubi/ubi0_12"
try "another number: nothing is made" 0 "other numbers or names than on the one router we know"
router; rm -r "$R/sys/class/ubi/ubi0_9"
try "one volume less: nothing is made" 0 "other numbers or names than on the one router we know"
router; volume 11 data 126976
try "one volume more: nothing is made" 0 "other numbers or names than on the one router we know"
# 1058 are for the volume, 1000 have to be left
router; echo 2057 >"$R/sys/class/ubi/ubi0/avail_eraseblocks"
try "one free block too few: nothing is made" 0 "only 2057 free blocks, 1058 are for the volume"
router; echo 2058 >"$R/sys/class/ubi/ubi0/avail_eraseblocks"
try "just enough free blocks: it is made" 1 "Done."
router; rm "$R/sys/class/ubi/ubi0/avail_eraseblocks"
try "nobody knows how many blocks are free: nothing is made" 0 "does not say how many blocks are free"
# Not the time or the place for it
router; echo 254:4 >"$R/sys/class/block/ubiblock0_5/dev"
try "not stock from bank 2: nothing is made" 0 "wanted: running from rootfs2"
router; sed -i 's/^active_image=.*/active_image=1/' "$R/env"
try "the boot flags are not at rest: nothing is made" 0 "the boot flags are not at rest"
ROUTER=$T/no-such-file
router
try "no login command: says so" 0 "there is no login command $T/no-such-file"
try "and where to read" 0 'See "Install" in README.md'
[ $bad = 0 ] && echo "It makes the volume only where everything is as we know it." || exit 1
