#!/usr/bin/env bash
# tools/release-sources.sh on a made-up OpenWrt tree and image: what goes into the tar,
# and what it refuses. Needs mksquashfs, unsquashfs, make and git. No network.
set -u
export LC_ALL=C
TOOL=$(realpath "$(dirname "$0")/../tools/release-sources.sh")
W=$(mktemp -d) && trap 'rm -rf "$W"' EXIT && cd "$W" || exit 2
FAILED=0
is() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: '$2', wanted '$3'"; FAILED=1; fi; }

T=$W/tree
mkdir -p $T/{dl,scripts,tmp,bin/targets/x/y,feeds/web/apps/page,package/feeds/web,toolchain/{musl,gcc/initial},target/linux} parent/packages/ours root/{lib/apk/db,etc}
ln -s ../../../feeds/web/apps/page $T/package/feeds/web/page
ln -s ../../parent/packages/ours $T/package/ours
# package <folder> <archive>...: a makefile that downloads them as OpenWrt's do
package() {
	local d=$T/$1 f sum; mkdir -p "$d"; shift
	printf 'download:\n' > "$d/Makefile"
	for f; do
		[ -f "$T/dl/$f" ] || echo "$f" > "$T/dl/$f"
		sum=$(sha256sum < "$T/dl/$f")
		printf 'download: $(TOPDIR)/dl/%s\n$(TOPDIR)/dl/%s:\n\tflock x -c '"'"'$(TOPDIR)/scripts/download.pl "$(TOPDIR)/dl" "%s" "%s" "" "https://example.net/"'"'"'\n\ttouch $(TOPDIR)/written\n' \
			"$f" "$f" "$f" "${sum%% *}" >> "$d/Makefile"
	done
}
package package/libs/lib lib-2.tar.gz
package package/net/shares shares-1.tar.gz
package package/libs/static static-1.tar.gz
package package/libs/deeper deeper-1.tar.gz
package package/libs/off off-1.tar.gz
package package/utils/tool tool-1.tar.gz
package package/kernel/linux
package package/kernel/wifi wifi-1.tar.gz broadcom-wl-4.tar.bz2
package package/libs/toolchain
package package/ours ours-1.tar.gz second-1.tar.gz
package package/feeds/web/page
package target/linux linux-6.18.1.tar.xz
package toolchain/musl musl-1.tar.gz
package toolchain/gcc/initial gcc-1.tar.xz
echo old > $T/dl/lib-1.tar.gz
echo CONFIG_ON=y > $T/.config
echo "src-git web https://example.net/web.git^0123456789abcdef0123456789abcdef01234567" > $T/feeds.conf
# info <folder> <package> <build-depends> <depends>
info() { printf 'Source-Makefile: %s/Makefile\n%s\nPackage: %s\nDepends: %s\n@@\n\n' "$1" "${3:+Build-Depends: $3}" "$2" "$4"; }
{
	info package/libs/lib lib "" "+libc"
	info package/net/shares shares-server "static OFF:off tool/host" "+libc +lib"
	info package/libs/static static-core "" "+libc +ON:deeper +OFF:off @TARGET_x +kmod-x"
	info package/libs/deeper deeper "" "+static-core"
	info package/libs/off off "" ""
	info package/utils/tool tool "" ""
	info package/ours ours "" "+lib"
	info package/feeds/web/page page "tool/host" "+lib"
} > $T/tmp/.packageinfo
git -C $T init -q; echo 'dl/' > $T/.gitignore; git -C $T add -A
git -C $T -c user.name=t -c user.email=t@example.net commit -qm x
REV=$(git -C $T rev-parse --short HEAD)

# image <kernel> <revision>: root.sq, and the tree's list of what it has put into its last image
image() {
	printf 'P:%s\nV:%s\no:%s\n\n' lib2 2-r1 feeds/base/libs/lib shares-server 1-r1 feeds/base/net/shares \
		kernel "$1~abc-r1" feeds/base/kernel/linux kmod-wifi "$1.1-r1" feeds/base/kernel/wifi libc 1-r1 feeds/base/libs/toolchain \
		libgcc1 1-r1 feeds/base/libs/toolchain page 1-r1 feeds/web/apps/page ours 1-r1 /somewhere/parent/packages/ours > root/lib/apk/db/installed
	awk '/^P:/ { p = substr($0, 3) } /^V:/ { print p " - " substr($0, 3) }' root/lib/apk/db/installed > $T/bin/targets/x/y/a.manifest
	echo "DISTRIB_REVISION='r0-$2'" > root/etc/openwrt_release
	echo RELEASE=v1 > root/etc/g2425g-release
	rm -f root.sq; mksquashfs root root.sq -quiet -no-progress >/dev/null 2>&1
}
# refuse <what> <text>
refuse() {
	rm -f out.tar
	if out=$("$TOOL" $T root.sq out.tar 2>&1); then echo "FAIL  $1: not refused"; FAILED=1; return; fi
	grep -qF -- "$2" <<<"$out" && [ ! -e out.tar ] && [ ! -e out.tar.part ] && echo "ok    refused: $1" || { echo "FAIL  $1: $out"; FAILED=1; }
}

image 6.18.1 "$REV"
"$TOOL" $T root.sq out.tar > log 2>&1; is "it ends well" "$?: $(tail -n 1 log | sed 's|.*tar: ||')" "0: 8 archives for 8 packages, 0 MB"
is "what is in the tar" "$(tar -tf out.tar | sort | xargs)" \
	"$(printf 'out/%s\n' LIST.txt SHA256SUMS deeper-1.tar.gz lib-2.tar.gz linux-6.18.1.tar.xz ours-1.tar.gz second-1.tar.gz shares-1.tar.gz static-1.tar.gz wifi-1.tar.gz | sort | xargs)"
tar -xf out.tar; (cd out && sha256sum --quiet -c SHA256SUMS); is "their sums" $? 0
is "nothing was written into the tree" "$(git -C $T status --short)$(ls $T/written 2>/dev/null)" "?? bin/"
of() { sed -n "s/^$1  *[^ ]*  *//p" out/LIST.txt; }
is "list: a library with another name than its package" "$(of lib2)" "lib-2.tar.gz"
is "list: the kernel" "$(of kernel)" "linux-6.18.1.tar.xz"
is "list: from the toolchain" "$(of libc), $(of libgcc1)" "musl-1.tar.gz (not in this tar), gcc-1.tar.xz (not in this tar)"
is "list: from a feed" "$(of page)" "git: web, apps/page"
is "list: two archives" "$(of ours)" "ours-1.tar.gz second-1.tar.gz"
is "list: inside a program" "$(grep -c '^static  *for shares  *static-1.tar.gz$' out/LIST.txt) $(grep -c '^deeper  *for static ' out/LIST.txt)" "1 1"
is "list: the feed's commit" "$(grep -c 'web  *0123456789abcdef0123456789abcdef01234567 https://example.net/web.git' out/LIST.txt)" 1
"$TOOL" --toolchain $T root.sq more.tar >/dev/null 2>&1; is "with the toolchain" "$(tar -tf more.tar | grep -cE '/(musl|gcc)-1')" 2

mv $T/dl/static-1.tar.gz kept; refuse "an archive is missing" "has no static-1.tar.gz"; mv kept $T/dl/static-1.tar.gz
cp $T/dl/lib-2.tar.gz kept; echo x >> $T/dl/lib-2.tar.gz; refuse "an archive has changed" "lib-2.tar.gz is not what OpenWrt asks for"; mv kept $T/dl/lib-2.tar.gz
cp $T/package/libs/lib/Makefile kept; sed -i -E 's/"[0-9a-f]{64}"/"skip"/' $T/package/libs/lib/Makefile
refuse "an archive nobody has a sum for" "no checksum for lib-2.tar.gz"; mv kept $T/package/libs/lib/Makefile
mv $T/package/net/shares kept; refuse "a package the tree does not have" "has no package/net/shares/Makefile"; mv kept $T/package/net/shares
cp $T/package/net/shares/Makefile kept; echo '$(error broken)' > $T/package/net/shares/Makefile
refuse "a makefile that does not work" "make does not say"; mv kept $T/package/net/shares/Makefile
echo "more - 1" >> $T/bin/targets/x/y/a.manifest; refuse "another image of the same tree" "had other packages"
image 6.18.2 "$REV"; refuse "another kernel" "the image has Linux 6.18.2"
image 6.18.1 1234567; refuse "an image from another tree" "the image is from OpenWrt '1234567'"
rm -r root/lib; rm root.sq; mksquashfs root root.sq -quiet -no-progress >/dev/null 2>&1; refuse "an image without a list" "has no /lib/apk/db/installed"
[ $FAILED = 0 ] && echo "All passed." || echo "SOMETHING FAILED."
exit $FAILED
