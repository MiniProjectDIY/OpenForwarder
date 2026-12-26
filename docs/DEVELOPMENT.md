# Development

## Repository as an OpenWrt feed

The repository root is a package feed: `scripts/feeds` scans it (up to depth 5)
for Makefiles containing `call BuildPackage` and finds `smsforward/` and
`luci-app-smsforward/`.

In a buildroot or SDK, add one line to `feeds.conf` (copy `feeds.conf.default`
first if the file does not exist):

```
src-git openforwarder https://github.com/leavic/OpenForwarder.git
```

Pin a release with `;vX.Y.Z` or a commit with `^<sha>` at the end of the URL.
For local development use the working tree directly:

```
src-link openforwarder /path/to/OpenForwarder
```

Then:

```sh
./scripts/feeds update -a
./scripts/feeds install -a -p openforwarder     # also pulls deps from packages/luci
make menuconfig    # LuCI -> Applications -> luci-app-smsforward (selects smsforward)
make package/luci-app-smsforward/compile V=s
make package/smsforward/compile V=s
```

Output (`PKGARCH:=all`, installable on every target):

```
bin/packages/<arch>/openforwarder/smsforward-<ver>-r<rel>.apk
bin/packages/<arch>/openforwarder/luci-app-smsforward-<ver>-r<rel>.apk
bin/packages/<arch>/openforwarder/luci-i18n-smsforward-zh-cn-<ver>.apk
```

Install locally built packages with `apk add --allow-untrusted ./*.apk`
(they are signed with the build key, not the OpenWrt release key).

The luci package needs the official `luci` feed (it includes
`$(TOPDIR)/feeds/luci/luci.mk`); the runtime dependencies (ucode modules,
coreutils-stty, uclient-fetch) come from the base and `packages` feeds.

## Host test environment

Nothing has to run on a router to develop. `tests/host/build-deps.sh` builds
the OpenWrt userspace from the revisions pinned in `tests/host/versions.env`:

| Variant | ucode | Used for |
|---|---|---|
| `master` | OpenWrt master's pin | default |
| `25.12` | openwrt-25.12's pin | compatibility (older parser!) |

`--ui` additionally builds rpcd, uhttpd, lucihttp, LuCI's `core.so` and the
ucode `html` module for the browser test.

Install prerequisites on Debian/Ubuntu:

```sh
sudo apt-get install -y cmake gcc make pkg-config libjson-c-dev gettext python3 shfmt nodejs
# UI test only:
sudo apt-get install -y libcrypt-dev
sudo python3 -m pip install --break-system-packages playwright
sudo python3 -m playwright install --with-deps chromium
```

### Suites

| Command | What it does |
|---|---|
| `sh tests/run.sh [master\|25.12\|all]` | version check, `shfmt` on the init script, `node --check` on the views, `ucode -c` on the daemon, PDU unit tests, e2e |
| `sudo sh tests/ui/run.sh [zh-CN\|en-US]` | installs LuCI into system paths, starts ubusd/rpcd/uhttpd/daemon, drives the pages with Playwright, screenshots in `tests/.work/ui/shots/` |

The e2e suite (`tests/e2e/e2e.py`) starts its own `ubusd` on a private socket,
points the daemon at a private UCI directory and talks to:

- `tests/lib/mock_modem.py`: a pty that answers AT commands, keeps SM/ME
  storages, and injects faults over a control socket (`add`, `remove`, `stat`,
  `fault` = `stale_ok|flip|urc_mid|nochain|nome|slow`, `delay`, `echo`, `dump`)
- `tests/lib/mock_pushover.py`: records POSTs, modes `ok|bad|down`
- `tests/lib/pdugen.py`: SMS-DELIVER encoder for test messages

To poke at a running test stack manually:

```sh
sudo sh tests/ui/stack.sh start          # LuCI on http://127.0.0.1:8080, root / test
LD_LIBRARY_PATH=tests/.host/master/lib tests/.host/master/bin/ubus call smsforward status
sudo sh tests/ui/stack.sh stop
```

## Translations

Source strings are English (`_('...')` in the views, `title` in menu.d).

```sh
sh scripts/i18n-update.sh        # regenerate .pot, merge into po/*/smsforward.po
$EDITOR luci-app-smsforward/po/zh_Hans/smsforward.po
```

The build compiles `.po` to `.lmo` and produces `luci-i18n-smsforward-<lang>`.
Adding a language: create `po/<lang>/smsforward.po` from the template
(LuCI language codes, e.g. `zh_Hant`, `ru`).

## CI

| Workflow | Trigger | Jobs |
|---|---|---|
| `test.yml` | push, PR | host suites for both ucode variants; LuCI browser test |
| `build.yml` | push to main, PR, tags `v*` | OpenWrt SDK build (`openwrt/gh-action-sdk`) for `master` and `openwrt-25.12`; on tags a GitHub release with the `.apk` files, `.ipk` files and the offline bundle |

The SDK action rejects init scripts that are not `shfmt -w -sr -s` clean.

## Releasing

```sh
sh scripts/bump-version.sh 1.2.0
$EDITOR CHANGELOG.md             # move "Unreleased" under 1.2.0
sh tests/run.sh all
git commit -am "release 1.2.0"
git tag v1.2.0 && git push && git push --tags
```

Bump only `PKG_RELEASE` (in both Makefiles) for packaging-only changes.

## Debugging on a router

```sh
logread -e smsforwardd                     # enable "Verbose logging" for per-listing timing
ubus call smsforward status
ubus call smsforward probe '{"device":"/dev/ttyUSB3"}'
ubus call smsforward poll
cat /etc/smsforward/messages.json
/etc/init.d/smsforward restart
```

Running a modified daemon in the foreground (stop the service first):

```sh
/etc/init.d/smsforward stop
ucode -S /usr/sbin/smsforwardd
```

Manual AT commands and module quirks: `docs/MODEM-NOTES.md`.
