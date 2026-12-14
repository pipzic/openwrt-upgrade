// SPDX-License-Identifier: Apache-2.0
'use strict';
'require view';
'require ui';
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
		var idle = status.phase == 'idle';

		var box = E('pre', { 'style': 'max-height:30em;overflow:auto' }, lines.map(function (line) {
			// The command logs its warnings as "warning: ...".
			return E('div', line.indexOf(' warning: ') >= 0 ? { 'style': 'color:var(--warn-color-medium, #c60)' } : {}, line);
		}));
		if (!lines.length)
			box.textContent = _('The log is empty.');

		var retry = E('button', {
			'class': 'btn cbi-button cbi-button-action',
			'click': ui.createHandlerFn(this, function () {
				var tick = common.showProgress(_('Installing the missing packages'));
				return common.runJob(common.retry(), tick).then(function (st) {
					ui.hideModal();
					if (!st || st.gone || st.error)
						return common.notify(st && st.error ? common.errorText(st.error) : _('The router did not return the result.'));
					location.reload();
				});
			})
		}, _('Retry missing packages'));
		if (!idle)
			retry.disabled = true;

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, _('Upgrade Log')),
			E('div', { 'class': 'cbi-section' }, [
				E('div', { 'class': 'cbi-section-descr' }, status.warnings ? _('Warnings: %d').format(status.warnings) : _('No warnings.')),
				box,
				E('div', { 'class': 'cbi-page-actions' }, [
					E('button', { 'class': 'btn cbi-button', 'click': function () { location.reload(); } }, _('Refresh')), ' ',
					retry,
					idle ? '' : E('div', { 'class': 'cbi-value-description' }, _('An upgrade is in progress; retrying is disabled.'))
				])
			])
		]);
	}
});
