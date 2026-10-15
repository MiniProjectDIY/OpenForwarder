#!/bin/sh
# Verify that the version is the same in both package Makefiles and the daemon.
set -eu
cd "$(dirname "$0")/.."

a=$(sed -n 's/^PKG_VERSION:=//p' smsforward/Makefile)
b=$(sed -n 's/^PKG_VERSION:=//p' luci-app-smsforward/Makefile)
c=$(sed -n "s/^const VERSION = '\(.*\)';/\1/p" smsforward/files/smsforwardd)

if [ -z "$a" ] || [ "$a" != "$b" ] || [ "$a" != "$c" ]; then
	echo "version mismatch: smsforward/Makefile=$a luci-app-smsforward/Makefile=$b smsforwardd=$c" >&2
	exit 1
fi

echo "version $a"
