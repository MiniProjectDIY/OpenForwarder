#!/bin/sh
# Run the host test suites.
#
#   tests/run.sh [master|25.12|all]     default: master
#
# Builds the pinned OpenWrt userspace on first use (tests/host/build-deps.sh),
# then runs: static checks, PDU unit tests, end-to-end daemon tests.
# The LuCI browser test is separate (tests/ui/run.sh, needs root).
set -eu

REPO=$(cd "$(dirname "$0")/.." && pwd)
cd "$REPO"

VARIANTS=${1:-master}
[ "$VARIANTS" = all ] && VARIANTS="master 25.12"

fail=0

echo "== static checks"
sh scripts/check-version.sh || fail=1

if command -v shfmt >/dev/null 2>&1; then
	# the OpenWrt SDK CI rejects init scripts that are not shfmt -sr -s clean
	shfmt -d -sr -s smsforward/files/smsforward.init || { echo "init script not shfmt clean"; fail=1; }
fi

if command -v node >/dev/null 2>&1; then
	for js in luci-app-smsforward/htdocs/luci-static/resources/view/smsforward/*.js; do
		# LuCI views are function bodies ending in a top-level "return"
		{ echo '(function() {'; cat "$js"; echo '});'; } > "${TMPDIR:-/tmp}/smsf-check.js"
		node --check "${TMPDIR:-/tmp}/smsf-check.js" || { echo "syntax error in $js"; fail=1; }
	done
fi

for v in $VARIANTS; do
	HOST=$REPO/tests/.host/$v
	export SMSF_HOST=$HOST
	[ -x "$HOST/bin/ucode" ] || sh tests/host/build-deps.sh "$v"

	export LD_LIBRARY_PATH=$HOST/lib
	W=$REPO/tests/.work/unit-$v
	rm -rf "$W"
	mkdir -p "$W/ucode-lib"
	ln -s "$REPO/smsforward/files/ucode" "$W/ucode-lib/smsforward"

	echo "== [$v] compile check"
	"$HOST/bin/ucode" -S -L "$HOST/lib/ucode" -L "$W/ucode-lib" -c -o /dev/null \
		smsforward/files/smsforwardd || fail=1

	echo "== [$v] PDU unit tests"
	python3 tests/unit/gen_vectors.py "$W/vectors.json"
	"$HOST/bin/ucode" -L "$HOST/lib/ucode" -L "$W/ucode-lib" \
		tests/unit/test_pdu.uc "$W/vectors.json" || fail=1

	echo "== [$v] end-to-end tests"
	SMSF_WORK=$REPO/tests/.work/e2e-$v python3 tests/e2e/e2e.py || fail=1
done

[ "$fail" = 0 ] && echo "ALL SUITES PASSED" || echo "SOME SUITES FAILED"
exit "$fail"
