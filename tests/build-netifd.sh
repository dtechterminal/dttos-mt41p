#!/bin/bash
# netifd, ubusd and ubus of a built OpenWrt tree, built for this PC: the second
# argument of tests/lan.sh.
#
#   tests/build-netifd.sh openwrt <new directory>
set -euo pipefail

src=$(echo "$1"/build_dir/target-*/)
mkdir "$2"
out=$(realpath "$2")
flags="-I$out/include -Wno-error"
link=-L$out/lib
export PKG_CONFIG_PATH=$out/lib/pkgconfig

# the order in which they need each other
for lib in libnl-tiny libubox uci ubus ucode udebug netifd; do
	from=$(echo "$src$lib"-[0-9]*)
	# without the build files of the router's own build
	mkdir -p "$out/src/$lib"
	tar -C "$from" --exclude=CMakeCache.txt --exclude=CMakeFiles --exclude=ipkg-\* --exclude=.pkgdir -c . | tar -x -C "$out/src/$lib"
	cmake -S "$out/src/$lib" -B "$out/obj/$lib" \
		-DCMAKE_INSTALL_PREFIX="$out" -DCMAKE_PREFIX_PATH="$out" -DCMAKE_INSTALL_LIBDIR=lib \
		-DCMAKE_C_FLAGS="$flags" -DCMAKE_EXE_LINKER_FLAGS="$link" \
		-DCMAKE_SHARED_LINKER_FLAGS="$link" -DCMAKE_MODULE_LINKER_FLAGS="$link" \
		-DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DBUILD_LUA=OFF -DBUILD_EXAMPLES=OFF -DBUILD_STATIC=OFF \
		-DNL80211_SUPPORT=OFF -DRTNL_SUPPORT=OFF -DDIGEST_SUPPORT=OFF -DZLIB_SUPPORT=OFF -DFFI_SUPPORT=OFF \
		> "$out/$lib.log" 2>&1 &&
	cmake --build "$out/obj/$lib" -j4 >> "$out/$lib.log" 2>&1 &&
	cmake --install "$out/obj/$lib" >> "$out/$lib.log" 2>&1 ||
		{ echo "$lib: see $out/$lib.log"; exit 1; }
done
ls "$out"/sbin/netifd "$out"/sbin/ubusd "$out"/bin/ubus
