#!/bin/sh
# Build an offline install bundle that needs no OpenWrt SDK:
#   dist/smsforward-<version>.tar.gz
#     smsforward-<version>/install.sh
#     smsforward-<version>/root/...     (files at their installed paths)
#
# On the router: tar xzf smsforward-*.tar.gz && sh smsforward-*/install.sh
set -eu

REPO=$(cd "$(dirname "$0")/.." && pwd)
cd "$REPO"

V=$(sh scripts/check-version.sh | sed 's/^version //')
P=${SMSF_HOST:-$REPO/tests/.host/master}
[ -x "$P/bin/po2lmo" ] || sh tests/host/build-deps.sh master

B=dist/smsforward-$V
R=$B/root
rm -rf "$B" "dist/smsforward-$V.tar.gz"
mkdir -p "$R/usr/sbin" "$R/usr/share/ucode/smsforward" "$R/etc/init.d" "$R/etc/config" \
	"$R/lib/upgrade/keep.d" "$R/www/luci-static/resources/view/smsforward" \
	"$R/usr/share/luci/menu.d" "$R/usr/share/rpcd/acl.d" "$R/usr/lib/lua/luci/i18n"

# smsforward (backend)
F=smsforward/files
cp "$F/smsforwardd" "$R/usr/sbin/smsforwardd"
cp "$F"/ucode/*.uc "$R/usr/share/ucode/smsforward/"
cp "$F/smsforward.init" "$R/etc/init.d/smsforward"
cp "$F/smsforward.config" "$R/etc/config/smsforward"
cp "$F/smsforward.keep" "$R/lib/upgrade/keep.d/smsforward"
chmod 0755 "$R/usr/sbin/smsforwardd" "$R/etc/init.d/smsforward"
chmod 0600 "$R/etc/config/smsforward"

# luci-app-smsforward (web interface) + Chinese translation
A=luci-app-smsforward
cp "$A"/htdocs/luci-static/resources/view/smsforward/*.js "$R/www/luci-static/resources/view/smsforward/"
cp "$A"/root/usr/share/luci/menu.d/*.json "$R/usr/share/luci/menu.d/"
cp "$A"/root/usr/share/rpcd/acl.d/*.json "$R/usr/share/rpcd/acl.d/"
"$P/bin/po2lmo" "$A/po/zh_Hans/smsforward.po" "$R/usr/lib/lua/luci/i18n/smsforward.zh-cn.lmo"

cp scripts/install.sh "$B/install.sh"
chmod 0755 "$B/install.sh"
echo "$V" > "$B/VERSION"

tar --owner=0 --group=0 -czf "dist/smsforward-$V.tar.gz" -C dist "smsforward-$V"
echo "dist/smsforward-$V.tar.gz"
