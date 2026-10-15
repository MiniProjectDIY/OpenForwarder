// SPDX-License-Identifier: Apache-2.0
//
// SMS PDU decoder (3GPP TS 23.040 / 23.038) for SMS-DELIVER messages.
//
// Handles the GSM 7-bit default alphabet incl. the extension table, UCS2
// (UTF-16BE, surrogate pairs), 8-bit data, alphanumeric originators and the
// concatenation information elements (8-bit and 16-bit reference).
//
// Every decoded part keeps its raw payload units (`data`) so that the parts of
// a long message can be joined *before* converting to text: an escape
// sequence or a surrogate pair split across two parts is then decoded
// correctly.

'use strict';

// GSM 03.38 basic character set as Unicode code points.
const GSM7_BASIC = (function() {
	let t = [];

	for (let i = 0; i < 128; i++)
		t[i] = i;

	const overrides = [
		[ 0x00, 0x0040 ], [ 0x01, 0x00A3 ], [ 0x02, 0x0024 ], [ 0x03, 0x00A5 ],
		[ 0x04, 0x00E8 ], [ 0x05, 0x00E9 ], [ 0x06, 0x00F9 ], [ 0x07, 0x00EC ],
		[ 0x08, 0x00F2 ], [ 0x09, 0x00C7 ], [ 0x0B, 0x00D8 ], [ 0x0C, 0x00F8 ],
		[ 0x0E, 0x00C5 ], [ 0x0F, 0x00E5 ], [ 0x10, 0x0394 ], [ 0x11, 0x005F ],
		[ 0x12, 0x03A6 ], [ 0x13, 0x0393 ], [ 0x14, 0x039B ], [ 0x15, 0x03A9 ],
		[ 0x16, 0x03A0 ], [ 0x17, 0x03A8 ], [ 0x18, 0x03A3 ], [ 0x19, 0x0398 ],
		[ 0x1A, 0x039E ], [ 0x1C, 0x00C6 ], [ 0x1D, 0x00E6 ], [ 0x1E, 0x00DF ],
		[ 0x1F, 0x00C9 ], [ 0x24, 0x00A4 ], [ 0x40, 0x00A1 ], [ 0x5B, 0x00C4 ],
		[ 0x5C, 0x00D6 ], [ 0x5D, 0x00D1 ], [ 0x5E, 0x00DC ], [ 0x5F, 0x00A7 ],
		[ 0x60, 0x00BF ], [ 0x7B, 0x00E4 ], [ 0x7C, 0x00F6 ], [ 0x7D, 0x00F1 ],
		[ 0x7E, 0x00FC ], [ 0x7F, 0x00E0 ]
	];

	for (let o in overrides)
		t[o[0]] = o[1];

	return t;
})();

// GSM 03.38 extension table (characters following the 0x1B escape).
const GSM7_EXT = (function() {
	let t = [];

	for (let i = 0; i < 128; i++)
		t[i] = null;

	const ext = [
		[ 0x0A, 0x000C ], [ 0x14, 0x005E ], [ 0x28, 0x007B ], [ 0x29, 0x007D ],
		[ 0x2F, 0x005C ], [ 0x3C, 0x005B ], [ 0x3D, 0x007E ], [ 0x3E, 0x005D ],
		[ 0x40, 0x007C ], [ 0x65, 0x20AC ]
	];

	for (let e in ext)
		t[e[0]] = e[1];

	return t;
})();

const HEXDIGITS = '0123456789ABCDEF';

export function hexbytes(h) {
	if (type(h) != 'string' || length(h) % 2 || !match(h, /^[0-9A-Fa-f]*$/))
		return null;

	let b = [];

	for (let i = 0; i < length(h); i += 2)
		push(b, hex(substr(h, i, 2)));

	return b;
};

export function bytes2hex(b) {
	let s = '';

	for (let v in b)
		s += substr(HEXDIGITS, (v >> 4) & 15, 1) + substr(HEXDIGITS, v & 15, 1);

	return s;
};

// 32-bit FNV-1a over a string, as 8 hex digits. Used to fingerprint PDUs.
export function fnv1a(str) {
	let h = 0x811c9dc5;

	for (let i = 0; i < length(str); i++)
		h = ((h ^ ord(str, i)) * 0x01000193) & 0xffffffff;

	return sprintf('%08x', h);
};

function cps_to_utf8(cps) {
	let out = '';

	for (let c in cps)
		out += uchr(c);

	return out;
}

// Unpack `count` septets from packed octets.
function unpack7(octets, count) {
	let res = [];
	let maxsept = int(length(octets) * 8 / 7);

	if (count > maxsept)
		count = maxsept;

	for (let i = 0; i < count; i++) {
		let bit = i * 7;
		let idx = bit >> 3;
		let shift = bit & 7;
		let v = octets[idx] >> shift;

		if (shift > 1 && idx + 1 < length(octets))
			v |= octets[idx + 1] << (8 - shift);

		push(res, v & 0x7f);
	}

	return res;
}

export function gsm7_to_text(septets) {
	let cps = [];
	let n = length(septets);

	for (let i = 0; i < n; i++) {
		let s = septets[i];

		if (s == 0x1B) {
			if (i + 1 >= n)
				break;	/* dangling escape, continued in a missing part */

			let e = septets[++i];
			let c = GSM7_EXT[e];

			if (c == null)
				c = (e == 0x1B) ? 0x20 : GSM7_BASIC[e];

			push(cps, c);
		}
		else {
			push(cps, GSM7_BASIC[s]);
		}
	}

	return cps_to_utf8(cps);
};

export function ucs2_to_text(octets) {
	let cps = [];
	let n = length(octets) - (length(octets) % 2);

	for (let i = 0; i < n; i += 2) {
		let u = (octets[i] << 8) | octets[i + 1];

		if (u >= 0xD800 && u <= 0xDBFF) {
			if (i + 3 < n) {
				let lo = (octets[i + 2] << 8) | octets[i + 3];

				if (lo >= 0xDC00 && lo <= 0xDFFF) {
					push(cps, 0x10000 + ((u - 0xD800) << 10) + (lo - 0xDC00));
					i += 2;
					continue;
				}
			}

			push(cps, 0xFFFD);
		}
		else if (u >= 0xDC00 && u <= 0xDFFF) {
			push(cps, 0xFFFD);
		}
		else if (u != 0) {
			push(cps, u);
		}
	}

	return cps_to_utf8(cps);
};

function octets_to_text(octets) {
	let printable = true;

	for (let v in octets) {
		if (v < 0x20 && v != 0x0A && v != 0x0D && v != 0x09) {
			printable = false;
			break;
		}
	}

	/* Treat printable 8-bit data as ISO-8859-1, everything else as hex */
	if (printable)
		return cps_to_utf8(octets);

	return '[8-bit data] ' + bytes2hex(octets);
}

// Convert raw payload units (hex) of the given encoding into UTF-8 text.
export function units_to_text(enc, data) {
	let b = hexbytes(data) ?? [];

	switch (enc) {
	case 'gsm7': return gsm7_to_text(b);
	case 'ucs2': return ucs2_to_text(b);
	default:     return octets_to_text(b);
	}
};

function semi_octets(octets, count) {
	const map = '0123456789*#abc';
	let s = '';

	for (let i = 0; i < count; i++) {
		let o = octets[i >> 1];

		if (o == null)
			break;

		let nib = (i & 1) ? (o >> 4) : (o & 15);

		if (nib == 15)
			break;

		s += substr(map, nib, 1);
	}

	return s;
}

function decode_address(octets, ndigits, toa) {
	if ((toa & 0x70) == 0x50) {
		/* alphanumeric, GSM 7-bit packed */
		return trim(gsm7_to_text(unpack7(octets, int(ndigits * 4 / 7))));
	}

	let num = semi_octets(octets, ndigits);

	if ((toa & 0x70) == 0x10 && length(num))
		num = '+' + num;

	return num;
}

function bcd(o) {
	let lo = o & 15, hi = (o >> 4) & 15;

	if (lo > 9 || hi > 9)
		return null;

	return lo * 10 + hi;
}

function decode_scts(s) {
	let year = bcd(s[0]), mon = bcd(s[1]), mday = bcd(s[2]);
	let hour = bcd(s[3]), min = bcd(s[4]), sec = bcd(s[5]);
	let tzo = s[6];

	if (year == null || mon == null || mday == null || hour == null || min == null || sec == null)
		return null;

	if (mon < 1 || mon > 12 || mday < 1 || mday > 31 || hour > 23 || min > 59 || sec > 61)
		return null;

	let tzq = (tzo & 0x07) * 10 + ((tzo >> 4) & 15);

	if (((tzo >> 4) & 15) > 9)
		tzq = 0;

	if (tzo & 0x08)
		tzq = -tzq;

	let ts = timegm({ sec, min, hour, mday, mon, year: 2000 + year });

	if (ts == null)
		return null;

	return { ts: ts - tzq * 15 * 60, tz: tzq * 15 };
}

function decode_dcs(dcs) {
	let grp = dcs & 0xF0;

	if (grp < 0x80) {
		let alpha = (dcs >> 2) & 3;

		return {
			enc: (alpha == 2) ? 'ucs2' : (alpha == 1 ? '8bit' : 'gsm7'),
			compressed: !!(dcs & 0x20)
		};
	}

	if (grp == 0xE0)
		return { enc: 'ucs2', compressed: false };

	if (grp == 0xF0)
		return { enc: (dcs & 0x04) ? '8bit' : 'gsm7', compressed: false };

	/* 0xC0/0xD0 message waiting groups and reserved values: default alphabet */
	return { enc: 'gsm7', compressed: false };
}

// Decode one PDU as listed by AT+CMGL / AT+CMGR in PDU mode (with SMSC prefix).
//
// Returns an object; on failure `error` is set. Messages that are not
// SMS-DELIVER (stored SUBMIT / STATUS-REPORT) are returned with their `mti`
// and `skip: true`.
export function decode(pduhex) {
	let b = hexbytes(trim(pduhex ?? ''));

	if (!b || length(b) < 2)
		return { error: 'invalid PDU hex' };

	let n = length(b);
	let p = 0;
	let smsc = null;
	let smsc_len = b[p++];

	if (smsc_len > 0) {
		if (p + smsc_len > n)
			return { error: 'truncated SMSC' };

		smsc = decode_address(slice(b, p + 1, p + smsc_len), (smsc_len - 1) * 2, b[p]);
		p += smsc_len;
	}

	if (p >= n)
		return { error: 'truncated PDU' };

	let fo = b[p++];
	let mti = fo & 3;

	if (mti != 0)
		return { mti, skip: true };

	if (p + 2 > n)
		return { error: 'truncated originator' };

	let oa_len = b[p++];
	let oa_toa = b[p++];
	let oa_oct = (oa_len + 1) >> 1;

	if (p + oa_oct + 10 > n)
		return { error: 'truncated PDU header' };

	let sender = decode_address(slice(b, p, p + oa_oct), oa_len, oa_toa);
	p += oa_oct;

	let pid = b[p++];
	let dcs = b[p++];
	let scts = decode_scts(slice(b, p, p + 7));
	p += 7;

	let udl = b[p++];
	let ud = slice(b, p);
	let udhi = !!(fo & 0x40);
	let coding = decode_dcs(dcs);
	let concat = null;
	let hdr_octets = 0;

	if (udhi && length(ud) > 0) {
		let udhl = ud[0];
		hdr_octets = udhl + 1;

		for (let q = 1; q + 1 < hdr_octets && q + 1 < length(ud); ) {
			let iei = ud[q], iel = ud[q + 1];
			let ie = slice(ud, q + 2, q + 2 + iel);

			if (length(ie) == iel) {
				if (iei == 0x00 && iel == 3)
					concat = { ref: ie[0], total: ie[1], seq: ie[2], ref16: false };
				else if (iei == 0x08 && iel == 4)
					concat = { ref: (ie[0] << 8) | ie[1], total: ie[2], seq: ie[3], ref16: true };
			}

			q += 2 + iel;
		}

		if (concat && (concat.total < 2 || concat.seq < 1 || concat.seq > concat.total))
			concat = null;
	}

	let data;

	if (coding.enc == 'gsm7') {
		let septets = unpack7(ud, udl);
		let hs = hdr_octets ? int((hdr_octets * 8 + 6) / 7) : 0;

		data = slice(septets, hs);
	}
	else {
		data = slice(ud, hdr_octets, udl);
	}

	let res = {
		mti: 0,
		smsc,
		sender,
		pid,
		dcs,
		ts: scts?.ts,
		tz: scts?.tz,
		enc: coding.enc,
		data: bytes2hex(data),
		concat
	};

	if (coding.compressed)
		res.text = '[compressed message not supported]';
	else
		res.text = units_to_text(res.enc, res.data);

	return res;
};

// Join the parts of a concatenated message.
//
// `parts` is an object or array mapping sequence number (1..total) to
// `{ enc, data }`. Consecutive parts with the same encoding are joined at the
// unit level before decoding; a missing part is replaced by `marker`.
export function join_parts(total, parts, marker) {
	let text = '';
	let missing = [];
	let run_enc = null, run_data = '';

	let flush = () => {
		if (run_enc != null)
			text += units_to_text(run_enc, run_data);

		run_enc = null;
		run_data = '';
	};

	for (let seq = 1; seq <= total; seq++) {
		let part = parts[seq];

		if (!part) {
			flush();
			push(missing, seq);
			text += marker ?? '';
			continue;
		}

		if (part.enc != run_enc)
			flush();

		run_enc = part.enc;
		run_data += part.data;
	}

	flush();

	return { text, missing };
};
