#!/bin/sh
# Build architecture-independent .ipk packages (no OpenWrt SDK required):
#   dist/smsforward_<ver>-r<rel>_all.ipk
#   dist/luci-app-smsforward_<ver>-r<rel>_all.ipk
#   dist/luci-i18n-smsforward-zh-cn_<ver>-r<rel>_all.ipk
#
# Follows OpenWrt scripts/ipkg-build layout so opkg accepts them on any target
# architecture that has the runtime dependencies (including ucode-mod-io).
set -eu

REPO=$(cd "$(dirname "$0")/.." && pwd)
cd "$REPO"

V=$(sh scripts/check-version.sh | sed 's/^version //')
REL=$(sed -n 's/^PKG_RELEASE:=//p' smsforward/Makefile)
[ -n "$REL" ] || { echo "missing PKG_RELEASE in smsforward/Makefile" >&2; exit 1; }
VER="$V-r$REL"

OUT=${DIST_DIR:-dist}
mkdir -p "$OUT"

P=${SMSF_HOST:-$REPO/tests/.host/master}
[ -x "$P/bin/po2lmo" ] || sh tests/host/build-deps.sh master

TMP_LMO="$OUT/.smsforward.zh-cn.lmo.tmp"
trap 'rm -f "$TMP_LMO"' EXIT INT TERM
"$P/bin/po2lmo" luci-app-smsforward/po/zh_Hans/smsforward.po "$TMP_LMO"

python3 - "$REPO" "$VER" "$OUT" "$TMP_LMO" <<'PY'
import glob
import gzip
import io
import os
import subprocess
import sys
import tarfile
import time


def get_epoch(repo: str) -> int:
    env_epoch = os.environ.get("SOURCE_DATE_EPOCH")
    if env_epoch:
        return int(env_epoch)
    try:
        out = subprocess.check_output(
            ["git", "-C", repo, "log", "-1", "--format=%ct"],
            stderr=subprocess.DEVNULL,
            text=True,
        ).strip()
        if out:
            return int(out)
    except Exception:
        pass
    return int(time.time())


def make_info(name: str, is_dir: bool, mode: int, epoch: int, size: int = 0) -> tarfile.TarInfo:
    ti = tarfile.TarInfo(name=name)
    ti.type = tarfile.DIRTYPE if is_dir else tarfile.REGTYPE
    ti.mode = mode
    ti.uid = 0
    ti.gid = 0
    ti.uname = ""
    ti.gname = ""
    ti.mtime = epoch
    ti.size = 0 if is_dir else size
    return ti


def build_tar_gz(entries: list[tuple[str, bytes, int]], epoch: int, sort_entries: bool = True) -> tuple[bytes, int]:
    tar_buf = io.BytesIO()
    with tarfile.open(fileobj=tar_buf, mode="w", format=tarfile.GNU_FORMAT) as tf:
        if sort_entries:
            tf.addfile(make_info(".", True, 0o755, epoch))
            dirs: set[str] = set()
            for path, _, _ in entries:
                parts = path.split("/")
                for i in range(2, len(parts)):
                    dirs.add("/".join(parts[:i]))
            for d in sorted(dirs):
                tf.addfile(make_info(d, True, 0o755, epoch))
            ordered = sorted(entries, key=lambda item: item[0])
        else:
            ordered = entries
        for path, data, mode in ordered:
            tf.addfile(make_info(path, False, mode, epoch, len(data)), io.BytesIO(data))

    raw_tar = tar_buf.getvalue()
    gz_buf = io.BytesIO()
    with gzip.GzipFile(filename="", mode="wb", fileobj=gz_buf, mtime=epoch) as gz:
        gz.write(raw_tar)
    return gz_buf.getvalue(), len(raw_tar)


def read_bytes(path: str) -> bytes:
    with open(path, "rb") as f:
        return f.read()


def write_ipk(
    out_dir: str,
    name: str,
    ver: str,
    epoch: int,
    data_files: list[tuple[str, bytes, int]],
    control_text: str,
    extra_control: list[tuple[str, bytes, int]],
) -> str:
    for old in glob.glob(os.path.join(out_dir, f"{name}_*_all.ipk")):
        os.remove(old)

    data_gz, installed_size = build_tar_gz(data_files, epoch, sort_entries=True)
    rendered_control = control_text.replace("@INSTALLED_SIZE@", str(installed_size)).encode("utf-8")
    control_files = [("./control", rendered_control, 0o644)] + extra_control
    control_gz, _ = build_tar_gz(control_files, epoch, sort_entries=True)

    # Exact member order required by opkg: debian-binary, control.tar.gz, data.tar.gz
    ipk_gz, _ = build_tar_gz(
        [
            ("./debian-binary", b"2.0\n", 0o644),
            ("./control.tar.gz", control_gz, 0o644),
            ("./data.tar.gz", data_gz, 0o644),
        ],
        epoch,
        sort_entries=False,
    )

    out_path = os.path.join(out_dir, f"{name}_{ver}_all.ipk")
    with open(out_path, "wb") as f:
        f.write(ipk_gz)
    print(out_path)
    return out_path


def main() -> None:
    repo, ver, out_dir, tmp_lmo = sys.argv[1:5]
    epoch = get_epoch(repo)

    postinst = (
        "#!/bin/sh\n"
        '[ "${IPKG_NO_SCRIPT}" = "1" ] && exit 0\n'
        '[ -s "${IPKG_INSTROOT}/lib/functions.sh" ] || exit 0\n'
        '. "${IPKG_INSTROOT}/lib/functions.sh"\n'
        "default_postinst $0 $@\n"
    ).encode("utf-8")

    prerm = (
        "#!/bin/sh\n"
        '[ -s "${IPKG_INSTROOT}/lib/functions.sh" ] || exit 0\n'
        '. "${IPKG_INSTROOT}/lib/functions.sh"\n'
        "default_prerm $0 $@\n"
    ).encode("utf-8")

    luci_postinst_pkg = (
        '[ -n "${IPKG_INSTROOT}" ] || {\n'
        "\trm -f /tmp/luci-indexcache.*\n"
        "\trm -rf /tmp/luci-modulecache/\n"
        "\t/etc/init.d/rpcd reload 2>/dev/null\n"
        "\texit 0\n"
        "}\n"
    ).encode("utf-8")

    write_ipk(
        out_dir,
        "smsforward",
        ver,
        epoch,
        [
            ("./usr/sbin/smsforwardd", read_bytes(os.path.join(repo, "smsforward/files/smsforwardd")), 0o755),
            ("./usr/share/ucode/smsforward/at.uc", read_bytes(os.path.join(repo, "smsforward/files/ucode/at.uc")), 0o644),
            ("./usr/share/ucode/smsforward/pdu.uc", read_bytes(os.path.join(repo, "smsforward/files/ucode/pdu.uc")), 0o644),
            ("./usr/share/ucode/smsforward/pushover.uc", read_bytes(os.path.join(repo, "smsforward/files/ucode/pushover.uc")), 0o644),
            ("./etc/init.d/smsforward", read_bytes(os.path.join(repo, "smsforward/files/smsforward.init")), 0o755),
            ("./etc/config/smsforward", read_bytes(os.path.join(repo, "smsforward/files/smsforward.config")), 0o600),
            ("./lib/upgrade/keep.d/smsforward", read_bytes(os.path.join(repo, "smsforward/files/smsforward.keep")), 0o644),
        ],
        (
            "Package: smsforward\n"
            f"Version: {ver}\n"
            "Depends: libc, ucode, ucode-mod-fs, ucode-mod-io, ucode-mod-uci, ucode-mod-ubus, ucode-mod-uloop, coreutils-stty, uclient-fetch, ca-bundle\n"
            "SourceName: smsforward\n"
            "License: Apache-2.0\n"
            "Section: utils\n"
            "URL: https://github.com/MiniProjectDIY/OpenForwarder\n"
            "Maintainer: leavic <leavic@gmail.com>\n"
            "Architecture: all\n"
            "Installed-Size: @INSTALLED_SIZE@\n"
            "Description:  Daemon that polls a modem AT command port (e.g. Quectel RM520N) for SMS,\n"
            " decodes PDU messages (GSM 7-bit, UCS2/Chinese, concatenated long SMS),\n"
            " keeps them in a local store or on the modem, forwards new messages to\n"
            ' Pushover and exposes everything on ubus (object "smsforward").\n'
        ),
        [
            ("./conffiles", b"/etc/config/smsforward\n", 0o644),
            ("./postinst", postinst, 0o755),
            ("./prerm", prerm, 0o755),
        ],
    )

    write_ipk(
        out_dir,
        "luci-app-smsforward",
        ver,
        epoch,
        [
            ("./www/luci-static/resources/view/smsforward/inbox.js", read_bytes(os.path.join(repo, "luci-app-smsforward/htdocs/luci-static/resources/view/smsforward/inbox.js")), 0o644),
            ("./www/luci-static/resources/view/smsforward/settings.js", read_bytes(os.path.join(repo, "luci-app-smsforward/htdocs/luci-static/resources/view/smsforward/settings.js")), 0o644),
            ("./usr/share/luci/menu.d/luci-app-smsforward.json", read_bytes(os.path.join(repo, "luci-app-smsforward/root/usr/share/luci/menu.d/luci-app-smsforward.json")), 0o644),
            ("./usr/share/rpcd/acl.d/luci-app-smsforward.json", read_bytes(os.path.join(repo, "luci-app-smsforward/root/usr/share/rpcd/acl.d/luci-app-smsforward.json")), 0o644),
        ],
        (
            "Package: luci-app-smsforward\n"
            f"Version: {ver}\n"
            "Depends: libc, luci-base, smsforward\n"
            "SourceName: luci-app-smsforward\n"
            "License: Apache-2.0\n"
            "Section: luci\n"
            "URL: https://github.com/MiniProjectDIY/OpenForwarder\n"
            "Maintainer: leavic <leavic@gmail.com>\n"
            "Architecture: all\n"
            "Installed-Size: @INSTALLED_SIZE@\n"
            "Description:  Inbox (view, delete, clear, re-push) and settings for the smsforward daemon\n"
            " that reads SMS from a modem AT port.\n"
        ),
        [
            ("./postinst", postinst, 0o755),
            ("./prerm", prerm, 0o755),
            ("./postinst-pkg", luci_postinst_pkg, 0o755),
        ],
    )

    write_ipk(
        out_dir,
        "luci-i18n-smsforward-zh-cn",
        ver,
        epoch,
        [
            ("./etc/uci-defaults/luci-i18n-smsforward-zh-cn", "uci set luci.languages.zh_cn='简体中文 (Simplified Chinese)'; uci commit luci\n".encode("utf-8"), 0o644),
            ("./usr/lib/lua/luci/i18n/smsforward.zh-cn.lmo", read_bytes(tmp_lmo), 0o644),
        ],
        (
            "Package: luci-i18n-smsforward-zh-cn\n"
            f"Version: {ver}\n"
            "Depends: libc, luci-app-smsforward\n"
            "SourceName: luci-i18n-smsforward-zh-cn\n"
            "License: Apache-2.0\n"
            "Section: luci\n"
            "URL: https://github.com/MiniProjectDIY/OpenForwarder\n"
            "Maintainer: leavic <leavic@gmail.com>\n"
            "Architecture: all\n"
            "Installed-Size: @INSTALLED_SIZE@\n"
            "Description:  Translation for luci-app-smsforward - 简体中文 (Simplified Chinese)\n"
        ),
        [
            ("./postinst", postinst, 0o755),
            ("./prerm", prerm, 0o755),
        ],
    )


if __name__ == "__main__":
    main()
PY
