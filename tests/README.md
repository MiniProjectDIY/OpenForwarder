# Tests

```
tests/
  run.sh              static checks + unit + e2e (no root)
  host/build-deps.sh  builds pinned OpenWrt userspace into tests/.host/<variant>/
  host/versions.env   pinned revisions
  lib/harness.py      paths and env shared by the Python suites
  lib/pdugen.py       SMS-DELIVER encoder (test data)
  lib/mock_modem.py   pty AT modem with SM/ME storage and fault injection
  lib/mock_pushover.py  fake api.pushover.net
  unit/               PDU decoder vectors and checks (ucode)
  e2e/e2e.py          daemon end-to-end: ubusd + fake modem + fake Pushover
  ui/                 LuCI browser test (root, Playwright)
```

Generated, gitignored: `tests/.host/` (built tools), `tests/.work/` (scratch,
logs, screenshots).

Environment knobs: `SMSF_HOST` (tools prefix), `SMSF_WORK` (scratch dir),
`SMSF_DEVICE` (UI stack: path of the fake port, e.g. `/dev/ttyUSB3`).

The daemon reads three environment variables that exist only for tests:
`SMSFORWARD_UCI_CONFDIR`, `SMSFORWARD_UBUS_SOCKET`, `SMSFORWARD_PUSHOVER_URL`.

See docs/DEVELOPMENT.md for prerequisites and details.
