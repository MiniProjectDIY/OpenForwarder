// SPDX-License-Identifier: Apache-2.0
//
// Pushover client. Uses curl when installed (needed for the optional proxy
// and gives better error messages), otherwise uclient-fetch.

'use strict';

import { access, mkstemp, popen, unlink, writefile, readfile, chmod } from 'fs';

/* overridable for testing only */
const API_URL = getenv('SMSFORWARD_PUSHOVER_URL') || 'https://api.pushover.net/1/messages.json';

function urlencode(s) {
	let out = '';

	s = '' + (s ?? '');

	for (let i = 0; i < length(s); i++) {
		let c = ord(s, i);

		if ((c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) ||
		    (c >= 0x61 && c <= 0x7A) || c == 0x2D || c == 0x2E || c == 0x5F || c == 0x7E)
			out += chr(c);
		else
			out += sprintf('%%%02X', c);
	}

	return out;
}

function safe_json(s) {
	try {
		return json(s);
	}
	catch (e) {
		return null;
	}
}

function shellquote(s) {
	return "'" + replace('' + s, "'", "'\\''") + "'";
}

// Truncate to at most `max` Unicode characters without splitting UTF-8.
export function utf8_truncate(s, max) {
	let chars = 0;

	for (let i = 0; i < length(s); i++) {
		if ((ord(s, i) & 0xC0) != 0x80) {
			if (chars == max)
				return substr(s, 0, i);

			chars++;
		}
	}

	return s;
};

function which(cmd) {
	for (let dir in split(getenv('PATH') || '/usr/sbin:/usr/bin:/sbin:/bin', ':'))
		if (access(`${dir}/${cmd}`, 'x'))
			return `${dir}/${cmd}`;

	return null;
}

function tmpfile(content) {
	let path = sprintf('/tmp/.smsforward-%d-%d', time(), int(clock()[1] / 1000));

	if (!writefile(path, content))
		return null;

	chmod(path, 0o600);

	return path;
}

function run(cmdline) {
	let p = popen(cmdline + ' 2>&1', 'r');

	if (!p)
		return { rc: -1, out: '' };

	let out = p.read('all') ?? '';
	let rc = p.close();

	return { rc, out };
}

// Send one notification.
//
// opts: { token, user, title, message, device, priority, sound, timestamp,
//         proxy, timeout }
// Returns { ok: true } or { ok: false, error }.
export function send(opts) {
	if (!opts.token || !opts.user)
		return { ok: false, error: 'Pushover API token or user key not set' };

	let fields = {
		token: opts.token,
		user: opts.user,
		message: utf8_truncate(length(opts.message ?? '') ? opts.message : '(empty)', 1024),
		title: utf8_truncate(opts.title ?? '', 250)
	};

	if (opts.device)
		fields.device = opts.device;

	if (opts.sound)
		fields.sound = opts.sound;

	if (opts.timestamp)
		fields.timestamp = '' + opts.timestamp;

	let prio = int(opts.priority ?? 0);

	if (prio != 0 && prio >= -2 && prio <= 2) {
		fields.priority = '' + prio;

		/* emergency priority requires retry/expire */
		if (prio == 2) {
			fields.retry = '60';
			fields.expire = '3600';
		}
	}

	let body = join('&', map(keys(fields), k => k + '=' + urlencode(fields[k])));
	let bodyfile = tmpfile(body);

	if (!bodyfile)
		return { ok: false, error: 'cannot write temporary file' };

	let timeout = int(opts.timeout ?? 15);
	let curl = which('curl');
	let res;

	if (curl) {
		let cmd = sprintf('%s -sS -m %d -w "\\n%%{http_code}" -X POST --data-binary @%s',
			curl, timeout, shellquote(bodyfile));

		if (opts.proxy)
			cmd += ' -x ' + shellquote(opts.proxy);

		res = run(cmd + ' ' + shellquote(API_URL));
		unlink(bodyfile);

		/* body, then the HTTP status code on the last line (-w) */
		let out = rtrim(res.out);
		let nl = rindex(out, '\n');
		let code = +trim(substr(out, nl + 1)) || 0;
		let reply = safe_json(substr(out, 0, nl > 0 ? nl : 0));

		if (res.rc == 0 && code == 200 && reply?.status == 1)
			return { ok: true };

		if (type(reply?.errors) == 'array')
			return { ok: false, error: sprintf('HTTP %d: %s', code, join('; ', reply.errors)) };

		if (code)
			return { ok: false, error: `HTTP ${code}` };

		return { ok: false, error: trim(res.out) || `curl exit code ${res.rc}` };
	}

	if (opts.proxy) {
		unlink(bodyfile);
		return { ok: false, error: 'a proxy is configured but curl is not installed' };
	}

	let fetch = which('uclient-fetch');

	if (!fetch) {
		unlink(bodyfile);
		return { ok: false, error: 'neither curl nor uclient-fetch is installed' };
	}

	/* not -q: the "HTTP error NNN" line is only printed without it */
	res = run(sprintf('%s -T %d -O - --post-file=%s %s',
		fetch, timeout, shellquote(bodyfile), shellquote(API_URL)));
	unlink(bodyfile);

	let jb = index(res.out, '{'), je = rindex(res.out, '}');
	let reply = (jb >= 0 && je > jb) ? safe_json(substr(res.out, jb, je - jb + 1)) : null;

	if (res.rc == 0 && reply?.status == 1)
		return { ok: true };

	if (type(reply?.errors) == 'array')
		return { ok: false, error: join('; ', reply.errors) };

	let http = match(res.out, /HTTP error (\d+)/);

	if (http) {
		switch (+http[1]) {
		case 400: return { ok: false, error: 'HTTP 400: rejected by Pushover (check API token / user key / device)' };
		case 429: return { ok: false, error: 'HTTP 429: Pushover message quota exceeded' };
		default:  return { ok: false, error: `HTTP ${http[1]}` };
		}
	}

	if (res.rc == 8)
		return { ok: false, error: 'rejected by Pushover (check API token / user key / device)' };

	return { ok: false, error: trim(res.out) || `uclient-fetch exit code ${res.rc}` };
};
