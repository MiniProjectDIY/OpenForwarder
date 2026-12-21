#!/bin/sh
# Build the OpenWrt userspace pieces the tests need, natively on a Linux host.
#
#   tests/host/build-deps.sh [master|25.12] [--ui]
#
# Installs into tests/.host/<variant>/ (gitignored):
#   always : libubox, uci, ubus(+ubusd), ucode (+fs io uci ubus uloop log),
#            uclient-fetch, po2lmo, luci build/i18n-scan.pl
#   --ui   : additionally rpcd, uhttpd, lucihttp, luci core.so, ucode html
#
# Needs: git cmake make gcc pkg-config libjson-c-dev (and libcrypt-dev for --ui)
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
TESTS=$(dirname "$HERE")
. "$HERE/versions.env"

VARIANT=${1:-master}
UI=0
[ "${2:-}" = "--ui" ] && UI=1

case "$VARIANT" in
	master) UCODE=$UCODE_master ;;
	25.12) UCODE=$UCODE_25_12 ;;
	*) echo "unknown variant $VARIANT (master|25.12)" >&2; exit 1 ;;
esac

P=${SMSF_HOST:-$TESTS/.host/$VARIANT}
SRC=$TESTS/.host/src
mkdir -p "$P" "$SRC"
P=$(cd "$P" && pwd)
LOG=$P/build.log
: > "$LOG"

JOBS=$(nproc 2>/dev/null || echo 4)
RPATH="-L$P/lib -Wl,-rpath,$P/lib"

# fetch <dir-name> <github repo> <sha>
fetch() {
	d=$SRC/$1-$3
	if [ ! -d "$d/.git" ]; then
		rm -rf "$d"
		mkdir -p "$d"
		git -C "$d" init -q
		git -C "$d" remote add origin "https://github.com/$2.git"
		git -C "$d" fetch -q --depth 1 origin "$3"
		git -C "$d" checkout -q FETCH_HEAD
	fi
	echo "$d"
}

cmake_build() {
	name=$1; dir=$2; shift 2
	echo "  building $name"
	rm -rf "$dir/build-$VARIANT"
	cmake -S "$dir" -B "$dir/build-$VARIANT" \
		-DCMAKE_INSTALL_PREFIX="$P" -DCMAKE_PREFIX_PATH="$P" \
		-DCMAKE_BUILD_TYPE=Release \
		-DCMAKE_C_FLAGS="-I$P/include" \
		-DCMAKE_EXE_LINKER_FLAGS="$RPATH" \
		-DCMAKE_SHARED_LINKER_FLAGS="$RPATH" \
		-DCMAKE_MODULE_LINKER_FLAGS="$RPATH" \
		"$@" >>"$LOG" 2>&1
	make -C "$dir/build-$VARIANT" -j"$JOBS" install >>"$LOG" 2>&1 || {
		echo "build of $name failed, see $LOG:" >&2
		tail -n 40 "$LOG" >&2
		exit 1
	}
}

echo "host deps for ucode $VARIANT -> $P"

cmake_build libubox "$(fetch libubox openwrt/libubox "$LIBUBOX")" -DBUILD_LUA=OFF -DBUILD_EXAMPLES=OFF
cmake_build uci "$(fetch uci openwrt/uci "$UCI")" -DBUILD_LUA=OFF
UB=$(fetch ubus openwrt/ubus "$UBUS")
# allow non-root host tests to publish objects on their own private ubusd
git -C "$UB" checkout -q -- ubusd_acl.c
sed -i 's/!cl->uid/(cl->uid == 0 || cl->uid == (int)getuid())/' "$UB/ubusd_acl.c"
cmake_build ubus "$UB" -DBUILD_LUA=OFF -DBUILD_EXAMPLES=OFF
UC=$(fetch ucode jow-/ucode "$UCODE")
# ucode 25.12 predates const-pointer fixes needed by glibc 2.43+ with -Werror
git -C "$UC" checkout -q -- CMakeLists.txt
sed -i '/^[[:space:]]*-Werror$/d' "$UC/CMakeLists.txt"
cmake_build ucode "$UC" \
	-DUBUS_SUPPORT=ON -DUCI_SUPPORT=ON -DULOOP_SUPPORT=ON \
	-DRTNL_SUPPORT=OFF -DNL80211_SUPPORT=OFF -DZLIB_SUPPORT=OFF \
	-DDIGEST_SUPPORT=OFF -DDEBUG_SUPPORT=OFF -DRESOLV_SUPPORT=OFF

# uclient only needs the ustream-ssl header (TLS is loaded at runtime)
SSL=$(fetch ustream-ssl openwrt/ustream-ssl "$USTREAM_SSL")
mkdir -p "$P/include/libubox"
cp "$SSL/ustream-ssl.h" "$P/include/libubox/"
cmake_build uclient "$(fetch uclient openwrt/uclient "$UCLIENT")" -DBUILD_LUA=OFF -Dubox_include_dir="$P/include"

# luci: po2lmo (offline bundle, translations) and i18n-scan.pl
L=$(fetch luci openwrt/luci "$LUCI")
echo "  building po2lmo"
rm -rf "$P/luci-base-src"
cp -r "$L/modules/luci-base/src" "$P/luci-base-src"
make -C "$P/luci-base-src" po2lmo >>"$LOG" 2>&1
cp "$P/luci-base-src/po2lmo" "$P/bin/"
ln -sfn "$L" "$P/luci"

if [ "$UI" = 1 ]; then
	cmake_build rpcd "$(fetch rpcd openwrt/rpcd "$RPCD")" -DIWINFO_SUPPORT=OFF
	cmake_build uhttpd "$(fetch uhttpd openwrt/uhttpd "$UHTTPD")" -DTLS_SUPPORT=OFF -DLUA_SUPPORT=OFF

	LH=$(fetch lucihttp jow-/lucihttp "$LUCIHTTP")
	(cd "$LH" && git apply --check "$L/contrib/package/lucihttp/patches/001-cmake.patch" 2>/dev/null &&
		git apply "$L/contrib/package/lucihttp/patches/001-cmake.patch") || true
	cmake_build lucihttp "$LH" -DBUILD_LUA=OFF -DBUILD_UCODE=ON -DBUILD_TESTS=OFF

	echo "  building luci core.so and ucode html module"
	make -C "$P/luci-base-src" core.so CPPFLAGS="-I$P/include" FPIC=-fPIC LDFLAGS="-L$P/lib" >>"$LOG" 2>&1
	mkdir -p "$P/lib/ucode/luci"
	cp "$P/luci-base-src/core.so" "$P/lib/ucode/luci/"
	cc -shared -fPIC -I"$P/include" -o "$P/lib/ucode/html.so" \
		"$L/contrib/package/ucode-mod-html/src/html.c" >>"$LOG" 2>&1
fi

echo "done: $P"
