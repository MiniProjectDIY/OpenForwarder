// SPDX-License-Identifier: Apache-2.0
//
// AT command transport for serial modem ports, plus port discovery.
//
// The port is opened non-blocking for each session and put into raw mode
// with stty (arch independent, unlike hard coded termios flag values).
// Responses are read until a final result code. The timeout is an idle
// timeout: some modules (e.g. Quectel RM520N reading its ME storage) need well
// over a second per stored message, so a long listing keeps the command alive
// as long as output keeps coming, up to an overall cap. Stale input
// left by other programs is drained before every command.

'use strict';

import * as io from 'io';
import { access, lsdir, readlink, readfile, realpath, dirname, basename, stat } from 'fs';

const FINAL_RE = /^(OK|ERROR|NO CARRIER|COMMAND NOT SUPPORT|\+CM[ES] ERROR:.*)$/;

function now_ms() {
	let c = clock(true) ?? clock();
	return c[0] * 1000 + int(c[1] / 1000000);
}

function is_eagain(err) {
	return err == null || match(err, /temporarily unavailable|would block/i) != null;
}

export function open(dev) {
	if (!dev || !access(dev))
		return { error: `port ${dev} does not exist` };

	let st = stat(dev);

	if (!st || st.type != 'char')
		return { error: `${dev} is not a character device` };

	let fh = io.open(dev, io.O_RDWR | io.O_NOCTTY | io.O_NONBLOCK | io.O_CLOEXEC);

	if (!fh)
		return { error: `cannot open ${dev}: ${io.error()}` };

	/* serial ttys (ttyUSB*, ttyACM*) need raw mode without echo, otherwise
	 * the line discipline echoes modem output back into the modem and mangles
	 * CR/LF. WWAN AT ports (/dev/wwan0at0, PCIe/MHI modems) are plain
	 * character devices without a line discipline. */
	if (fh.isatty()) {
		/* same line settings sms_tool uses (cfmakeraw + CLOCAL/CREAD,
		 * 8N1, no hardware flow control) - another program may have left
		 * the port with RTS/CTS or modem-control semantics enabled */
		let rc = system([ 'stty', '-F', dev, 'raw', '-echo', 'clocal', 'cread',
			'cs8', '-parenb', '-cstopb', '-crtscts' ], 5000);

		if (rc != 0) {
			fh.close();
			return { error: `stty failed on ${dev} (exit ${rc}); is coreutils-stty installed?` };
		}
	}

	return {
		fh, dev,
		echo_cmd: null,
		idle_buf: '',
		cmti_lines: [],

		close: function() {
			if (this.fh) {
				this.fh.close();
				this.fh = null;
			}
		},

		drain: function() {
			let junk = this.idle_buf;
			this.idle_buf = '';

			for (let i = 0; i < 64; i++) {
				let d = this.fh.read(4096);

				if (d == null || d == '')
					break;

				junk += d;
			}

			if (length(junk)) {
				for (let raw in split(junk, /[\r\n]+/)) {
					let line = trim(raw);

					if (match(line, /^\+CMTI:/i))
						push(this.cmti_lines, line);
				}
			}

			return junk;
		},

		// Read unsolicited bytes while the port is idle (called from uloop).
		read_idle: function() {
			let res = { lines: [], cmti: false, foreign: false, reset: false, eof: false, error: null };

			if (!this.fh) {
				res.eof = true;
				return res;
			}

			while (true) {
				let d = this.fh.read(4096);

				if (d == null) {
					let err = io.error();

					if (!is_eagain(err))
						res.error = err ?? 'read failed';

					break;
				}

				if (d == '') {
					res.eof = true;
					break;
				}

				this.idle_buf += d;

				if (length(this.idle_buf) > 65536)
					this.idle_buf = '';
			}

			while (true) {
				let m = match(this.idle_buf, /^([^\r\n]*)[\r\n]+/);

				if (!m)
					break;

				this.idle_buf = substr(this.idle_buf, length(m[0]));

				let line = trim(m[1]);

				if (line == '')
					continue;

				push(res.lines, line);

				if (match(line, /^\+CMTI:/i))
					res.cmti = true;
				else if (match(line, /^(OK|ERROR|COMMAND NOT SUPPORT|\+CM[ES] ERROR:.*|AT[+I0-9].*)$/i))
					res.foreign = true;
				else if (match(line, /^(RDY|\+CFUN:[ \t]*1)$/i))
					res.reset = true;
			}

			return res;
		},

		// Send one command line and collect response lines.
		//
		// `idle_ms`: give up when the modem stays silent this long.
		// `max_ms`: overall limit for the whole response (default 10 min).
		//
		// Returns { ok, final, lines, error, ms }. `lines` excludes echo,
		// empty lines and the final result code.
		command: function(cmd, idle_ms, max_ms) {
			if (!this.fh)
				return { ok: false, error: 'port closed', lines: [] };

			this.drain();

			let out = cmd + '\r';
			let started = now_ms();

			while (length(out)) {
				let n = this.fh.write(out);

				if (n == null) {
					let err = io.error();

					if (!is_eagain(err))
						return { ok: false, error: `write failed: ${err}`, lines: [] };

					if (now_ms() - started > 5000)
						return { ok: false, error: 'cannot send to the port (output blocked)', lines: [] };

					sleep(10);
					continue;
				}

				out = substr(out, n);
			}

			let idle = idle_ms ?? 8000;
			let got_any = false;
			let hard_deadline = started + (max_ms ?? 600000);
			let deadline = started + idle;
			let buf = '';
			let lines = [];

			while (true) {
				let d = this.fh.read(4096);

				if (d == null) {
					let err = io.error();

					if (!is_eagain(err))
						return { ok: false, error: `read failed: ${err}`, lines };

					let t = now_ms();

					if (t >= deadline || t >= hard_deadline)
						return {
							ok: false,
							error: got_any
								? `timeout: response incomplete after ${int((t - started) / 1000)} s`
								: `no response within ${int(idle / 1000)} s (wrong AT port, or another program is reading this port?)`,
							lines, partial: buf, ms: t - started
						};

					sleep(15);
					continue;
				}

				if (d == '')
					return { ok: false, error: 'port closed (EOF)', lines };

				buf += d;
				got_any = true;
				deadline = now_ms() + idle;

				/* consume complete lines */
				while (true) {
					let m = match(buf, /^([^\r\n]*)[\r\n]+/);

					if (!m)
						break;

					buf = substr(buf, length(m[0]));

					let line = trim(m[1]);

					if (line == '' || line == cmd)
						continue;

					if (match(line, FINAL_RE)) {
						this.idle_buf = buf;
						return {
							ok: (line == 'OK'),
							final: line,
							error: (line == 'OK') ? null : line,
							lines,
							ms: now_ms() - started
						};
					}

					if (match(line, /^\+CMTI:/i))
						push(this.cmti_lines, line);

					push(lines, line);
				}

				/* defensive: never let a garbage stream grow unbounded */
				if (length(buf) > 65536)
					buf = '';
			}
		}
	};
};

// --- port discovery -------------------------------------------------------

function sysread(path) {
	let v = readfile(path);
	return v != null ? trim(v) : null;
}

function usb_info(ttyname) {
	let devlink = realpath(`/sys/class/tty/${ttyname}/device`);
	let info = {};

	if (!devlink)
		return info;

	let drv = realpath(`/sys/class/tty/${ttyname}/device/driver`);
	if (drv)
		info.driver = basename(drv);

	/* walk up until the USB device node (has idVendor) */
	for (let p = devlink, i = 0; p && p != '/' && i < 8; p = dirname(p), i++) {
		if (info.ifnum == null) {
			let ifn = sysread(`${p}/bInterfaceNumber`);

			if (ifn != null)
				info.ifnum = hex(ifn);
		}

		let vid = sysread(`${p}/idVendor`);

		if (vid != null) {
			info.vid = vid;
			info.pid = sysread(`${p}/idProduct`);
			info.manufacturer = sysread(`${p}/manufacturer`);
			info.product = sysread(`${p}/product`);
			info.usbpath = basename(p);
			break;
		}
	}

	return info;
}

// Map of open file descriptors: device path -> [ { pid, comm } ]
export function port_holders(devs, self_pid) {
	let res = {};
	let want = {};

	/* fd links point at the real node, configured paths may be symlinks */
	for (let d in devs) {
		want[realpath(d) ?? d] = d;
		res[d] = [];
	}

	for (let pid in (lsdir('/proc') ?? [])) {
		if (!match(pid, /^[0-9]+$/) || +pid == self_pid)
			continue;

		let fds = lsdir(`/proc/${pid}/fd`);

		if (!fds)
			continue;

		let seen = {};

		for (let fd in fds) {
			let target = readlink(`/proc/${pid}/fd/${fd}`);

			if (target && want[target] && !seen[target]) {
				seen[target] = true;
				push(res[want[target]], {
					pid: +pid,
					comm: sysread(`/proc/${pid}/comm`) ?? '?'
				});
			}
		}
	}

	return res;
};

// Candidate serial ports with USB identification.
export function list_ports(self_pid) {
	let ports = [];

	for (let name in (lsdir('/dev') ?? [])) {
		if (!match(name, /^(ttyUSB[0-9]+|ttyACM[0-9]+|wwan[0-9]+at[0-9]+|ttyMHI[0-9]+)$/))
			continue;

		let p = { dev: `/dev/${name}`, name };

		for (let k, v in usb_info(name))
			p[k] = v;

		push(ports, p);
	}

	ports = sort(ports, (a, b) => {
		let na = match(a.name, /^(\D+)(\d+)$/), nb = match(b.name, /^(\D+)(\d+)$/);

		if (na && nb && na[1] == nb[1])
			return +na[2] - +nb[2];

		return a.name < b.name ? -1 : (a.name > b.name ? 1 : 0);
	});

	let holders = port_holders(map(ports, p => p.dev), self_pid);

	for (let p in ports)
		p.holders = holders[p.dev];

	return ports;
};
