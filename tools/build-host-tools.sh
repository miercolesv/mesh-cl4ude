#!/bin/sh
# Build the host tools the test suite and package build need: OpenWrt's
# libubox and uci, ucode at the OpenWrt 25.12.6 pin with the uci, socket and
# digest modules, and apk-tools v3. Installs into $PREFIX (default /opt/mesh-host).
#
# Debian/Ubuntu packages: build-essential cmake meson ninja-build pkg-config
#   libjson-c-dev libssl-dev zlib1g-dev libzstd-dev libmd-dev fakeroot git
#
# Afterwards:
#   export PATH=$PREFIX/bin:$PATH LD_LIBRARY_PATH=$PREFIX/lib UCLIB=$PREFIX/lib/ucode
set -eu

PREFIX=${PREFIX:-/opt/mesh-host}
SRC=${SRC:-$PREFIX/src}
UCODE_REV=${UCODE_REV:-85922056ef7abeace3cca3ab28bc1ac2d88e31b1}
APK_TAG=${APK_TAG:-v3.0.8}

mkdir -p "$SRC" "$PREFIX"
fetch() { # url dir [ref]
	[ -d "$SRC/$2/.git" ] || git clone -q "$1" "$SRC/$2"
	[ -z "${3:-}" ] || git -C "$SRC/$2" checkout -q "$3"
}
cmake_build() { # dir extra-args...
	d=$1; shift
	cmake -S "$SRC/$d" -B "$SRC/$d/build" -DCMAKE_INSTALL_PREFIX="$PREFIX" \
		-DCMAKE_PREFIX_PATH="$PREFIX" -DCMAKE_INSTALL_RPATH="$PREFIX/lib" \
		-DBUILD_LUA=OFF -DBUILD_EXAMPLES=OFF "$@" >/dev/null
	cmake --build "$SRC/$d/build" -j"$(nproc)" >/dev/null
	cmake --install "$SRC/$d/build" >/dev/null
}

fetch https://github.com/openwrt/libubox.git libubox
fetch https://github.com/openwrt/uci.git uci
fetch https://github.com/jow-/ucode.git ucode "$UCODE_REV"
cmake_build libubox
cmake_build uci
# ubus and nl80211 are mocked in the tests; the router provides the real ones.
cmake_build ucode -DUBUS_SUPPORT=OFF -DUCI_SUPPORT=ON -DULOOP_SUPPORT=OFF \
	-DRTNL_SUPPORT=OFF -DNL80211_SUPPORT=OFF -DDIGEST_SUPPORT=ON -DSOCKET_SUPPORT=ON

if [ ! -x "$PREFIX/bin/apk" ]; then
	fetch https://github.com/alpinelinux/apk-tools.git apk-tools "$APK_TAG"
	cd "$SRC/apk-tools"
	meson setup build -Ddocs=disabled -Dlua=disabled -Dhelp=disabled \
		-Dtests=disabled -Dpython=disabled -Ddefault_library=static >/dev/null
	ninja -C build >/dev/null
	install -m 0755 build/src/apk "$PREFIX/bin/apk"
fi
"$PREFIX/bin/ucode" -e 'require("uci"); require("socket"); require("digest");' \
	-L "$PREFIX/lib/ucode/*.so"
echo "host tools in $PREFIX"
