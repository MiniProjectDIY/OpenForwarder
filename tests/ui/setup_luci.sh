#!/bin/sh
# Install a minimal LuCI (luci-base, bootstrap theme, admin menus) plus this
# app into the *system* paths LuCI hard-codes (/www, /usr/share/ucode/luci,
# /usr/share/luci/menu.d, /usr/lib/lua/luci/i18n, /etc/config).
#
# Needs root. Meant for a throw-away container or CI runner - do not run it on
# a workstation you care about.
set -eu

REPO=$(cd "$(dirname "$0")/../.." && pwd)
P=${SMSF_HOST:-$REPO/tests/.host/master}
L=$P/luci
A=$REPO/luci-app-smsforward

[ -f "$P/lib/ucode/luci/core.so" ] || { echo "run tests/host/build-deps.sh master --ui first" >&2; exit 1; }

mkdir -p /usr/share/ucode/luci /www /usr/share/luci/menu.d /usr/share/rpcd/acl.d \
	/usr/share/rpcd/ucode /usr/lib/lua/luci/i18n /etc/config /var/run/ubus /var/run/rpcd \
	"$P/share/ucode" "$P/share"

# luci-base
cp -r "$L"/modules/luci-base/ucode/* /usr/share/ucode/luci/
echo "export const revision = 'test', branch = 'LuCI Master';" > /usr/share/ucode/luci/version.uc
cp -r "$L"/modules/luci-base/htdocs/* /www/
cp -r "$L"/modules/luci-base/root/www/* /www/ 2>/dev/null || true
cp "$L"/modules/luci-base/root/usr/share/luci/menu.d/* /usr/share/luci/menu.d/
cp "$L"/modules/luci-base/root/usr/share/rpcd/acl.d/* /usr/share/rpcd/acl.d/
cp -r "$L"/modules/luci-base/root/usr/share/rpcd/ucode/* /usr/share/rpcd/ucode/
cp "$L"/modules/luci-base/root/etc/config/luci /etc/config/luci

# admin menu skeleton (Status / System / Services)
for m in luci-mod-admin-full luci-mod-system luci-mod-status; do
	d=$L/modules/$m
	[ -d "$d/root/usr/share/luci/menu.d" ] && cp "$d"/root/usr/share/luci/menu.d/* /usr/share/luci/menu.d/
	[ -d "$d/root/usr/share/rpcd/acl.d" ] && cp "$d"/root/usr/share/rpcd/acl.d/* /usr/share/rpcd/acl.d/
	[ -d "$d/htdocs" ] && cp -r "$d"/htdocs/* /www/
done

# bootstrap theme
T=$L/themes/luci-theme-bootstrap
mkdir -p /usr/share/ucode/luci/template/themes
cp -r "$T"/ucode/template/themes/* /usr/share/ucode/luci/template/themes/
cp -r "$T"/htdocs/* /www/

# the host ucode / rpcd were built with prefix $P: point their data dirs at /usr
ln -sfn /usr/share/ucode/luci "$P/share/ucode/luci"
ln -sfn /usr/share/rpcd "$P/share/rpcd"

# shipped by the rpcd package on OpenWrt
cat > /usr/share/rpcd/acl.d/unauthenticated.json <<'EOF'
{ "unauthenticated": { "description": "Access controls for unauthenticated requests", "read": { "ubus": { "session": [ "access", "login" ] } } } }
EOF

# Chinese base translation, offered as a selectable language
"$P/bin/po2lmo" "$L/modules/luci-base/po/zh_Hans/base.po" /usr/lib/lua/luci/i18n/base.zh-cn.lmo
LD_LIBRARY_PATH=$P/lib "$P/bin/uci" set luci.main.mediaurlbase='/luci-static/bootstrap'
LD_LIBRARY_PATH=$P/lib "$P/bin/uci" set luci.languages.zh_cn='简体中文 (Simplified Chinese)'
LD_LIBRARY_PATH=$P/lib "$P/bin/uci" commit luci

# login root / test
PW=$(openssl passwd -1 test)
cat > /etc/config/rpcd <<EOF
config rpcd
	option socket /var/run/ubus/ubus.sock
	option timeout 30

config login
	option username 'root'
	option password '$PW'
	list read '*'
	list write '*'
EOF

sh "$(dirname "$0")/install_app.sh"
echo "LuCI test stack installed"
