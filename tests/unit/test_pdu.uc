// Unit test for smsforward.pdu: decode generated vectors (tests/unit/gen_vectors.py)

import * as fs from 'fs';
import * as pdu from 'smsforward.pdu';

let vectors = json(fs.readfile(ARGV[0]));
let fails = 0;

function check(name, cond, msg) {
	if (!cond) {
		fails++;
		print("FAIL ", name, ": ", msg, "\n");
	}
}

for (let v in vectors) {
	if (v.parts) {
		let byseq = {};
		let sender, ref, total;

		/* feed parts in reverse order to exercise ordering */
		for (let p in reverse(v.parts)) {
			let d = pdu.decode(p.pdu);
			check(v.name, !d.error, d.error);
			check(v.name, d.concat?.seq == p.seq, sprintf('seq %J != %J', d.concat?.seq, p.seq));
			sender = d.sender; ref = d.concat.ref; total = d.concat.total;
			byseq[d.concat.seq] = { enc: d.enc, data: d.data };
		}

		check(v.name, sender == v.sender, sprintf('sender %J', sender));
		check(v.name, ref == v.ref, sprintf('ref %J', ref));
		check(v.name, total == v.total, sprintf('total %J', total));

		let j = pdu.join_parts(total, byseq, '…');
		check(v.name, j.text == v.text, sprintf('text mismatch:\n got %J\nwant %J', j.text, v.text));
		check(v.name, length(j.missing) == 0, 'missing parts');

		/* drop the middle part, expect a marker */
		let partial = {};
		for (let k, val in byseq)
			if (+k != 2) partial[k] = val;
		let jp = pdu.join_parts(total, partial, '[…]');
		check(v.name + '-missing', length(jp.missing) == 1 && jp.missing[0] == 2, sprintf('%J', jp.missing));
		check(v.name + '-missing', index(jp.text, '[…]') > 0, 'no marker');
		print("ok   ", v.name, " (", total, " parts) partial=", substr(jp.text, 0, 40), "…\n");
		continue;
	}

	let d = pdu.decode(v.pdu);
	check(v.name, !d.error, d.error);
	check(v.name, d.sender == v.sender, sprintf('sender %J != %J', d.sender, v.sender));
	check(v.name, d.text == v.text, sprintf('text %J != %J', d.text, v.text));
	check(v.name, d.ts == v.ts, sprintf('ts %J != %J', d.ts, v.ts));
	check(v.name, d.tz == v.tz * 15, sprintf('tz %J != %J', d.tz, v.tz * 15));
	print("ok   ", v.name, ": ", d.sender, " ", d.text, "\n");
}

/* robustness: garbage must not throw */
for (let g in [ '', 'zz', '00', '0011', '07911326040000F004', '0791132604', sprintf('%.200s', '00' + 'FF' * 0) ]) {
	let d = pdu.decode(g);
	check('garbage ' + g, d.error || d.skip, sprintf('%J', d));
}

/* SMS-SUBMIT stored in memory is skipped */
let sub = pdu.decode('0011000B911326880736F40000A70AE8329BFD4697D9EC37');
check('submit', sub.skip && sub.mti == 1, sprintf('%J', sub));

check('fnv', pdu.fnv1a('a') == 'e40c292c', pdu.fnv1a('a'));

print(fails ? sprintf("%d FAILURES\n", fails) : "ALL PASSED\n");
exit(fails ? 1 : 0);
