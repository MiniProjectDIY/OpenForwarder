'use strict';
'require view';
'require form';
'require rpc';
'require ui';

const callPorts = rpc.declare({
	object: 'smsforward',
	method: 'ports',
	expect: { '': {} }
});

const callProbe = rpc.declare({
	object: 'smsforward',
	method: 'probe',
	params: [ 'device' ],
	expect: { '': {} }
});

const callTestPush = rpc.declare({
	object: 'smsforward',
	method: 'test_push',
	params: [ 'token', 'user', 'device', 'sound', 'priority', 'proxy' ],
	expect: { '': {} }
});

const SOUNDS = [
	'pushover', 'bike', 'bugle', 'cashregister', 'classical', 'cosmic', 'falling',
	'gamelan', 'incoming', 'intermission', 'magic', 'mechanical', 'pianobar', 'siren',
	'spacealarm', 'tugboat', 'alien', 'climb', 'persistent', 'echo', 'updown',
	'vibrate', 'none'
];

function portLabel(p) {
	const parts = [ p.dev ];
	const id = [];

	if (p.manufacturer || p.product)
		id.push([ p.manufacturer, p.product ].filter(Boolean).join(' '));

	if (p.vid && p.pid)
		id.push('%s:%s'.format(p.vid, p.pid));

	if (p.ifnum != null)
		id.push(_('interface %d').format(p.ifnum));

	if (id.length)
		parts.push('(' + id.join(', ') + ')');

	if (p.holders && p.holders.length)
		parts.push('– ' + _('in use by %s').format(p.holders.map(h => h.comm).join(', ')));

	return parts.join(' ');
}

function formValue(map, section, name) {
	const opt = map.lookupOption(name, section);

	return opt ? opt[0].formvalue(opt[1]) : null;
}

return view.extend({
	load() {
		return L.resolveDefault(callPorts(), { ports: [] });
	},

	render(portinfo) {
		const ports = (portinfo && portinfo.ports) || [];
		let m, s, o;

		m = new form.Map('smsforward', _('SMS Forwarding'),
			_('Reads SMS from a USB modem (for example a Quectel RM520N) through its AT command port, shows them in the inbox and forwards them to Pushover.'));

		/* ---- modem ---- */

		s = m.section(form.NamedSection, 'main', 'smsforward', _('Modem'));
		s.addremove = false;
		s.tab('general', _('General Settings'));
		s.tab('advanced', _('Advanced Settings'));

		o = s.taboption('general', form.Flag, 'enabled', _('Enable reading'),
			_('The inbox stays available while reading is disabled.'));
		o.rmempty = false;

		o = s.taboption('general', form.Value, 'device', _('AT command port'),
			_('Serial port the modem accepts AT commands on. Quectel modules usually expose two AT ports (interfaces 2 and 3, typically ttyUSB2 and ttyUSB3); prefer one that no other program uses.'));
		o.rmempty = false;
		o.placeholder = '/dev/ttyUSB2';

		for (const p of ports)
			o.value(p.dev, portLabel(p));

		o.validate = function(section_id, value) {
			if (!value)
				return _('A port is required');

			if (!/^\/\S+$/.test(value))
				return _('Expecting a device path such as /dev/ttyUSB2');

			return true;
		};

		o = s.taboption('general', form.Button, '_probe', _('Test port'),
			_('Sends a few harmless queries (ATI, AT+CPMS?, AT+CNMI?, AT+CSCA?) to the selected port.'));
		o.inputtitle = _('Test now');
		o.inputstyle = 'action';
		o.onclick = function(ev, section_id) {
			const dev = formValue(this.map, section_id, 'device');

			return callProbe(dev).then(res => {
				const body = [];

				if (res.error)
					body.push(E('p', { 'class': 'alert-message warning' }, [ res.error ]));

				if (res.holders && res.holders.length)
					body.push(E('p', { 'class': 'alert-message warning' }, [
						_('Also opened by: %s. If this port does not answer reliably, another program is probably reading from it - try the other AT port.')
							.format(res.holders.map(h => '%s (%d)'.format(h.comm, h.pid)).join(', '))
					]));

				for (const r of (res.results || [])) {
					body.push(E('div', { 'style': 'margin-bottom:.5em' }, [
						E('strong', {}, [ r.cmd ]), ' ',
						E('span', { 'style': r.ok ? '' : 'color:#c62828' }, [ r.ok ? 'OK' : (r.error || 'ERROR') ]),
						E('pre', { 'style': 'white-space:pre-wrap;margin:.2em 0' }, [ (r.lines || []).join('\n') ])
					]));
				}

				body.push(E('div', { 'class': 'right' }, [
					E('button', { 'class': 'cbi-button', 'click': ui.hideModal }, [ _('Close') ])
				]));

				ui.showModal(res.ok ? _('Port %s responds').format(res.device) : _('Port test failed'), body);
			}).catch(e => ui.addTimeLimitedNotification(null, E('p', {}, [ e.message ]), 8000, 'warning'));
		};

		o = s.taboption('general', form.Flag, 'realtime', _('Real-time reading'),
			_('Keep the AT port open and listen for new-message notifications (+CMTI) from the modem. Pauses automatically and falls back to the read interval while another program has the port open; turn this off if your modem has trouble with a permanently open port.'));
		o.default = '1';
		o.rmempty = false;

		o = s.taboption('general', form.Value, 'interval', _('Read interval'),
			_('Seconds between two reads of the modem storage (used as a fallback check while real-time reading is active).'));
		o.datatype = 'range(5,86400)';
		o.placeholder = '30';
		o.default = '30';

		o = s.taboption('general', form.ListValue, 'mode', _('Storage mode'),
			_('Saving on the router keeps the SIM / modem storage from filling up – a full storage stops new messages from arriving. Long messages are joined either way.'));
		o.value('archive', _('Save on the router and remove from the modem'));
		o.value('keep', _('Keep messages on the modem'));
		o.default = 'archive';

		o = s.taboption('general', form.MultiValue, 'storage', _('Message storage to read'),
			_('SM is the SIM card, ME the module\'s own memory. Storages the modem does not support are skipped automatically.'));
		o.value('SM', _('SIM card (SM)'));
		o.value('ME', _('Modem memory (ME)'));
		o.default = 'SM ME';
		o.rmempty = false;

		o = s.taboption('advanced', form.Value, 'concat_timeout', _('Long SMS wait time'),
			_('Seconds to wait for missing parts of a long message before it is pushed with a […] marker. Parts arriving later complete the message and it is pushed again.'));
		o.datatype = 'range(30,86400)';
		o.placeholder = '600';

		o = s.taboption('advanced', form.Value, 'max_messages', _('Maximum stored messages'),
			_('Oldest messages that are no longer on the modem are dropped beyond this number.'));
		o.datatype = 'range(10,100000)';
		o.placeholder = '500';

		o = s.taboption('advanced', form.Value, 'store_dir', _('Message store directory'),
			_('Messages are written here only when something changes. A directory on tmpfs (e.g. /tmp) avoids flash writes but loses the messages on reboot.'));
		o.placeholder = '/etc/smsforward';
		o.datatype = 'directory';
		o.optional = true;

		o = s.taboption('advanced', form.Value, 'at_timeout', _('AT command timeout'),
			_('Seconds the modem may stay silent before a command counts as failed. A long listing may take much longer in total as long as the modem keeps sending.'));
		o.datatype = 'range(2,60)';
		o.placeholder = '8';

		o = s.taboption('advanced', form.Flag, 'ensure_cnmi', _('Make sure new SMS are stored'),
			_('If another program configured the modem to hand new messages directly to a port without storing them (AT+CNMI mode 2 or 3), switch it back to store-and-notify. Otherwise this plugin would never see them.'));
		o.default = '1';
		o.rmempty = false;

		o = s.taboption('advanced', form.Flag, 'push_existing', _('Push messages found on first start'),
			_('By default messages already on the modem when the plugin starts for the first time are stored without being pushed.'));
		o.default = '0';

		o = s.taboption('advanced', form.Flag, 'debug', _('Verbose logging'),
			_('Write details to the system log.'));
		o.default = '0';

		/* ---- pushover ---- */

		s = m.section(form.NamedSection, 'pushover', 'pushover', _('Pushover'),
			_('Get the user key from the Pushover dashboard and create an application there for the API token.'));
		s.addremove = false;

		o = s.option(form.Flag, 'enabled', _('Forward to Pushover'));
		o.rmempty = false;

		o = s.option(form.Value, 'token', _('API token / key'),
			_('Application token (App ID) of the Pushover application.'));
		o.password = true;
		o.depends('enabled', '1');
		o.validate = function(section_id, value) {
			if (formValue(this.map, section_id, 'enabled') === '1' && !/^[A-Za-z0-9]{30}$/.test(value || ''))
				return _('Pushover tokens are 30 letters and digits');

			return true;
		};

		o = s.option(form.Value, 'user', _('User key'),
			_('User or group key the notifications are sent to.'));
		o.password = true;
		o.depends('enabled', '1');
		o.validate = function(section_id, value) {
			if (formValue(this.map, section_id, 'enabled') === '1' && !/^[A-Za-z0-9]{30}$/.test(value || ''))
				return _('Pushover keys are 30 letters and digits');

			return true;
		};

		o = s.option(form.Value, 'device', _('Device'),
			_('Optional: only notify this device name (comma separated for several).'));
		o.depends('enabled', '1');
		o.optional = true;

		o = s.option(form.ListValue, 'priority', _('Priority'));
		o.value('-2', _('Lowest (no notification)'));
		o.value('-1', _('Low (quiet)'));
		o.value('0', _('Normal'));
		o.value('1', _('High (bypasses quiet hours)'));
		o.value('2', _('Emergency (repeats until acknowledged)'));
		o.default = '0';
		o.depends('enabled', '1');

		o = s.option(form.Value, 'sound', _('Sound'),
			_('Leave empty for the default sound of the device.'));
		for (const snd of SOUNDS)
			o.value(snd);
		o.optional = true;
		o.depends('enabled', '1');

		o = s.option(form.Value, 'title', _('Title'),
			_('Placeholders: {sender}, {time}, {hostname}.'));
		o.placeholder = '{sender}';
		o.depends('enabled', '1');

		o = s.option(form.Value, 'proxy', _('Proxy'),
			_('Optional HTTP or SOCKS5 proxy for reaching api.pushover.net, e.g. socks5h://127.0.0.1:1080. Requires curl to be installed.'));
		o.optional = true;
		o.depends('enabled', '1');

		o = s.option(form.Value, 'max_retries', _('Retries'),
			_('A failed push is retried with growing pauses (30 s up to 1 h) this many times.'));
		o.datatype = 'range(1,1000)';
		o.placeholder = '10';
		o.depends('enabled', '1');

		o = s.option(form.Button, '_test', _('Test notification'),
			_('Sends a test message with the values entered above, saving is not required.'));
		o.inputtitle = _('Send test');
		o.inputstyle = 'action';
		o.depends('enabled', '1');
		o.onclick = function(ev, section_id) {
			const map = this.map;
			const prio = parseInt(formValue(map, section_id, 'priority') || '0', 10);

			return callTestPush(
				formValue(map, section_id, 'token') || '',
				formValue(map, section_id, 'user') || '',
				formValue(map, section_id, 'device') || '',
				formValue(map, section_id, 'sound') || '',
				isNaN(prio) ? 0 : prio,
				formValue(map, section_id, 'proxy') || ''
			).then(res => {
				if (res.ok)
					ui.addTimeLimitedNotification(null, E('p', {}, [ _('Test notification sent.') ]), 5000, 'info');
				else
					ui.addTimeLimitedNotification(null, E('p', {}, [ _('Pushover error: %s').format(res.error || '?') ]), 10000, 'warning');
			}).catch(e => ui.addTimeLimitedNotification(null, E('p', {}, [ e.message ]), 8000, 'warning'));
		};

		return m.render();
	}
});
