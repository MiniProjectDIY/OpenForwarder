# Changelog

All notable changes. Versions match `PKG_VERSION` of both packages.

## 1.2.0 - 2026-12-26

### Added
- Optional real-time SMS reading mode (`main.realtime`, enabled by default):
  keeps the AT port open to listen for `+CMTI` notifications via `uloop`, with
  a 250 ms debounce for multi-part SMS and a 300 s fallback poll. On Quectel
  modems, `AT+QURCCFG="urcport"` is set to `"all"` once per session so URCs
  reach secondary AT ports (e.g. `ttyUSB3`).
- Automatic port-contention fallback for real-time mode: if another process
  holds the port open, a command response desyncs, or foreign AT traffic shows
  up while idle, real-time listening is paused, the port is closed, the daemon
  falls back to periodic `interval` polling, and LuCI displays a warning until
  the port is no longer shared.
- Architecture-independent `.ipk` packages (`*_all.ipk`, via
  `scripts/make-ipk.sh`) in GitHub Releases alongside `.apk` packages and the
  offline install bundle.

## 1.1.0 - 2026-10-15

### Changed
- Split into two packages: `smsforward` (daemon) and `luci-app-smsforward` (web
  interface); the repository is now an OpenWrt feed (`src-git openforwarder …`).
- sysupgrade keep file renamed to `/lib/upgrade/keep.d/smsforward` (the offline
  installer removes the old `luci-app-smsforward` one).
- Storage usage shown in LuCI is updated right after archived messages are
  deleted from the modem.

### Added
- Host test suites (unit, end-to-end with a simulated modem, LuCI browser test),
  GitHub Actions for tests and OpenWrt SDK builds, offline install bundle.
- Test hooks `SMSFORWARD_UCI_CONFDIR` and `SMSFORWARD_UBUS_SOCKET`.

## 1.0.2 - 2026-10-15

### Fixed
- Settings saved in LuCI were not applied until a restart: procd ignores
  `reload` for an unchanged command line. The init script now sends SIGHUP and
  the daemon also reloads when `/etc/config/smsforward` changes.
- "Port works" was shown when the port merely opened; it now requires an answer.
- Line settings now match sms_tool (`clocal cread cs8 -parenb -cstopb
  -crtscts`), in case another program left flow control enabled.
- A blocked write no longer hangs the daemon.

### Added
- Port test shows other processes holding the port; clearer timeout messages.

## 1.0.1 - 2026-10-15

### Fixed
- AT timeouts are idle timeouts (total cap 10 min): RM520N needs ~0.7 s per
  stored message in ME and listings were cut off.

### Changed
- Normal polls list only unread messages and check the storage count; a full
  listing runs on mismatch, after start/reload and hourly.
- LuCI shows "busy reading the modem" instead of "service not running" while a
  long listing blocks the daemon.

## 1.0.0 - 2026-10-15

- First version: AT/PDU reading with long-SMS assembly, archive/keep storage
  modes, Pushover forwarding with retry, LuCI inbox and settings, Simplified
  Chinese translation.
