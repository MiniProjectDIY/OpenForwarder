'use strict';
'require view';
'require dom';
'require poll';
'require rpc';
'require ui';

const callStatus = rpc.declare({
	object: 'smsforward',
	method: 'status',
	expect: { '': {} }
});

const callList = rpc.declare({
	object: 'smsforward',
	method: 'list',
	params: [ 'offset', 'limit' ],
	expect: { '': {} }
});

const callDelete = rpc.declare({
	object: 'smsforward',
	method: 'delete',
	params: [ 'ids' ],
	expect: { '': {} }
});

const callClear = rpc.declare({
	object: 'smsforward',
	method: 'clear',
	expect: { '': {} }
});

const callPoll = rpc.declare({
	object: 'smsforward',
	method: 'poll',
	expect: { '': {} }
});

const callResend = rpc.declare({
	object: 'smsforward',
	method: 'resend',
	params: [ 'id' ],
	expect: { '': {} }
});

const PAGE_SIZE = 50;

const CSS = `
.smsf-badge { display: inline-block; padding: 0 .45em; margin: 0 .25em .2em 0; border: 1px solid currentColor;
	border-radius: 3px; font-size: 85%; line-height: 1.5; white-space: nowrap; opacity: .85; }
.smsf-ok { color: #2e7d32; } .smsf-warn { color: #b26a00; } .smsf-err { color: #c62828; } .smsf-mute { opacity: .6; }
.smsf-text { white-space: pre-wrap; word-break: break-word; overflow-wrap: anywhere; min-width: 14em; }
.smsf-sender { font-weight: bold; white-space: nowrap; }
.smsf-time { white-space: nowrap; }
.smsf-toolbar { display: flex; flex-wrap: wrap; gap: .5em; align-items: center; margin: .5em 0 1em; }
.smsf-toolbar input[type=search] { flex: 1 1 12em; min-width: 10em; }
.smsf-pager { display: flex; gap: .5em; align-items: center; justify-content: flex-end; margin-top: .75em; }
.smsf-status td:first-child { width: 33%; }
.smsf-actions { white-space: nowrap; }
.smsf-actions .cbi-button { margin: 0 .2em .2em 0; }
.smsf-check { width: 1.5em; }
@media (prefers-color-scheme: dark) { .smsf-ok { color: #66bb6a; } .smsf-warn { color: #ffb74d; } .smsf-err { color: #ef5350; } }
`;

function fmtTime(ts) {
	if (!ts)
		return '-';

	const d = new Date(ts * 1000);

	return '%04d-%02d-%02d %02d:%02d:%02d'.format(d.getFullYear(), d.getMonth() + 1, d.getDate(),
		d.getHours(), d.getMinutes(), d.getSeconds());
}

function fmtAgo(ts) {
	if (!ts)
		return _('never');

	const secs = Math.max(0, Math.floor(Date.now() / 1000) - ts);

	if (secs < 5)
		return _('just now');

	if (secs < 60)
		return _('%d s ago').format(secs);

	if (secs < 3600)
		return _('%d min ago').format(Math.floor(secs / 60));

	return fmtTime(ts);
}

function badge(text, cls, title) {
	return E('span', { 'class': 'smsf-badge ' + (cls || ''), 'title': title || '' }, [ text ]);
}

function pushBadge(m, pushEnabled) {
	const p = m.push || {};

	switch (p.state) {
	case 'sent':
		return badge(_('Pushed'), 'smsf-ok', p.at ? fmtTime(p.at) : '');
	case 'pending':
		if (!m.complete && !m.expired)
			return badge(_('Waiting for parts'), 'smsf-mute');
		return badge(p.tries ? _('Push retrying (%d)').format(p.tries) : _('Push pending'), 'smsf-warn', p.err || '');
	case 'failed':
		return badge(_('Push failed'), 'smsf-err', p.err || '');
	case 'skipped':
		return badge(_('Not pushed (existed before)'), 'smsf-mute');
	default:
		return pushEnabled ? badge(_('Not pushed'), 'smsf-mute') : null;
	}
}

function errorText(err) {
	const msg = (err && err.message) ? err.message : String(err);

	if (/not found/i.test(msg))
		return _('The smsforward service is not running. Start it under System → Startup or check the system log.');

	if (isBusy(err))
		return _('The service is still reading the modem (some modules need over a second per stored message). The page updates when it is done.');

	return msg;
}

function isBusy(err) {
	const msg = (err && err.message) ? err.message : String(err);

	return /timed? ?out/i.test(msg);
}

return view.extend({
	status: null,
	messages: [],
	rev: -1,
	page: 0,
	filter: '',
	selected: {},

	load() {
		return Promise.all([
			L.resolveDefault(callStatus(), null),
			L.resolveDefault(callList(0, 1000), { messages: [] })
		]);
	},

	render([ status, list ]) {
		this.status = status;
		this.messages = (list && list.messages) || [];
		this.rev = status ? status.rev : -1;

		this.statusNode = E('div');
		this.tableNode = E('div');
		this.pagerNode = E('div', { 'class': 'smsf-pager' });
		this.countNode = E('span');

		const search = E('input', {
			'type': 'search',
			'class': 'cbi-input-text',
			'placeholder': _('Filter by sender or text…'),
			'input': ui.createHandlerFn(this, (ev) => {
				this.filter = ev.target.value.trim().toLowerCase();
				this.page = 0;
				this.renderTable();
			})
		});

		const toolbar = E('div', { 'class': 'smsf-toolbar' }, [
			E('button', {
				'class': 'cbi-button cbi-button-action',
				'click': ui.createHandlerFn(this, 'handlePoll')
			}, [ _('Read now') ]),
			E('button', {
				'class': 'cbi-button cbi-button-remove',
				'click': ui.createHandlerFn(this, 'handleDeleteSelected')
			}, [ _('Delete selected') ]),
			E('button', {
				'class': 'cbi-button cbi-button-negative',
				'click': ui.createHandlerFn(this, 'handleClear')
			}, [ _('Delete all') ]),
			search,
			this.countNode
		]);

		const view = E([], [
			E('style', {}, [ CSS ]),
			E('h2', {}, [ _('SMS Inbox') ]),
			E('div', { 'class': 'cbi-map-descr' }, [
				_('Messages read from the modem. New messages are forwarded to Pushover when enabled in the settings.')
			]),
			E('div', { 'class': 'cbi-section' }, [ this.statusNode ]),
			E('div', { 'class': 'cbi-section' }, [ toolbar, this.tableNode, this.pagerNode ])
		]);

		this.renderStatus();
		this.renderTable();

		poll.add(L.bind(this.refresh, this), 5);

		return view;
	},

	async refresh(force) {
		let status;

		try {
			status = await callStatus();
			this.busy = false;
		}
		catch (e) {
			/* a long modem listing blocks the daemon for a while: keep the
			 * last known state instead of claiming it is not running */
			this.busy = isBusy(e) && this.status != null;
			status = this.busy ? this.status : null;
		}

		this.status = status;
		this.renderStatus();

		if (status && (force || status.rev !== this.rev)) {
			const list = await L.resolveDefault(callList(0, 1000), null);

			if (list) {
				this.messages = list.messages || [];
				this.rev = status.rev;
				this.renderTable();
			}
		}
	},

	renderStatus() {
		const st = this.status;

		if (!st) {
			dom.content(this.statusNode, E('div', { 'class': 'alert-message warning' }, [
				errorText({ message: 'not found' })
			]));
			return;
		}

		const rows = [];
		const row = (label, value) => rows.push(E('tr', { 'class': 'tr' }, [
			E('td', { 'class': 'td left' }, [ label ]),
			E('td', { 'class': 'td left' }, [ value ])
		]));

		let polling;

		if (!st.enabled)
			polling = E('span', { 'class': 'smsf-warn' }, [ _('Disabled – enable it in the settings to read messages') ]);
		else if (st.realtime && st.realtime_active)
			polling = E('span', {}, [
				badge(_('Real-time'), 'smsf-ok'), ' ',
				_('fallback every %d s').format(st.poll_interval || st.interval), ' · ',
				_('last read %s').format(fmtAgo(st.last_poll))
			]);
		else if (st.realtime)
			polling = E('span', {}, [
				badge(_('Real-time paused'), 'smsf-warn'), ' ',
				_('Every %d s').format(st.interval), ' · ',
				_('last read %s').format(fmtAgo(st.last_poll))
			]);
		else
			polling = E('span', {}, [
				_('Every %d s').format(st.interval), ' · ',
				_('last read %s').format(fmtAgo(st.last_poll))
			]);

		row(_('Reading'), polling);

		const portState = st.port_ok === false
			? badge(_('unavailable'), 'smsf-err')
			: (st.port_ok ? badge(_('port works'), 'smsf-ok') : '');

		row(_('Modem port'), E('span', {}, [ (st.device || _('not set')) + ' ', portState ]));

		row(_('Storage mode'), st.mode === 'keep'
			? _('Keep messages on the modem')
			: _('Save on the router and remove from the modem'));

		const stor = [];

		for (const name of (st.storages || [])) {
			const s = (st.storage || {})[name];

			if (!s)
				stor.push(badge(name, 'smsf-mute'));
			else if (s.error)
				stor.push(badge('%s: %s'.format(name, s.error), 'smsf-err'));
			else
				stor.push(badge('%s %d / %d'.format(name, s.used ?? 0, s.total ?? 0),
					(s.total && s.used >= s.total) ? 'smsf-err' : ''));
		}

		row(_('Modem storage'), E('span', {}, stor));

		const c = st.counts || {};
		const summary = [ badge(_('%d messages').format(c.total || 0)) ];

		if (c.incomplete)
			summary.push(badge(_('%d incomplete').format(c.incomplete), 'smsf-warn'));

		if (st.pushover_enabled) {
			if (c.push_pending)
				summary.push(badge(_('%d waiting to be pushed').format(c.push_pending), 'smsf-warn'));
			if (c.push_failed)
				summary.push(badge(_('%d push failures').format(c.push_failed), 'smsf-err'));
		}

		if (st.undecodable)
			summary.push(badge(_('%d undecodable').format(st.undecodable), 'smsf-err'));

		row(_('Messages'), E('span', {}, summary));

		if (st.pushover_enabled && st.push_last_error && (st.push_last_ok || 0) < (st.last_poll || 0))
			row(_('Pushover'), E('span', { 'class': 'smsf-err' }, [ st.push_last_error ]));
		else
			row(_('Pushover'), st.pushover_enabled ? _('Enabled') : E('span', { 'class': 'smsf-mute' }, [ _('Disabled') ]));

		if (st.last_error)
			row(_('Last error'), E('span', { 'class': 'smsf-err' }, [ st.last_error ]));

		const nodes = [ E('table', { 'class': 'table smsf-status' }, rows) ];

		if (this.busy)
			nodes.unshift(E('div', { 'class': 'alert-message notice' }, [ errorText({ message: 'timeout' }) ]));

		if (st.holders && st.holders.length) {
			const who = st.holders.map(h => '%s (%d)'.format(h.comm, h.pid)).join(', ');

			nodes.push(E('div', { 'class': 'alert-message warning' }, [
				st.realtime
					? _('Other programs also have %s open: %s. Real-time reading is paused and the plugin fell back to polling every %d s until the port is no longer shared. Choose another AT port of the modem (for example ttyUSB3 instead of ttyUSB2 on Quectel modules) or stop the other program to use real-time reading.')
						.format(st.device, who, st.interval)
					: _('Other programs also have %s open: %s. Two programs talking to the same AT port can corrupt each other\'s responses. The plugin detects this and retries, but if errors keep appearing choose another AT port of the modem (for example ttyUSB3 instead of ttyUSB2 on Quectel modules).')
						.format(st.device, who)
			]));
		}
		else if (st.enabled && st.realtime && !st.realtime_active && st.realtime_blocked === 'shared') {
			nodes.push(E('div', { 'class': 'alert-message warning' }, [
				_('Detected another program talking to %s. Real-time reading is temporarily paused and the plugin fell back to polling every %d s. Choose an unused AT port of the modem to keep real-time reading active.')
					.format(st.device, st.interval)
			]));
		}

		dom.content(this.statusNode, nodes);
	},

	filtered() {
		if (!this.filter)
			return this.messages;

		return this.messages.filter(m =>
			(m.sender || '').toLowerCase().includes(this.filter) ||
			(m.text || '').toLowerCase().includes(this.filter));
	},

	renderTable() {
		const list = this.filtered();
		const pages = Math.max(1, Math.ceil(list.length / PAGE_SIZE));
		const pushEnabled = this.status ? this.status.pushover_enabled : false;

		if (this.page >= pages)
			this.page = pages - 1;

		/* forget selections of messages that are gone */
		const present = {};
		this.messages.forEach(m => present[m.id] = true);
		for (const id in this.selected)
			if (!present[id])
				delete this.selected[id];

		dom.content(this.countNode, this.filter
			? _('%d of %d').format(list.length, this.messages.length)
			: '');

		if (!list.length) {
			dom.content(this.tableNode, E('em', { 'class': 'smsf-mute' }, [
				this.filter ? _('No matching messages.') : _('No messages.')
			]));
			dom.content(this.pagerNode, []);
			return;
		}

		const slice = list.slice(this.page * PAGE_SIZE, (this.page + 1) * PAGE_SIZE);

		const selectAll = E('input', {
			'type': 'checkbox',
			'title': _('Select all on this page'),
			'change': (ev) => {
				slice.forEach(m => {
					if (ev.target.checked)
						this.selected[m.id] = true;
					else
						delete this.selected[m.id];
				});
				this.renderTable();
			}
		});

		selectAll.checked = slice.every(m => this.selected[m.id]);

		const rows = [
			E('tr', { 'class': 'tr table-titles' }, [
				E('th', { 'class': 'th smsf-check' }, [ selectAll ]),
				E('th', { 'class': 'th' }, [ _('Time') ]),
				E('th', { 'class': 'th' }, [ _('Sender') ]),
				E('th', { 'class': 'th' }, [ _('Message') ]),
				E('th', { 'class': 'th' }, [ _('Status') ]),
				E('th', { 'class': 'th' }, [ ])
			])
		];

		for (const m of slice) {
			const cb = E('input', {
				'type': 'checkbox',
				'change': (ev) => {
					if (ev.target.checked)
						this.selected[m.id] = true;
					else
						delete this.selected[m.id];
				}
			});

			cb.checked = !!this.selected[m.id];

			const flags = [];

			if (m.total > 1) {
				if (m.complete)
					flags.push(badge(_('Long SMS, %d parts').format(m.total), 'smsf-mute'));
				else
					flags.push(badge(_('Parts %d/%d received').format(m.have, m.total), 'smsf-warn',
						_('Missing parts: %s').format(m.missing.join(', '))));
			}

			if (m.on_modem && m.on_modem.length)
				flags.push(badge(_('On modem (%s)').format(m.on_modem.join(', ')), 'smsf-mute'));

			const pb = pushBadge(m, pushEnabled);

			if (pb)
				flags.push(pb);

			if (m.push && m.push.err && m.push.state !== 'sent')
				flags.push(E('div', { 'class': 'smsf-err', 'style': 'font-size:85%' }, [ m.push.err ]));

			const actions = [
				E('button', {
					'class': 'cbi-button cbi-button-remove',
					'click': ui.createHandlerFn(this, 'handleDelete', [ m.id ])
				}, [ _('Delete') ])
			];

			if (pushEnabled && (m.complete || m.expired))
				actions.push(E('button', {
					'class': 'cbi-button cbi-button-action',
					'click': ui.createHandlerFn(this, 'handleResend', m.id)
				}, [ m.push && m.push.state === 'sent' ? _('Push again') : _('Push') ]));

			rows.push(E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td smsf-check' }, [ cb ]),
				E('td', { 'class': 'td smsf-time', 'data-title': _('Time') }, [ fmtTime(m.ts || m.rx) ]),
				E('td', { 'class': 'td smsf-sender', 'data-title': _('Sender') }, [ m.sender || '?' ]),
				E('td', { 'class': 'td smsf-text', 'data-title': _('Message') }, [ m.text ]),
				E('td', { 'class': 'td', 'data-title': _('Status') }, flags),
				E('td', { 'class': 'td smsf-actions' }, actions)
			]));
		}

		dom.content(this.tableNode, E('table', { 'class': 'table' }, rows));

		if (pages > 1) {
			dom.content(this.pagerNode, [
				E('button', {
					'class': 'cbi-button',
					'disabled': this.page === 0 ? '' : null,
					'click': () => { this.page--; this.renderTable(); }
				}, [ '‹ ', _('Newer') ]),
				E('span', {}, [ _('Page %d of %d').format(this.page + 1, pages) ]),
				E('button', {
					'class': 'cbi-button',
					'disabled': this.page >= pages - 1 ? '' : null,
					'click': () => { this.page++; this.renderTable(); }
				}, [ _('Older'), ' ›' ])
			]);
		}
		else {
			dom.content(this.pagerNode, []);
		}
	},

	confirm(title, text, label) {
		return new Promise((resolve) => {
			ui.showModal(title, [
				E('p', {}, [ text ]),
				E('div', { 'class': 'right' }, [
					E('button', {
						'class': 'cbi-button',
						'click': () => { ui.hideModal(); resolve(false); }
					}, [ _('Cancel') ]),
					' ',
					E('button', {
						'class': 'cbi-button cbi-button-negative',
						'click': () => { ui.hideModal(); resolve(true); }
					}, [ label ])
				])
			]);
		});
	},

	report(res, okText) {
		if (res && res.error)
			ui.addTimeLimitedNotification(null, E('p', {}, [ res.error ]), 8000, 'warning');
		else if (okText)
			ui.addTimeLimitedNotification(null, E('p', {}, [ okText ]), 4000, 'info');
	},

	async doDelete(ids) {
		try {
			const res = await callDelete(ids);

			if (res.failed)
				this.report({ error: _('%d message(s) could not be removed from the modem and were kept: %s')
					.format(res.failed, res.error || '') });
			else
				this.report(res, _('%d message(s) deleted').format(res.deleted || 0));
		}
		catch (e) {
			this.report({ error: errorText(e) });
		}

		ids.forEach(id => delete this.selected[id]);

		return this.refresh(true);
	},

	async handleDelete(ids) {
		const keep = this.status && this.status.mode === 'keep';
		const ok = await this.confirm(_('Delete message'),
			keep ? _('The message will also be deleted from the modem / SIM card.')
			     : _('The message will be deleted from the router.'),
			_('Delete'));

		if (ok)
			return this.doDelete(ids);
	},

	async handleDeleteSelected() {
		const ids = Object.keys(this.selected).map(Number);

		if (!ids.length) {
			this.report({ error: _('No messages selected.') });
			return;
		}

		const ok = await this.confirm(_('Delete messages'),
			_('Delete %d selected message(s)?').format(ids.length), _('Delete'));

		if (ok)
			return this.doDelete(ids);
	},

	async handleClear() {
		const n = this.messages.length;
		const keep = this.status && this.status.mode === 'keep';

		if (!n) {
			this.report({ error: _('No messages.') });
			return;
		}

		const ok = await this.confirm(_('Delete all messages'),
			keep ? _('All %d messages will be deleted, including their copies on the modem / SIM card. This cannot be undone.').format(n)
			     : _('All %d messages will be deleted from the router. This cannot be undone.').format(n),
			_('Delete all'));

		if (!ok)
			return;

		try {
			const res = await callClear();

			if (res.failed)
				this.report({ error: _('%d message(s) could not be removed from the modem and were kept: %s')
					.format(res.failed, res.error || '') });
			else
				this.report(res, _('%d message(s) deleted').format(res.deleted || 0));
		}
		catch (e) {
			this.report({ error: errorText(e) });
		}

		this.selected = {};

		return this.refresh(true);
	},

	async handlePoll() {
		try {
			const res = await callPoll();
			this.report(res, _('Messages read'));
		}
		catch (e) {
			this.report({ error: errorText(e) });
		}

		return this.refresh(true);
	},

	async handleResend(id) {
		try {
			const res = await callResend(id);
			this.report(res.ok ? null : { error: res.error || _('Push failed') }, res.ok ? _('Pushed') : null);
		}
		catch (e) {
			this.report({ error: errorText(e) });
		}

		return this.refresh(true);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
