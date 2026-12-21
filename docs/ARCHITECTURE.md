# Architecture

OpenForwarder reads SMS from a cellular modem's AT command port on an OpenWrt
router, keeps them, forwards new ones to Pushover and shows them in LuCI.

It ships as two OpenWrt packages built from this repository (a package feed):

| Package | Contents | Depends on |
|---|---|---|
| `smsforward` | daemon `smsforwardd`, ucode modules, init script, UCI config | ucode + modules, coreutils-stty, uclient-fetch, ca-bundle |
| `luci-app-smsforward` | LuCI views (inbox, settings), menu, rpcd ACL, translations | luci-base, smsforward |

Everything is interpreted (ucode on the router, JavaScript in the browser), so
both packages are `PKGARCH:=all`.

## Component overview

```
 browser ──HTTP──► uhttpd ──► rpcd (ACL check) ──ubus──► smsforwardd ──tty──► modem AT port
   │                                                     │     │
   │  LuCI views (JS)                                    │     └─HTTPS─► api.pushover.net
   │   inbox.js    → status/list/delete/clear/poll/resend│           (uclient-fetch or curl)
   │   settings.js → UCI read/write + ports/probe/test_push
   │                                                     └─► /etc/smsforward/messages.json
   └─ UCI writes /etc/config/smsforward ──► procd reload (SIGHUP) / mtime check
```

There is exactly **one process touching the modem**: `smsforwardd`. LuCI never
talks to the modem directly; delete/clear/probe requests are ubus calls into
the daemon, which serialises them with its own polling in a single uloop.

## Source layout

```
smsforward/files/
  smsforwardd          main program (ucode, ~1300 lines)
  ucode/pdu.uc         SMS PDU decoder (pure functions, unit tested)
  ucode/at.uc          AT transport over a tty, port discovery
  ucode/pushover.uc    Pushover client (curl or uclient-fetch)
  smsforward.init      procd init script
  smsforward.config    default /etc/config/smsforward
  smsforward.keep      sysupgrade keep list (/etc/smsforward/)
luci-app-smsforward/
  htdocs/luci-static/resources/view/smsforward/inbox.js
  htdocs/luci-static/resources/view/smsforward/settings.js
  root/usr/share/luci/menu.d/luci-app-smsforward.json
  root/usr/share/rpcd/acl.d/luci-app-smsforward.json
  po/templates/smsforward.pot, po/zh_Hans/smsforward.po
```

On the router the modules live in `/usr/share/ucode/smsforward/` and are
imported as `smsforward.pdu`, `smsforward.at`, `smsforward.pushover`.

## The daemon (`smsforwardd`)

Single-threaded ucode program on uloop. Sections in the file, top to bottom:

| Section | Key functions | Purpose |
|---|---|---|
| config | `load_config` | read UCI `smsforward.main` / `smsforward.pushover` into `cfg` |
| store | `store_load`, `store_save`, `add_part`, `rebuild`, `enforce_cap` | message store and long-SMS assembly |
| push | `process_push`, `push_message`, `render_title` | Pushover delivery with retry/backoff |
| modem operations | `list_storage`, `quick_listing_enough`, `delete_indices`, `ingest`, `update_on_flags`, `archive_delete`, `poll` | one polling cycle |
| deleting | `delete_from_modem`, `delete_messages` | LuCI delete / clear |
| ubus API | `methods`, `guarded`, `msg_summary` | object `smsforward` |
| main | `reload_config`, `maybe_reload`, SIGHUP handler | startup and config reload |

Functions must be declared before they are referenced (ucode strict mode, see
AGENTS.md); late-bound callbacks (`timer_cb`, `maybe_reload`) are declared with
`let` near the top and assigned further down.

### Polling cycle (`poll`)

1. `at.open(cfg.device)`: open the tty non-blocking, `stty raw -echo clocal
   cread cs8 -parenb -cstopb -crtscts` (only for ttys; WWAN char devices skip it).
2. For each configured storage (`SM`, `ME`, ...):
   - **Full listing** (first poll after start/reload, then hourly):
     `AT+CMGF=0;+CPMS="SM";+CMGL=4;+CPMS?`
   - **Quick listing** otherwise: same with `+CMGL=0` (unread only), then
     `quick_listing_enough()` compares the storage's `used` count with
     *known-on-modem parts + foreign entries + new unread entries*. Any mismatch
     (someone else read/deleted messages, a deletion is pending) triggers a full
     listing.
   - The trailing `+CPMS?` must report the storage that was asked for; otherwise
     the response is treated as foreign (`desync`), nothing is ingested or
     deleted and the cycle stops talking to the port.
   - `+CMS ERROR: 302/303/310` marks a storage unsupported for 10 minutes.
3. `ingest()`: new PDUs (identified by `storage:index:fnv1a(pdu)`) are decoded
   and added; identical PDUs at another index are recorded as duplicates
   (`dup: true`) of the existing message.
4. `update_on_flags()` (full listings only): parts no longer listed get `on=false`.
5. `expire_incomplete()`: long messages missing parts for `concat_timeout`
   seconds become `expired` (pushable with `[…]` markers).
6. Archive mode: `store_save()` **first**, then `archive_delete()` removes the
   stored copies from the modem (`AT+CPMS="SM";+CMGD=a;+CMGD=b;...;+CPMS?`,
   batches of 8). Keep mode leaves them.
7. `enforce_cap()`, `store_save()`, `process_push()`, `store_save()`.

Every CNMI check (every 10 min, chained into the first listing as `+CNMI?`):
if `<mt>` is 2 or 3 (messages routed to a port, not stored) the daemon sets
`AT+CNMI=<mode>,1,0,0,0` when `ensure_cnmi` is on.

### Real-time mode (`+CMTI` URC watch)

When `main.realtime` is enabled (default `1`) and the port is unshared, the
daemon keeps the AT port open between polls and watches it via `uloop.handle`
(`ULOOP_READ`):

- On entering real-time mode, `fix_cnmi()` ensures store-and-notify routing
  (`AT+CNMI=2,1,0,0,0`, falling back to `1,1,0,0,0`) and, on Quectel modules
  supporting `AT+QURCCFG="urcport"`, sets it to `"all"` once per session so
  URCs reach secondary AT ports such as `ttyUSB3`.
- Incoming `+CMTI:` notifications trigger a debounced poll (250 ms debounce,
  1.5 s max wait) so multi-part long SMS bursts are collected together.
- Any trailing bytes read right after a final AT response are saved in
  `port.idle_buf`, and `+CMTI:` lines seen during `drain()` or `command()`
  are tracked in `port.cmti_lines` (cleared per storage right before listing)
  so notifications arriving mid-session are not missed.
- A low-frequency fallback poll runs every `max(interval, 300)` seconds; a
  10 s housekeeping timer handles `maybe_reload()`, holder re-checks,
  `expire_incomplete()`, and Pushover retries.
- **Port-contention fallback**: the daemon does not fight other processes for
  the port. Real-time watching is skipped or immediately suspended (closing
  the port and falling back to `interval` polling) if:
  1. another process holds the port open in `/proc/*/fd` (`fresh_holders()`),
  2. a command response fails the trailing `+CPMS?` check (`desync`), or
  3. foreign AT traffic (`OK`, `ERROR`, `COMMAND NOT SUPPORT`,
     `+CM[ES] ERROR:`, `AT...`) appears on the idle watched port.
  `desync` and foreign idle traffic trigger a cooldown (`clamp(interval*2, 10,
  300)` s). Watching resumes automatically on a later poll once contention clears.
- `delete_from_modem()` and `probe` (when targeting the watched device) pause
  the `uloop.handle`, reuse the open port, and resume watching afterwards.

### AT transport (`at.uc`)

`port.command(cmd, idle_ms, max_ms)`:

- drains stale input first, writes `cmd\r` (gives up if output stays blocked 5 s)
- reads until a final result code: `OK`, `ERROR`, `+CMS ERROR: n`,
  `+CME ERROR: n`, `NO CARRIER`, `COMMAND NOT SUPPORT`
- **idle timeout**: `idle_ms` (UCI `at_timeout`, default 8 s) restarts whenever
  data arrives; `max_ms` caps the whole command (10 min). Some modules need
  >1 s per stored message for `CMGL`, so a total timeout would cut listings.
- echo lines (`ATE1`) and empty lines are dropped; unsolicited result codes stay
  in `lines` and are ignored by the parsers
- result: `{ ok, final, lines, error, ms }`

If a chained command returns plain `ERROR`, the daemon retries the same steps as
separate commands and uses that mode for one hour (`chain_retry_at`).

Port discovery: `list_ports()` scans `/dev/ttyUSB*`, `ttyACM*`, `wwan*at*`,
`ttyMHI*`, reads USB VID/PID/interface from sysfs; `port_holders()` finds other
processes with the port open via `/proc/*/fd`.

### PDU decoding (`pdu.uc`)

`decode(hex)` handles SMS-DELIVER (TP-MTI 0); other types return `{skip:true}`.
Supported: SMSC/originator addresses (international, national, alphanumeric),
SCTS with time zone (→ UTC epoch + `tz` minutes), DCS general/MWI/class groups,
GSM 7-bit with extension table, UCS2 with surrogate pairs, 8-bit (Latin-1 if
printable, hex otherwise), UDH concatenation IE 0x00 (8-bit ref) and 0x08
(16-bit ref).

Each part keeps its raw payload units (`enc`, `data` hex: septets for GSM 7-bit,
octets otherwise). `join_parts(total, parts, marker)` concatenates units of
consecutive same-encoding parts **before** decoding, so an escape sequence or a
surrogate pair split across two parts decodes correctly; missing parts become
`marker`.

### Message store

`<store_dir>/messages.json` (default `/etc/smsforward`, kept across sysupgrade),
written atomically (tmp + rename) and only when something changed.

```json
{
  "version": 1,
  "next_id": 42,
  "messages": [{
    "id": 17, "sender": "10010", "smsc": "+8613010200500",
    "ts": 1760500000, "tz": 480, "rx": 1760500012,
    "text": "…", "concat": { "ref": 66, "total": 3, "ref16": false } | null,
    "complete": true, "missing": [], "expired": false,
    "parts": [{ "seq": 1, "key": "ME:3:a1b2c3d4", "st": "ME", "idx": 3,
                "h": "a1b2c3d4", "on": false, "ts": 1760500000,
                "enc": "ucs2", "data": "…"   /* only until complete */,
                "dup": true                  /* duplicate delivery */ }],
    "push": { "state": "pending|sent|failed|skipped|disabled",
              "tries": 0, "next": 0, "at": 0, "err": null, "update": true }
  }]
}
```

- `ts`: SMSC timestamp (UTC epoch) of the earliest part; `rx`: first seen.
- `parts[].on`: a copy is still on the modem at `st:idx` (verified by `h`
  before any deletion).
- `push.state`: `skipped` = existed before the first ever start (unless
  `push_existing`), `disabled` = Pushover was off when it arrived.
- `enforce_cap()` drops the oldest messages **not** on the modem beyond
  `max_messages`.
- `store_rev` (in memory) increments on every save; LuCI only re-fetches the list
  when it changes.

### Pushover (`pushover.uc`)

Form-encoded POST to `https://api.pushover.net/1/messages.json` with `token`,
`user`, `message` (≤1024 chars), `title` (≤250), `timestamp`, optional `device`,
`sound`, `priority` (2 adds `retry=60`, `expire=3600`). Uses `curl` when present
(required for `proxy`), otherwise `uclient-fetch --post-file` (chunked body).
The body goes through a 0600 temp file so the keys do not show in `ps`.

Retry: up to `max_retries`, delay 30 s doubling to 1 h; after a failure the rest
of the queue waits for the next cycle. At most 10 pushes per cycle. A message
pushed incomplete is pushed again once its missing parts arrive.

### Configuration reload

procd ignores `reload` when the command line did not change, so the init script
defines `reload_service()` that sends SIGHUP (`procd_send_signal`). Independently
the daemon compares the mtime of `/etc/config/smsforward` on every timer tick and
every ubus call (`maybe_reload`). Either path calls `reload_config()`, which
keeps the store in memory.

## ubus API (`smsforward`)

All methods also accept `ubus_rpc_session` (rpcd/uhttpd add it to every call;
ucode rejects arguments that are not in a method's policy). Handlers never
throw: errors come back as `{ "error": "…" }`.

| Method | Args | Returns |
|---|---|---|
| `status` | – | config summary, `port_ok`, `last_poll`, `last_error`, `realtime`, `realtime_active`, `realtime_blocked` (`null`/`shared`/`cnmi`/`error`), `poll_interval`, `storage{SM:{used,total,error,full,ms}}`, `holders[]`, `counts{}`, `rev`, `cnmi` |
| `list` | `offset`, `limit` (int, max 1000) | `{ total, offset, messages[] }` newest first (`msg_summary`) |
| `delete` | `ids` (array of int) | `{ deleted, failed, error }`; messages whose modem copy could not be removed stay |
| `clear` | – | like `delete` for all messages |
| `poll` | – | runs a cycle now: `{ ok, error }` |
| `resend` | `id` | `{ ok, error }` |
| `test_push` | `token`, `user`, `device`, `sound`, `priority` (int), `proxy` | `{ ok, error }`; empty args fall back to the saved config |
| `ports` | – | `{ ports[{dev,name,vid,pid,ifnum,manufacturer,product,driver,holders}], configured }` |
| `probe` | `device` | `{ ok, device, results[{cmd,ok,lines,error}], holders }` (ATI, CPMS?, CNMI?, CSCA?) |

ACL (`luci-app-smsforward`): read = status, list, ports; write = delete, clear,
poll, resend, test_push, probe; UCI `smsforward` read/write.

## UCI configuration (`/etc/config/smsforward`)

| Option | Default | Meaning |
|---|---|---|
| `main.enabled` | `0` | poll the modem (the ubus API runs regardless) |
| `main.device` | `/dev/ttyUSB2` | AT port |
| `main.realtime` | `1` | keep the AT port open and listen for `+CMTI` notifications when unshared |
| `main.interval` | `30` | seconds between polls (5–86400; fallback floor 300 s while real-time is active) |
| `main.mode` | `archive` | `archive` = store and delete from modem, `keep` = leave on modem |
| `main.storage` (list) | `SM`, `ME` | storages to read |
| `main.concat_timeout` | `600` | seconds to wait for missing long-SMS parts |
| `main.max_messages` | `500` | store cap (only messages no longer on the modem are dropped) |
| `main.store_dir` | `/etc/smsforward` | where `messages.json` lives |
| `main.at_timeout` | `8` | AT idle timeout in seconds |
| `main.ensure_cnmi` | `1` | fix CNMI mode 2/3 to store-and-notify |
| `main.push_existing` | `0` | also push messages found on the very first start |
| `main.debug` | `0` | verbose log |
| `pushover.enabled` | `0` | forward to Pushover |
| `pushover.token`, `pushover.user` | – | API token, user/group key |
| `pushover.device`, `pushover.sound` | – | optional |
| `pushover.priority` | `0` | −2 … 2 |
| `pushover.title` | `{sender}` | placeholders `{sender}`, `{time}`, `{hostname}` |
| `pushover.proxy` | – | curl proxy URL (needs curl) |
| `pushover.max_retries` | `10` | |

## LuCI views

- `inbox.js`: polls `status` every 5 s, re-fetches `list` when `rev` changes,
  client-side filter + pagination (50/page), confirm dialogs via `ui.showModal`.
  A timed-out status call (daemon busy in a long listing) keeps the last state
  and shows a "busy" note instead of "not running".
- `settings.js`: `form.Map('smsforward')` with tabs; port dropdown filled from
  `ports`; buttons call `probe` and `test_push` with the *unsaved* form values.

Untrusted text (SMS bodies, senders, process names, error strings) is always
passed to `E()` inside an array, which creates text nodes. Never pass it as a
bare string: LuCI's `dom.append()` assigns bare strings to `innerHTML`.
