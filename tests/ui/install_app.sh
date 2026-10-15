#!/bin/sh
# Copy the current working tree of luci-app-smsforward into the test stack.
set -eu

REPO=$(cd "$(dirname "$0")/../.." && pwd)
P=${SMSF_HOST:-$REPO/tests/.host/master}
A=$REPO/luci-app-smsforward

cp -r "$A"/htdocs/* /www/
cp "$A"/root/usr/share/luci/menu.d/* /usr/share/luci/menu.d/
cp "$A"/root/usr/share/rpcd/acl.d/* /usr/share/rpcd/acl.d/
"$P/bin/po2lmo" "$A/po/zh_Hans/smsforward.po" /usr/lib/lua/luci/i18n/smsforward.zh-cn.lmo
rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache
