#!/bin/sh
# Browser test of the LuCI pages against a real LuCI/rpcd/uhttpd stack.
#
#   sudo tests/ui/run.sh [zh-CN|en-US]
#
# Needs root (LuCI uses fixed system paths), python3-playwright with Chromium.
# Run it in a container or CI runner. Screenshots end up in tests/.work/ui/shots.
set -eu

REPO=$(cd "$(dirname "$0")/../.." && pwd)
export SMSF_HOST=${SMSF_HOST:-$REPO/tests/.host/master}

[ "$(id -u)" = 0 ] || { echo "needs root (installs LuCI into system paths)" >&2; exit 1; }
[ -f "$SMSF_HOST/lib/ucode/luci/core.so" ] || sh "$REPO/tests/host/build-deps.sh" master --ui

sh "$REPO/tests/ui/setup_luci.sh"

rc=0
for loc in ${1:-zh-CN en-US}; do
	sh "$REPO/tests/ui/stack.sh" start
	python3 "$REPO/tests/ui/ui_test.py" "$loc" || rc=1
	sh "$REPO/tests/ui/stack.sh" stop
done
chmod -R a+rX "${SMSF_WORK:-$REPO/tests/.work/ui}" 2>/dev/null || true
exit $rc
