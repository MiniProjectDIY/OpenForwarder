# Modem notes

Observations and AT command choices. Add findings for other modules here.

## Commands the daemon sends

| Purpose | Command |
|---|---|
| list everything (full listing) | `AT+CMGF=0;+CPMS="ME";+CMGL=4;+CPMS?` |
| list unread only (normal poll) | `AT+CMGF=0;+CPMS="ME";+CMGL=0;+CPMS?` |
| first listing after start also checks CNMI | `…;+CMGL=4;+CNMI?;+CPMS?` |
| delete | `AT+CPMS="ME";+CMGD=3;+CMGD=7;+CPMS?` (≤8 per line) |
| fix routing of new SMS | `AT+CNMI=2,1,0,0,0` (polling: if `<mt>` was 2 or 3; real-time: if not `<mode>=1/2,<mt>=1`, fallback `1,1,0,0,0`) |
| Quectel URC port routing (real-time) | `AT+QURCCFG="urcport"` / `AT+QURCCFG="urcport","all"` (once per watch session if supported) |
| port test (LuCI "Test port") | `ATI`, `AT+CPMS?`, `AT+CNMI?`, `AT+CSCA?` |

Why this shape:

- PDU mode (`CMGF=0`) avoids character-set state (`CSCS`) that other tools change.
- Mode and storage are set on the same command line as the listing, so another
  program cannot change them in between.
- The trailing `+CPMS?` answers with the storage name (`+CPMS: "ME",11,255,…`),
  which proves the response belongs to this command and the listing really was
  of that storage. A stale `OK` left by another program or a storage switched on
  another AT channel is detected this way.
- `+CPMS="X"` with one parameter only changes `mem1` (read/delete storage);
  where new messages are stored (`mem3`) is left alone.
- `CMGL=4` / `CMGL=0` mark listed unread messages as read; they are never
  deleted by listing.

Some modems reject `;`-chained extended commands with plain `ERROR`; the
daemon then sends the same steps one by one for an hour.

## Quectel RM520N(-GL)

USB composition 2c7c:0801 (option driver):

| Port | Interface | Function |
|---|---|---|
| ttyUSB0 | 0 | DM (diagnostics) |
| ttyUSB1 | 1 | NMEA |
| ttyUSB2 | 2 | AT |
| ttyUSB3 | 3 | AT / modem (PPP) |

Field observations (OpenWrt snapshot, Oct 2026):

- New SMS go to `ME` (`+CPMS: "SM",0,50,"ME",11,255,"MT",11,255`); `SM` was
  empty. `MT` = ME + SM combined; the daemon reads `SM` and `ME` separately.
- Listing `ME` is slow: roughly 0.6–0.7 s per stored message. With 11 messages
  `sms_tool`'s fixed 5 s limit cut the output after 8 entries ("No response from
  modem."). Hence the idle timeout and the unread-only quick listing.
- `ttyUSB2` stopped answering the plugin while `ttyUSB3` worked. Likely another
  program reading `ttyUSB2` (a WWAN watchdog script, QModem, ...), possibly line
  settings left by another tool. `ls -l /proc/*/fd 2>/dev/null | grep ttyUSB2`
  shows who holds a port; the LuCI port test lists holders too.
- Carrier long messages use the 8-bit reference IE (0x00) in practice; parts
  of one message can sit at non-adjacent indices and arrive out of order.
- China Telecom SMSC entries appear as national numbers (TOA 0xA1), e.g.
  `460030934003200`; these are shown as-is.
- URC routing: `AT+QURCCFG="urcport"` defaults to `"usbat"` (`ttyUSB2`) on many
  builds, so `+CMTI:` notifications may not appear on `ttyUSB3` (`"usbmodem"`).
  In real-time mode the daemon queries `AT+QURCCFG="urcport"` and switches it
  to `"all"` if the modem supports it (non-Quectel modules return `ERROR` and
  are left alone).

## Manual testing on the router

Read without deleting (needs `sms-tool`, which is *not* a plugin dependency):

```sh
sms_tool -d /dev/ttyUSB3 at 'AT+CMGF=0;+CPMS="ME";+CMGL=4;+CPMS?'
```

`sms_tool … at` gives up after 5 s for the whole command and does not treat
`+CMS ERROR` as final, so long listings get truncated. With the plugin
installed, use its own transport and decoder instead:

```sh
ucode -e '
import * as at from "smsforward.at";
import * as pdu from "smsforward.pdu";
let p = at.open(ARGV[0]);
if (p.error) { warn(p.error, "\n"); exit(1); }
for (let s in [ "SM", "ME" ]) {
	let r = p.command(`AT+CMGF=0;+CPMS="${s}";+CMGL=4;+CPMS?`, 8000);
	print("== ", s, ": ", r.ok ? "OK" : r.error, " (", r.ms, " ms)\n");
	let idx = null;
	for (let l in r.lines) {
		let m = match(l, /^\+CMGL: *([0-9]+)/);
		if (m) { idx = m[1]; continue; }
		if (idx != null && match(l, /^[0-9A-Fa-f]+$/)) {
			let d = pdu.decode(l);
			print("#", idx, "  ", d.sender ?? "?", "  ",
				d.concat ? sprintf("[%d/%d] ", d.concat.seq, d.concat.total) : "",
				d.text ?? d.error, "\n");
			idx = null;
			continue;
		}
		print(l, "\n");
	}
}
p.close();
' /dev/ttyUSB3
```

Stop the service first (`/etc/init.d/smsforward stop`) so two processes do not
share the port.

Timing a single read: `time sms_tool -d /dev/ttyUSB3 at 'AT+CMGF=0;+CPMS="ME";+CMGR=0'`.
