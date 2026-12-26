# AGENTS.md

Guide for AI coding agents (Claude Code, Codex, …) working on this repository.
Read `docs/ARCHITECTURE.md` before changing behaviour; it describes the polling
cycle, the store format and the ubus API in detail.

## What this is

An OpenWrt package feed with two packages:

- `smsforward/` – daemon `smsforwardd` (ucode) that reads SMS from a modem AT
  port, stores them, forwards them to Pushover, exposes ubus object `smsforward`
- `luci-app-smsforward/` – LuCI JavaScript views (inbox, settings), menu, ACL,
  translations

Target: OpenWrt 25.12 and snapshot (apk). Not 24.10 (no `ucode-mod-io`).
Users build it by adding the repo to `feeds.conf` (see README.md).

## Commands

```sh
sh tests/run.sh                 # static checks + PDU unit + end-to-end (ucode master)
sh tests/run.sh all             # same against ucode master and 25.12
sudo sh tests/ui/run.sh         # LuCI browser test (root, playwright; container/CI only)
sh scripts/check-version.sh     # versions in sync
sh scripts/bump-version.sh X.Y.Z
sh scripts/i18n-update.sh       # after changing any _('...') string
sh scripts/make-bundle.sh       # offline install tarball in dist/
sh scripts/make-ipk.sh          # architecture-independent .ipk files in dist/
```

First run of `tests/run.sh` builds the pinned OpenWrt userspace (libubox, uci,
ubus, ucode, uclient) into `tests/.host/` (~30 s). Needs cmake, gcc,
libjson-c-dev, gettext, python3. The e2e suite runs without root: private ubusd
socket, private UCI dir, a pty-based fake modem and a fake Pushover server.

**Always run `sh tests/run.sh all` before committing.** Add an e2e case in
`tests/e2e/e2e.py` for every behaviour change or bug fix; the fake modem in
`tests/lib/mock_modem.py` can inject faults (`stale_ok`, `flip`, `urc_mid`,
`nochain`, `nome`, per-message delay, echo).

## Layout

```
smsforward/Makefile                 backend package (package.mk)
smsforward/files/smsforwardd        daemon
smsforward/files/ucode/*.uc         modules: pdu (decoder), at (tty), pushover
smsforward/files/smsforward.init    procd init (must stay `shfmt -sr -s` clean)
luci-app-smsforward/Makefile        LuCI package (luci.mk from the luci feed)
luci-app-smsforward/htdocs/...      views inbox.js, settings.js
luci-app-smsforward/po/             pot + zh_Hans
tests/                              host test harness (see tests/README.md)
scripts/                            version, i18n, bundle, on-router installer
docs/                               ARCHITECTURE, DEVELOPMENT, MODEM-NOTES
```

## Rules that are easy to get wrong

### ucode (the daemon and modules)

- No `throw` and no `finally`. Use `die(msg)`; put cleanup after the `try/catch`.
- Strict mode resolves names at compile time: a function body may only call
  functions declared **above** it. For callbacks needed earlier, declare with
  `let x;` near the top and assign `x = function() {…}` later.
- Terminate `export function f() { … };` with a semicolon. ucode in 25.12
  fails to parse the module otherwise; master does not care.
- `json()` throws on bad input; wrap it.
- Regex is POSIX ERE: `\d`, `\s` work outside brackets, **not inside** `[...]`.
  Use `[0-9]`, `[^\r\n]`, or plain string functions.
- `hex()` returns NaN on invalid input; validate with a regex first.
- Strings are bytes: `length()`/`substr()`/`ord()` count bytes, `uchr()` builds
  UTF-8. Use `utf8_truncate()` in pushover.uc for character limits.
- `io.handle.tcsetattr()` in the shipped ucode leaves `c_line` uninitialised;
  do not use it. Raw mode is set with `stty` (coreutils-stty).
- ubus handlers: wrap in `guarded()`; an exception in a published method stops
  the whole uloop. Every method policy must accept `ubus_rpc_session` (added
  automatically at the end of `methods`) or rpcd/uhttpd calls fail with
  INVALID_ARGUMENT.

### Modem access

- Only the daemon touches the port, and only between `at.open()` and
  `port.close()` in one cycle. Never act on a response whose trailing
  `+CPMS?` does not name the requested storage.
- Persist the store **before** deleting anything from the modem.
- Delete by index only after re-listing and matching the PDU fingerprint.
- Timeouts are idle timeouts; do not reintroduce a total timeout for listings
  (RM520N needs >1 s per stored message in ME).
- Keep test hooks env-only: `SMSFORWARD_UCI_CONFDIR`, `SMSFORWARD_UBUS_SOCKET`,
  `SMSFORWARD_PUSHOVER_URL`.

### LuCI

- Pass untrusted text to `E()` **inside an array** (`E('td', {}, [ text ])`).
  A bare string becomes `innerHTML`.
- New strings: use `_('English text')`, then `scripts/i18n-update.sh` and add
  the Chinese translation in `po/zh_Hans/smsforward.po`. Avoid msgids that
  luci-base already translates differently (e.g. plain `OK`): the first catalog
  wins.
- Views target LuCI master (ES2017+: async/await, arrow functions, `const`).
- Menu entry: `admin/services/smsforward`; ACL name `luci-app-smsforward`.

### Packaging

- Version lives in three places: both Makefiles (`PKG_VERSION`) and
  `const VERSION` in `smsforwardd`. Use `scripts/bump-version.sh`; CI checks it.
- Both packages are `PKGARCH:=all`; do not add compiled code without changing
  that and the CI matrix.
- `luci-app-smsforward/Makefile` includes `$(TOPDIR)/feeds/luci/luci.mk`
  (it lives in a separate feed). Keep the `# call BuildPackage` comment: the
  feed scanner greps for it.
- procd `reload` alone does not restart an unchanged instance; the init script
  sends SIGHUP in `reload_service()` and the daemon also watches the config
  file mtime. Keep both.
- `/etc/config/smsforward` is a conffile; `/etc/smsforward/` is kept across
  sysupgrade via `/lib/upgrade/keep.d/smsforward`.

## Workflow for a change

1. Read the relevant section of `docs/ARCHITECTURE.md`.
2. Change code; add/adjust tests in `tests/e2e/e2e.py` or `tests/unit/`.
3. `sh tests/run.sh all` (and `tests/ui/run.sh` for view changes, if possible).
4. Strings changed? `scripts/i18n-update.sh` + translate.
5. User-visible change? Entry in `CHANGELOG.md` under "Unreleased".
6. Update `docs/ARCHITECTURE.md` when behaviour, store format, ubus API or UCI
   options change. Keep this file short; put details in docs/.

Release: `scripts/bump-version.sh X.Y.Z`, move "Unreleased" in CHANGELOG to the
version, commit, tag `vX.Y.Z`, push the tag. `.github/workflows/build.yml`
builds the packages with the OpenWrt SDK and publishes the release.

## Hardware notes

See `docs/MODEM-NOTES.md` (Quectel RM520N behaviour, AT command choices,
manual test commands).
