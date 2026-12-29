// SPDX-License-Identifier: Apache-2.0
'use strict';
'require baseclass';
'require rpc';
'require ui';

function declare(method, params) {
	return rpc.declare({ object: 'openwrt-upgrade', method: method, params: params || [], expect: { } });
}

var callJob = declare('job_status', [ 'job' ]);

return baseclass.extend({
	// Shared by the views. Rows of buttons wrap and never float over a table; no fixed widths.
	CSS: [
		'.ou-actions { display: flex; flex-wrap: wrap; align-items: center; gap: .5em; margin: .75em 0; }',
		'.ou-actions > * { margin: 0; }',
		'.ou-table { width: 100%; }',
		// Words are never broken inside; only a word longer than its cell wraps.
		'.ou-table .td, .ou-table .th { overflow-wrap: break-word; word-break: normal; hyphens: none; }',
		// Narrow screens: every row becomes a block, each cell labelled by its data-title (as in stock LuCI tables).
		'@media (max-width: 600px) {',
		'  .ou-table, .ou-table tbody { display: block; width: 100%; }',
		'  .ou-table .tr.table-titles { display: none; }',
		'  .ou-table .tr { display: block; padding: .25em 0; border-bottom: 1px solid rgba(128, 128, 128, .4); }',
		'  .ou-table .tr.ou-dep { display: none; }',
		'  .ou-table.ou-deps-on .tr.ou-dep { display: block; }',
		'  .ou-table .td { display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: .25em .75em; width: auto !important; box-sizing: border-box; }',
		'  .ou-table .td:empty { display: none; }',
		'  .ou-table .td[data-title]:not([data-title=""])::before { content: attr(data-title); font-weight: bold; flex: 0 0 auto; }',
		'}',
		'.ou-log { max-height: 30em; overflow: auto; white-space: pre-wrap; overflow-wrap: anywhere; }',
		'.ou-log > div { padding: 0 .25em; }'
	].join('\n'),

	status:        declare('status'),
	packages:      declare('packages'),
	hooks:         declare('hooks'),
	hookGet:       declare('hook_get', [ 'name' ]),
	log:           declare('log', [ 'lines' ]),
	analyze:       declare('analyze', [ 'refresh' ]),
	check:         declare('check', [ 'refresh' ]),
	testBuild:     declare('test_build', [ 'version' ]),
	packageAdd:    declare('package_add', [ 'name' ]),
	packageRemove: declare('package_remove', [ 'name' ]),
	imageSet:      declare('image_set', [ 'name', 'image' ]),
	packagesApply: declare('packages_apply', [ 'remove', 'add', 'image_remove', 'image_add' ]),
	hookSave:      declare('hook_save', [ 'name', 'content' ]),
	hookDelete:    declare('hook_delete', [ 'name' ]),
	hookRestore:   declare('hook_restore', [ 'name' ]),
	hookEnable:    declare('hook_enable', [ 'name', 'enabled' ]),
	upgrade:       declare('upgrade', [ 'version', 'ignore_missing_feeds' ]),
	retry:         declare('retry'),
	resume:        declare('resume'),

	// Error codes come from the rpcd plugin; the message is the text of the command.
	errorText: function (err) {
		var text = err && err.message ? ' ' + err.message : '';
		switch (err && err.code) {
		// Exit 75 also means an unreachable repository; only the lock text maps to the generic line.
		case 'busy':    return (err.message && !/another operation/i.test(err.message)) ? err.message : _('Another operation is running. Wait for it to finish, then try again.');
		case 'too_big': return _('Not enough space for the image.') + text;
		case 'phase':   return _('An upgrade is running or waiting for the first boot.') + text;
		case 'invalid': return _('Invalid input.') + text;
		// The upgrade is refused while a third-party feed has no packages for the version.
		case 'feeds_missing': return (err.message || '').replace(/^feeds_missing:\s*/, '');
		// The saved settings would not mount the external disk after the flash: the message says how to fix it.
		case 'extroot_not_saved': return (err.message || '').replace(/^extroot_not_saved:\s*/, '');
		default:        return (err && (err.message || err.code)) || _('Unknown error');
		}
	},

	// Long operations run in the background on the router. This starts one and waits for its end,
	// polling every 2 seconds; onTick gets each answer while it runs. The result is the final
	// job_status answer, or { gone: true } when the job vanished (the router rebooted or the
	// connection dropped).
	runJob: function (start, onTick) {
		return start.catch(function (e) {
			return { error: { code: 'failed', message: (e && e.message) || '' } };
		}).then(function (res) {
			if (!res || res.error || !res.job)
				return res || { error: { code: 'failed', message: '' } };
			return (function poll() {
				return new Promise(function (resolve) { window.setTimeout(resolve, 2000); }).then(function () {
					return callJob(res.job);
				}).then(function (st) {
					if (!st || (st.error && !st.state))
						return { gone: true };
					if (st.state == 'running') {
						if (onTick)
							onTick(st);
						return poll();
					}
					return st;
				}, function () {
					return { gone: true };
				});
			})();
		});
	},

	// A progress dialog with the tail of the job log.
	showProgress: function (title) {
		var pre = E('pre', { 'style': 'max-height:15em;overflow:auto;white-space:pre-wrap;overflow-wrap:anywhere' }, '');
		ui.showModal(title, [
			E('p', { 'class': 'spinning' }, _('Working…')),
			pre
		]);
		return function (st) {
			pre.textContent = (st && st.log) || '';
			pre.scrollTop = pre.scrollHeight;
		};
	},

	// A size in bytes as B, KiB, MiB or GiB (one decimal; bytes are whole numbers).
	bytes: function (v) {
		var n = parseInt(v, 10);
		if (isNaN(n) || n < 0)
			return _('unknown');
		if (n < 1024)
			return _('%s B').format(n);
		if (n < 1048576)
			return _('%s KiB').format((n / 1024).toFixed(1));
		if (n < 1073741824)
			return _('%s MiB').format((n / 1048576).toFixed(1));
		return _('%s GiB').format((n / 1073741824).toFixed(1));
	},

	notify: function (text, level) {
		ui.addNotification(null, E('p', {}, text), level || 'danger');
	}
});
