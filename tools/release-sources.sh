#!/usr/bin/env bash
# Collects the source archives an image was built from into one tar, to go next to the
# image in a release: the servers they came from may disappear.
#   tools/release-sources.sh [--toolchain] <OpenWrt tree> <rootfs.squashfs> <out.tar>
# The tree is the one the image was built in. It is only read, OpenWrt's makefiles are
# asked with "make -n". The tar has the archives of
#   - each package in the image, by the image's own list of packages,
#   - each package those are built with: parts of it can be inside a program, as GLib is
#     in the one for Windows shares,
#   - the kernel.
# LIST.txt in it says for each package of the image where its source is, SHA256SUMS has
# the sum of each archive. An archive without the sum OpenWrt asks for is refused.
# --toolchain adds musl and GCC, whose libraries are in the image too (about 100 MB).
# What has no archive (the web UI, our packages, all patches) is in git: LIST.txt says
# in which commit.
set -euo pipefail
export LC_ALL=C
unset MAKEFLAGS MAKELEVEL
die() { echo "$0: $*" >&2; exit 1; }
TOOLCHAIN=
[ "${1:-}" != --toolchain ] || { TOOLCHAIN=1; shift; }
[ $# = 3 ] || { sed -n '2,16s/^# \{0,1\}//p' "$0" >&2; exit 2; }
TREE=$(realpath -e "$1")
ROOTFS=$(realpath -e "$2")
OUT=$(realpath -m "$3")
INFO=$TREE/tmp/.packageinfo
[ -s "$INFO" ] && [ -s "$TREE/.config" ] || die "$TREE is not an OpenWrt tree that has built something"
W=$(mktemp -d) && trap 'rm -rf "$W" "$OUT.part"' EXIT

# --- the image: name, version and origin of each package, and what it was built from
of_image() { unsquashfs -cat "$ROOTFS" "$1" 2>/dev/null || die "$ROOTFS has no /$1"; }
of_image lib/apk/db/installed > "$W/db"
of_image etc/openwrt_release > "$W/release"
RELEASE=$(of_image etc/g2425g-release | sed -n 's/^RELEASE=//p')
awk 'function out() { if (p != "") print p "\t" v "\t" o; p = v = o = "" }
	/^P:/ { p = substr($0, 3) } /^V:/ { v = substr($0, 3) } /^o:/ { o = substr($0, 3) } /^$/ { out() } END { out() }' \
	"$W/db" | sort > "$W/packages"
[ -s "$W/packages" ] || die "no packages in the list of $ROOTFS"
REV=$(sed -n "s/^DISTRIB_REVISION='r[0-9]*[+0-9]*-\([0-9a-f]*\)'$/\1/p" "$W/release")
HEAD=$(git -C "$TREE" rev-parse HEAD)
[ -n "$REV" ] && [ "${HEAD#"$REV"}" != "$HEAD" ] || die "the image is from OpenWrt '$REV', the tree is at $HEAD"
KERNEL=$(awk -F'\t' '$1 == "kernel" { sub(/~.*/, "", $2); print $2 }' "$W/packages")
[ -n "$KERNEL" ] || die "the image's list names no kernel"
awk -F'\t' '{ print $1 " - " $2 }' "$W/packages" > "$W/manifest"
for f in "$TREE"/bin/targets/*/*/*.manifest; do ! sort "$f" | cmp -s - "$W/manifest" || break; f=; done
[ -n "$f" ] || die "the last image of $TREE had other packages than $ROOTFS"

# --- the tree: the folder of each package, what it depends on and is built with
declare -A BY_SOURCE BY_NAME BUILT_WITH DEPENDS SEEN=() CONF
while IFS=$'\t' read -r kind a b; do
	case $kind in
	S) : "${BY_SOURCE[${a##*/}]:=$a}" ;;
	P) : "${BY_NAME[$a]:=$b}" ;;
	B) BUILT_WITH[$a]=$b ;;
	D) DEPENDS[$a]="${DEPENDS[$a]:-} $b" ;;
	esac
done < <(awk '/^Source-Makefile: / { d = $2; sub(/\/Makefile$/, "", d); print "S\t" d "\t" }
	/^Package: / { print "P\t" $2 "\t" d }
	/^Build-Depends: / { $1 = ""; print "B\t" d "\t" $0 }
	/^Depends: / { $1 = ""; print "D\t" d "\t" $0 }' "$INFO")
while IFS='=' read -r a b; do CONF[$a]=$b; done < <(grep -E '^CONFIG_[^=]+=[ym]$' "$TREE/.config")

# wanted <dependency>: the package it means, in $dep. Fails for one that does not count:
# a condition that is off, a program for the PC, a module of the kernel
wanted() {
	local c=
	dep=${1#+}
	case $dep in @*) return 1 ;; *:*) c=${dep%%:*} dep=${dep#*:} ;; esac
	case $dep in '' | */host | kmod-* | @*) return 1 ;; esac
	case $c in
	'' | *[!A-Za-z0-9_-]*) ;;	# a condition of several parts counts as true
	*) [ -n "${CONF[CONFIG_$c]:-}" ] ;;
	esac
}

# folder <origin>: the folder of a package, as the tree names it, from the image's list
folder() {
	local o=$1
	case $o in
	feeds/base/*) echo "package/${o#feeds/base/}" ;;
	feeds/*) o=${o#feeds/}; echo "package/feeds/${o%%/*}/${o##*/}" ;;
	*) echo "package/${o##*/}" ;;	# linked into the tree from the parent repository
	esac
}

# archives <folder>: "<file> <sum>" for each archive OpenWrt would download for it. One is
# left out: Broadcom's driver, which mac80211 downloads for old Broadcom WiFi cards. The
# image has nothing of it, and it is not free to pass on.
archives() {
	[ -f "$TREE/$1/Makefile" ] || die "$TREE has no $1/Makefile, but the image has a package from it"
	make -C "$TREE/$1" TOPDIR="$TREE" -Bn download > "$W/make" 2>&1 ||
		{ tail -n 5 "$W/make" >&2; die "make does not say what $1 downloads"; }
	sed -nE 's/.*scripts\/download\.pl "[^"]*" "([^"]+)" "([^"]*)".*/\1 \2/p' "$W/make" | sed '/^broadcom-wl-/d'
}

# add <folder> <why>: its archives go into the tar
add() {
	local file sum
	[ -z "${SEEN[$1]:-}" ] || return 0
	SEEN[$1]=-
	archives "$1" > "$W/archives"
	while read -r file sum; do
		[[ $sum =~ ^[0-9a-f]{64}$ ]] || die "OpenWrt has no checksum for $file ($1)"
		[ -f "$TREE/dl/$file" ] || die "$TREE/dl has no $file ($1)"
		if ! grep -qxF "$sum  $file" "$W/sums" 2>/dev/null; then
			[ "$(sha256sum < "$TREE/dl/$file")" = "$sum  -" ] || die "$file is not what OpenWrt asks for ($1)"
			echo "$sum  $file" >> "$W/sums"
		fi
		[ "${SEEN[$1]}" != - ] && SEEN[$1]+=" $file" || SEEN[$1]=$file
	done < "$W/archives"
	[ -z "$2" ] || [ "${SEEN[$1]}" = - ] || printf '%s\t%s\t%s\n' "${1##*/}" "$2" "${SEEN[$1]}" >> "$W/built-with"
}
# add_built_with <folder>: what it is built with, and what that needs
add_built_with() {
	local d f from=${1##*/} list=${BUILT_WITH[$1]:-}
	[ -z "${2:-}" ] || list+=" ${DEPENDS[$1]:-}"
	set -f
	for d in $list; do
		wanted "$d" || continue
		f=${BY_SOURCE[$dep]:-${BY_NAME[$dep]:-}}
		[ -n "$f" ] && [ -z "${SEEN[$f]:-}" ] || continue
		add "$f" "$from"
		add_built_with "$f" deep
	done
	set +f
}

while IFS=$'\t' read -r _ _ origin; do folder "$origin"; done < "$W/packages" | sort -u > "$W/folders"
while read -r f; do add "$f" ""; done < "$W/folders"
while read -r f; do add_built_with "$f"; done < "$W/folders"
add target/linux ""
case ${SEEN[target/linux]} in
"linux-$KERNEL.tar."?z) ;;
*) die "the image has Linux $KERNEL, the tree ${SEEN[target/linux]}" ;;
esac
C_LIBRARY=$(archives toolchain/musl | cut -d' ' -f1) COMPILER=$(archives toolchain/gcc/initial | cut -d' ' -f1)
NOT_HERE=' (not in this tar)'
if [ -n "$TOOLCHAIN" ]; then NOT_HERE=; add toolchain/musl ""; add toolchain/gcc/initial ""; fi
sort -o "$W/sums" -k2 "$W/sums"

# --- the list
# where <folder> <package>: the source of one that has no archive of its own
where() {
	local commit
	case $1 in
	package/kernel/linux) echo "${SEEN[target/linux]}" ;;
	package/libs/toolchain)
		case $2 in libgcc* | libatomic*) echo "$COMPILER$NOT_HERE" ;; *) echo "$C_LIBRARY$NOT_HERE" ;; esac ;;
	package/feeds/*)
		commit=${1#package/feeds/}; commit=${commit%%/*}
		echo "git: $commit, $(cd "$TREE/$1" && pwd -P | sed "s|^$TREE/feeds/$commit/||")" ;;
	*) if [ -L "$TREE/$1" ]; then echo "git: DTTOS-wrt-main, packages/${1##*/}"; else echo "git: openwrt, $1"; fi ;;
	esac
}
{
	echo "The source archives of the image $RELEASE"
	echo
	echo "Each archive was checked against the sum in OpenWrt's makefiles. To build from them put"
	echo "them into the folder dl/ of the OpenWrt tree. The patches and the build files are in git:"
	echo
	base=$HEAD
	[ "$(git -C "$TREE" rev-parse --is-shallow-repository)" != true ] || base=$(git -C "$TREE" rev-list --max-parents=0 HEAD | tail -n 1)
	echo "  openwrt    $base"
	sed -nE 's/^src-git(-full)? ([^ ]+) ([^ ^]+)\^([0-9a-f]+).*/\2 \4 \3/p' "$TREE/feeds.conf" |
		while read -r name commit url; do printf '  %-10s %s %s\n' "$name" "$commit" "$url"; done
	echo "  the patches on top of openwrt and the feeds, and our packages: the repository of this"
	echo "  release and DTTOS-wrt-main, at the commit in parent.lock"
	echo
	echo "Packages in the image, and their source"
	echo
	while IFS=$'\t' read -r name version origin; do
		f=$(folder "$origin") a=${SEEN[$(folder "$origin")]}
		[ "$a" != - ] || a=$(where "$f" "$name")
		printf '%-32s %-34s %s\n' "$name" "$version" "$a"
	done < "$W/packages"
	echo
	echo "Packages that those are built with. They are not in the image, but parts of them can be"
	echo "inside a program"
	echo
	[ ! -f "$W/built-with" ] || while IFS=$'\t' read -r name from a; do printf '%-32s %-34s %s\n' "$name" "for $from" "$a"; done < "$W/built-with"
} > "$W/LIST.txt"
! grep -E ' +-$' "$W/LIST.txt" || die "no source is known for these packages"

NAME=$(basename "$OUT" .tar)
cp "$W/sums" "$W/SHA256SUMS"
cut -c67- "$W/sums" > "$W/files"
tar -cf "$OUT.part" --owner=0 --group=0 --numeric-owner --mode=0644 --mtime="@$(git -C "$TREE" log -1 --format=%ct)" \
	--transform "s,^,$NAME/," -C "$W" LIST.txt SHA256SUMS -C "$TREE/dl" --verbatim-files-from -T "$W/files"
mv "$OUT.part" "$OUT"
echo "$OUT: $(wc -l < "$W/files") archives for $(wc -l < "$W/packages") packages, $(($(stat -c %s "$OUT") / 1000000)) MB"
