#!/bin/sh
# Set a new version everywhere it is recorded and reset PKG_RELEASE to 1.
#
#   scripts/bump-version.sh 1.1.0
set -eu
cd "$(dirname "$0")/.."

v=${1:?usage: $0 X.Y.Z}
echo "$v" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || { echo "version must look like 1.2.3" >&2; exit 1; }

for mk in smsforward/Makefile luci-app-smsforward/Makefile; do
	sed -i -e "s/^PKG_VERSION:=.*/PKG_VERSION:=$v/" -e "s/^PKG_RELEASE:=.*/PKG_RELEASE:=1/" "$mk"
done
sed -i "s/^const VERSION = '.*';/const VERSION = '$v';/" smsforward/files/smsforwardd

sh scripts/check-version.sh
echo "now add a section for $v to CHANGELOG.md"
