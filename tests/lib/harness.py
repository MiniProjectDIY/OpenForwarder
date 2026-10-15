"""Shared paths and helpers for the host test suites.

Environment:
  SMSF_HOST  prefix with the host-built OpenWrt userspace
             (default: tests/.host/master, built by tests/host/build-deps.sh)
  SMSF_WORK  scratch directory (default: tests/.work/<suite>)
"""
import os
import shutil
import socket
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
TESTS = REPO / "tests"
LIB = TESTS / "lib"
PKG_FILES = REPO / "smsforward" / "files"
LUCI_APP = REPO / "luci-app-smsforward"
HOST = Path(os.environ.get("SMSF_HOST") or TESTS / ".host" / "master").resolve()


def work_dir(suite):
    w = Path(os.environ.get("SMSF_WORK") or TESTS / ".work" / suite).resolve()
    shutil.rmtree(w, ignore_errors=True)
    w.mkdir(parents=True)
    return w


def ucode_search_dir(work):
    """ucode resolves 'smsforward.pdu' as <dir>/smsforward/pdu.uc; the package
    keeps the modules in files/ucode/, so expose them under that name."""
    d = work / "ucode-lib"
    d.mkdir(exist_ok=True)
    link = d / "smsforward"
    if not link.exists():
        link.symlink_to(PKG_FILES / "ucode")
    return d


def host_env(**extra):
    env = dict(os.environ, LD_LIBRARY_PATH=str(HOST / "lib"))
    env.update({k: str(v) for k, v in extra.items()})
    return env


def ucode_cmd(work, *args):
    return [str(HOST / "bin" / "ucode"), "-L", str(HOST / "lib" / "ucode"),
            "-L", str(ucode_search_dir(work)), *map(str, args)]


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


def require_host():
    if not (HOST / "bin" / "ucode").exists():
        raise SystemExit("host tools missing in %s - run tests/host/build-deps.sh first" % HOST)
