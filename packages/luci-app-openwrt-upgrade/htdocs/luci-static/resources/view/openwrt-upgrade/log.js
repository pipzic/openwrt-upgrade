// SPDX-License-Identifier: Apache-2.0
'use strict';
'require view';
'require openwrt-upgrade.common as common';

return view.extend({
	handleSaveApply: null,
	handleSave:      null,
	handleReset:     null,

	load: function () {
		return Promise.all([ common.log(500), common.status() ]);
	},

	render: function (data) {
		var lines = (data[0] && data[0].lines) || [], status = data[1] || {};

		var box = E('div', { 'class': 'ou-log' }, lines.map(function (line) {
			// The command logs its warnings as "warning: ..."; a hook warning is "[hook] warning: ...".
			var warn = / warning: /.test(line) || / \[[^\]]*\] warning: /.test(line);
			return E('div', warn ? { 'class': 'ou-log-warning' } : {}, line);
		}));
		if (!lines.length)
			box.textContent = _('The log is empty.');

		return E('div', { 'class': 'cbi-map' }, [
			E('style', {}, common.CSS + '\n.ou-log-warning { color: var(--warn-color-medium, #c60); font-weight: bold; }'),
			E('h2', {}, _('Upgrade log')),
			E('div', { 'class': 'cbi-map-descr' }, _('Details of the last upgrade and package reinstallation.')),
			E('div', { 'class': 'cbi-section' }, [
				E('div', { 'class': 'cbi-section-descr' }, status.warnings ? _('Warnings: %d').format(status.warnings) : _('No warnings.')),
				E('div', { 'class': 'cbi-section-node' }, box),
				E('div', { 'class': 'cbi-section-create ou-actions' }, [
					E('button', { 'class': 'btn cbi-button', 'click': function () { location.reload(); } }, _('Reload log'))
				])
			])
		]);
	}
});
