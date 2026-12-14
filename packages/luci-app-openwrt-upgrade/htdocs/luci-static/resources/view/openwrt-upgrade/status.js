// SPDX-License-Identifier: Apache-2.0
'use strict';
'require view';
'require ui';
'require openwrt-upgrade.common as common';

function row(title, content) {
	return E('div', { 'class': 'cbi-value' }, [
		E('label', { 'class': 'cbi-value-title' }, title),
		E('div', { 'class': 'cbi-value-field' }, content)
	]);
}

function phaseText(phase) {
	switch (phase) {
	case 'idle':         return _('Idle');
	case 'prepared':     return _('Image is being installed');
	case 'staged':       return _('Restoring packages after the flash');
	case 'await-reboot': return _('Waiting for a reboot');
	case 'waiting-disk': return _('Rebooting');
	case 'failed':       return _('Failed: fix the problem and resume');
	default:             return phase || _('unknown');
	}
}

function resultText(data) {
	var text;
	switch (data.result) {
	case 'ok':       text = _('Last upgrade finished without problems.'); break;
	case 'warnings': text = _('Last upgrade finished with warnings; see the Log page.'); break;
	default:         text = _('No upgrade has run yet.');
	}
	if (data.from_release && data.target_version)
		text += ' ' + _('From %s to %s.').format(data.from_release, data.target_version);
	return text;
}

function nameList(packages, mode) {
	return packages.filter(function (p) { return p.mode == mode; }).map(function (p) { return p.name; });
}

return view.extend({
	handleSaveApply: null,
	handleSave:      null,
	handleReset:     null,

	load: function () {
		return common.status();
	},

	render: function (data) {
		data = data || {};
		var idle = data.phase == 'idle';
		var input = E('input', { 'type': 'text', 'class': 'cbi-input-text', 'placeholder': _('latest of the current series'), 'style': 'width:14em' });
		var checkBtn = E('button', { 'class': 'btn cbi-button cbi-button-action' }, _('Check'));
		var upgradeBtn = E('button', { 'class': 'btn cbi-button cbi-button-negative', 'disabled': 'disabled' }, _('Upgrade now'));
		var reason = E('div', { 'class': 'cbi-value-description' }, '');
		var result = E('div', {});
		var checked = null;

		if (!idle) {
			checkBtn.disabled = true;
			reason.textContent = _('An upgrade is in progress or has not finished; checking is disabled.');
		}

		function showResult(chk, packages) {
			var fits = chk.fits, ok = fits != 'no';
			var baked = nameList(packages, 'baked'), restored = nameList(packages, 'restore');
			result.innerHTML = '';
			result.appendChild(E('div', { 'class': 'cbi-section' }, [
				row(_('Target version'), chk.target_version || '?'),
				row(_('Image size'), common.bytes(chk.image_size)),
				row(_('Estimated size'), common.bytes(chk.estimate)),
				row(_('Flash capacity'), common.bytes(chk.capacity)),
				row(_('Baked into the image'), baked.length ? baked.join(', ') : _('none')),
				row(_('Restored after the flash'), restored.length ? restored.join(', ') : _('none'))
			]));
			checked = { version: chk.target_version, baked: baked, restored: restored };
			upgradeBtn.disabled = !ok;
			reason.textContent = ok ? '' : _('The image does not fit into the flash. On the Packages page, switch some baked packages to restore after the flash.');
		}

		function doCheck() {
			var tick = common.showProgress(_('Checking the upgrade'));
			var version = input.value.trim();
			checked = null;
			upgradeBtn.disabled = true;
			return common.runJob(common.check(version), tick).then(function (chk) {
				if (chk.gone || chk.error) {
					var msg = chk.gone ? _('The router did not return the result.') : common.errorText(chk.error);
					// A check that does not fit still tells what it measured.
					if (chk.error && chk.error.code == 'too_big' && chk.result) {
						return common.runJob(common.analyze(), tick).then(function (an) {
							ui.hideModal();
							common.notify(msg);
							if (an && an.result)
								showResult(Object.assign({}, chk.result, { fits: 'no' }), an.result.packages || []);
						});
					}
					ui.hideModal();
					common.notify(msg);
					return;
				}
				return common.runJob(common.analyze(), tick).then(function (an) {
					ui.hideModal();
					if (!an || an.gone || an.error)
						return common.notify(an && an.error ? common.errorText(an.error) : _('The router did not return the result.'));
					showResult(chk.result || {}, (an.result && an.result.packages) || []);
				});
			});
		}

		function doUpgrade() {
			if (!checked)
				return;
			ui.showModal(_('Upgrade the router?'), [
				E('p', {}, _('The router downloads the image, flashes it and reboots. This page loses the connection until it is back.')),
				E('p', {}, [ E('strong', {}, _('Baked into the image') + ': '), checked.baked.join(', ') || _('none') ]),
				E('p', {}, [ E('strong', {}, _('Restored after the flash') + ': '), checked.restored.join(', ') || _('none') ]),
				E('div', { 'class': 'right' }, [
					E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Cancel')), ' ',
					E('button', {
						'class': 'btn cbi-button cbi-button-negative',
						'click': ui.createHandlerFn(this, function () {
							var tick = common.showProgress(_('Upgrading'));
							return common.runJob(common.upgrade(checked.version), tick).then(function (st) {
								if (st.error && !st.gone) {
									ui.hideModal();
									return common.notify(common.errorText(st.error));
								}
								// The router reboots at the end: the job vanishes or ends without an error.
								ui.awaitReconnect();
							});
						})
					}, _('Upgrade now'))
				])
			]);
		}

		checkBtn.addEventListener('click', ui.createHandlerFn(this, doCheck));
		upgradeBtn.addEventListener('click', ui.createHandlerFn(this, doUpgrade));

		var resume = [];
		if (data.phase == 'failed')
			resume.push(row(_('Resume'), E('button', {
				'class': 'btn cbi-button cbi-button-action',
				'click': ui.createHandlerFn(this, function () {
					return common.resume().then(function (res) {
						if (res && res.error)
							return common.notify(common.errorText(res.error));
						window.setTimeout(function () { location.reload(); }, 750);
					});
				})
			}, _('Resume'))));

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, _('Upgrade Status')),
			E('div', { 'class': 'cbi-section' }, [
				row(_('Release'), data.release || _('unknown')),
				row(_('State'), phaseText(data.phase)),
				row(_('Last result'), resultText(data)),
				row(_('Packages in the profile'), String(data.packages || 0))
			].concat(resume)),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('Upgrade to a new version')),
				row(_('Version'), [ input, ' ', checkBtn, ' ', upgradeBtn, reason ]),
				result
			])
		]);
	}
});
