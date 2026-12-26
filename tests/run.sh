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

if [ -x "$REPO/tests/.host/master/bin/po2lmo" ]; then
	echo "== ipk packaging check"
	DIST="$REPO/tests/.work/dist"
	rm -rf "$DIST"
	if SMSF_HOST="$REPO/tests/.host/master" DIST_DIR="$DIST" sh scripts/make-ipk.sh; then
		python3 - "$DIST" <<'PY' || fail=1
import glob
import io
import os
import sys
import tarfile

dist = sys.argv[1]
expected = ["smsforward", "luci-app-smsforward", "luci-i18n-smsforward-zh-cn"]
for pkg in expected:
    matches = glob.glob(os.path.join(dist, f"{pkg}_*_all.ipk"))
    assert len(matches) == 1, f"expected 1 ipk for {pkg}, got {matches}"
    with tarfile.open(matches[0], "r:gz") as outer:
        names = outer.getnames()
        assert names == ["./debian-binary", "./control.tar.gz", "./data.tar.gz"], f"{pkg} bad outer members: {names}"
        deb = outer.extractfile("./debian-binary").read()
        assert deb == b"2.0\n", f"{pkg} bad debian-binary: {deb!r}"
        ctrl_gz = outer.extractfile("./control.tar.gz").read()
        data_gz = outer.extractfile("./data.tar.gz").read()
    with tarfile.open(fileobj=io.BytesIO(ctrl_gz), mode="r:gz") as ctrl:
        ctrl_text = ctrl.extractfile("./control").read().decode("utf-8")
        assert "\nArchitecture: all\n" in ctrl_text, f"{pkg} missing Architecture: all"
        if pkg == "luci-app-smsforward":
            assert "./postinst-pkg" in ctrl.getnames(), "luci-app-smsforward missing ./postinst-pkg"
    with tarfile.open(fileobj=io.BytesIO(data_gz), mode="r:gz") as data:
        members = {m.name: m for m in data.getmembers()}
        if pkg == "smsforward":
            assert members["./usr/sbin/smsforwardd"].mode == 0o755, "bad smsforwardd mode"
            assert members["./etc/init.d/smsforward"].mode == 0o755, "bad init mode"
            assert members["./etc/config/smsforward"].mode == 0o600, "bad config mode"
        elif pkg == "luci-i18n-smsforward-zh-cn":
            lmo = data.extractfile("./usr/lib/lua/luci/i18n/smsforward.zh-cn.lmo").read()
            assert len(lmo) > 0, "empty zh-cn lmo"
print("ipk checks ok")
PY
	else
		fail=1
	fi
fi

[ "$fail" = 0 ] && echo "ALL SUITES PASSED" || echo "SOME SUITES FAILED"
exit "$fail"
