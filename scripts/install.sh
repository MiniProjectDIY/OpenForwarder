#!/bin/sh
# Install smsforward + luci-app-smsforward from an offline bundle
# (built by scripts/make-bundle.sh). Run on the router:
#
#   sh install.sh            install or update
#   sh install.sh uninstall  remove (keeps /etc/config/smsforward and the messages)
#
# Prefer the .apk packages when you can; this is for routers without them.
set -eu
cd "$(dirname "$0")"

# DESTDIR: install into another root (testing); skips packages and services
D=${DESTDIR:-}

DEPS="ucode ucode-mod-fs ucode-mod-io ucode-mod-uci ucode-mod-ubus ucode-mod-uloop coreutils-stty uclient-fetch ca-bundle"
FILES=$(cd root && find . -type f | sed 's#^\.##')

refresh_luci() {
	rm -f /tmp/luci-indexcache* 2>/dev/null || true
	rm -rf /tmp/luci-modulecache 2>/dev/null || true
	/etc/init.d/rpcd reload 2>/dev/null || true
}

service() {
	[ -z "$D" ] || return 0
	/etc/init.d/smsforward "$1" 2>/dev/null || true
}

if [ "${1:-}" = "uninstall" ]; then
	service stop
	service disable
	for f in $FILES; do
		[ "$f" = /etc/config/smsforward ] || rm -f "$D$f"
	done
	rmdir "$D/usr/share/ucode/smsforward" "$D/www/luci-static/resources/view/smsforward" 2>/dev/null || true
	[ -n "$D" ] || refresh_luci
	echo "Removed. /etc/config/smsforward and /etc/smsforward/ were kept."
	exit 0
fi

missing=""
for p in $DEPS; do
	if command -v apk >/dev/null 2>&1; then
		apk info -e "$p" >/dev/null 2>&1 || missing="$missing $p"
	else
		opkg status "$p" 2>/dev/null | grep -q '^Status:.* installed' || missing="$missing $p"
	fi
done

if [ -n "$missing" ] && [ -z "$D" ]; then
	echo "Installing dependencies:$missing"
	if command -v apk >/dev/null 2>&1; then
		apk update && apk add $missing
	else
		opkg update && opkg install $missing
	fi
fi

service stop

for f in $FILES; do
	# never overwrite an existing configuration
	[ "$f" = /etc/config/smsforward ] && [ -f "$D$f" ] && continue
	mkdir -p "$(dirname "$D$f")"
	cp -p "root$f" "$D$f"
done

# leftovers of 1.0.0 - 1.0.2 manual installs
rm -f "$D/lib/upgrade/keep.d/luci-app-smsforward"

if [ -z "$D" ]; then
	refresh_luci
	/etc/init.d/smsforward enable
	/etc/init.d/smsforward restart
fi

echo "Installed $(cat VERSION 2>/dev/null). LuCI: Services -> SMS Forwarding -> Settings."
