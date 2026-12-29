#!/usr/bin/env bash
# Once per router: makes the UBI volume that keeps OpenWrt's settings over a
# restart, while the stock firmware runs:
#   tools/make-settings-volume.sh
#
# It adds the volume "rootfs_data" out of free blocks and changes nothing else.
# Needs the owner's permission. It stops before the write unless
#   - the router runs stock from bank 2, with the flags at rest,
#   - the volumes 0 to 10 are the ones we know, by number, name and size.
#     Other sizes can be all right, too, but nobody has tried them yet,
#   - there is no such volume yet, and room for it that leaves stock enough.
# It never removes anything. Stock itself does not use a volume of that name.
#
#   ROUTER   a command that runs its argument on the router over SSH
#            (default backups/router/r)
#   SIZE     MiB of the volume (default 128)
set -euo pipefail
TOP=$(cd "$(dirname "$0")/.." && pwd)
ROUTER=${ROUTER:-$TOP/backups/router/r}
SIZE=${SIZE:-128}
LEB=126976
# number, name and size on the one router we know
KNOWN="0 env1 126976
1 env2 126976
2 boot1 3682304
3 boot2 3682304
4 rootfs1 21839872
5 rootfs2 23236608
6 overlay1 21078016
7 overlay2 21078016
8 art 1650688
9 boarddata 4317184
10 lastlog 3174400"
[ $# = 0 ] || { sed -n '2,/^set /p' "$0" | sed 's/^# \{0,1\}//;$d' >&2; exit 2; }
say() { printf '%s %s\n' "$(date +%T)" "$*"; }
die() { say "STOP: $*" >&2; exit 1; }
on() { "$ROUTER" "$1"; }
command -v "$ROUTER" >/dev/null ||
	die "there is no login command $ROUTER, a script of yours that runs its argument on the router over SSH. ROUTER names another one. See \"Install\" in README.md"

# Reads only.
look() {
	on '
[ "$(awk '"'"'$5 == "/rom" { print $3 }'"'"' /proc/self/mountinfo)" = "$(cat /sys/class/block/ubiblock0_5/dev)" ] && echo "running from rootfs2"
echo "flags $(fw_printenv -n active_image)/$(fw_printenv -n new_image)/$(fw_printenv -n boot_try)"
echo "read-only $(cat /sys/class/ubi/ubi0/ro_mode)"
echo "free $(cat /sys/class/ubi/ubi0/avail_eraseblocks)"
for d in /sys/class/ubi/ubi0_*; do echo "volume ${d##*_} $(cat $d/name) $(cat $d/data_bytes)"; done
'
}
volumes() { sed -n 's/^volume //p' <<<"$1" | sort -n; }

before=$(look) || die "cannot reach the router"
echo "$before"
want() { grep -qxF -- "$1" <<<"$before" || die "wanted: $1"; }
want "running from rootfs2"
# new_image is -1 after U-Boot has gone back to stock by itself
flags=$(grep '^flags' <<<"$before")
case "$flags" in "flags 2/2/-1" | "flags 2/-1/-1") ;; *) die "the boot flags are not at rest" ;; esac
want "read-only 0"
volumes "$before" | grep -q ' rootfs_data ' && die "there is a volume rootfs_data already"
names() { cut -d' ' -f1,2 <<<"$1"; }
[ "$(names "$(volumes "$before")")" = "$(names "$KNOWN")" ] ||
	die "the volumes have other numbers or names than on the one router we know. Nothing was changed. Do not make the volume by hand"
# stock's own upgrade resizes volumes, so the sizes depend on what was installed before
sizes=$(comm -13 <(sort <<<"$KNOWN") <(volumes "$before" | sort) | paste -sd, | sed 's/,/, /g')
[ -z "$sizes" ] ||
	die "volumes with another size than on the one router we know: $sizes. That need not be a fault, stock's own upgrade resizes volumes. But this was never tried with other sizes, so nothing was changed. Please report them in an issue, and do not make the volume by hand"
blocks=$(((SIZE * 1024 * 1024 + LEB - 1) / LEB))
free=$(sed -n 's/^free \([0-9]*\)$/\1/p' <<<"$before")
[ -n "$free" ] || die "the router does not say how many blocks are free"
# stock makes its volumes anew, and larger, when it updates itself
[ "$free" -ge $((blocks + 1000)) ] || die "only $free free blocks, $blocks are for the volume"

say "making rootfs_data: $blocks of $free free blocks"
on "ubimkvol /dev/ubi0 -N rootfs_data -s $((blocks * LEB))" || die "the router says no. Look at its volumes before anything else"
after=$(look)
volumes "$after"
new=$(comm -13 <(volumes "$before" | sort) <(volumes "$after" | sort))
gone=$(comm -23 <(volumes "$before" | sort) <(volumes "$after" | sort))
[ -z "$gone" ] && [ "$new" = "11 rootfs_data $((blocks * LEB))" ] ||
	die "the volumes are not as expected. New: '$new', gone or changed: '$gone'"
[ "$(grep '^flags' <<<"$after")" = "$flags" ] || die "the boot flags changed"
say "Done. The other volumes are as before."
