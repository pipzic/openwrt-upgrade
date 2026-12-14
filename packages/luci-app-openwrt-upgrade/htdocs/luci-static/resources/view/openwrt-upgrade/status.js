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

// What the router is doing, by phase. The first line is the normal state.
function phaseText(phase) {
	switch (phase) {
	case 'idle':         return _('No upgrade in progress');
	case 'prepared':     return _('Image ready, the router is being flashed');
	case 'await-reboot': return _('Waiting for a reboot to finish preparing the disk');
	case 'waiting-disk': return _('Rebooting to finish preparing the disk');
	case 'staged':       return _('Restoring packages after the flash');
	case 'failed':       return _('Stopped after the flash: a first-boot step failed. Fix it and press Resume');
	default:             return phase || _('unknown');
	}
}

// The last result is shown only when an upgrade has run.
function resultText(data) {
	var from = data.from_release || '?', to = data.target_version || '?';
	switch (data.result) {
	case 'ok':       return _('Last upgrade: %s → %s, finished without problems').format(from, to);
	case 'warnings': return _('Last upgrade: %s → %s, finished with warnings (see the Log page)').format(from, to);
	default:         return '';
	}
}

function branchOf(version) {
	return String(version).split('.').slice(0, 2).join('.');
}

// The version offered first: the newest of the current branch, otherwise the newest there is.
function defaultVersion(versions, branch) {
	var inBranch = versions.filter(function (v) { return branchOf(v) == branch; });
	return inBranch.length ? inBranch[inBranch.length - 1] : versions[versions.length - 1];
}

return view.extend({
	handleSaveApply: null,
	handleSave:      null,
	handleReset:     null,

	load: function () {
		return Promise.all([ common.status(), common.hooks().catch(function () { return {}; }) ]);
	},

	render: function (loaded) {
		var data = loaded[0] || {};
		var hookNames = ((loaded[1] && loaded[1].hooks) || []).filter(function (h) {
			return h.enabled && !h.deleted;
		}).map(function (h) { return h.name; });
		var idle = data.phase == 'idle';
		var current = data.release || '';
		var baked = data.baked || 0;
		var restored = Math.max((data.packages || 0) - baked, 0);

		// The state of the light check: null until it ran.
		var found = null;
		var availableBox = E('div', {});
		var versionSelect = E('select', { 'class': 'cbi-input-select' });
		var versionRow = row(_('Upgrade to'), versionSelect);
		var checkBtn = E('button', { 'class': 'btn cbi-button cbi-button-action' }, _('Check for updates'));
		var testBtn = E('button', { 'class': 'btn cbi-button cbi-button-action' }, _('Test build'));
		var upgradeBtn = E('button', { 'class': 'btn cbi-button cbi-button-negative' }, _('Upgrade…'));
		var reason = E('div', { 'class': 'cbi-value-description' }, '');
		var steps = E('ol', {});

		versionRow.style.display = 'none';

		// The version the buttons work with: the chosen one, or the current one when nothing is newer.
		function chosenVersion() {
			return (found && found.versions.length && versionSelect.value) || current;
		}

		function stepList(version) {
			var items = [
				E('li', {}, [
					_('An image of OpenWrt %s is built with %d packages baked in.').format(version, baked), ' ',
					E('a', { 'href': L.url('admin/services/openwrt-upgrade/packages') }, _('Choose packages'))
				]),
				E('li', {}, _('The size is checked: the image must fit the flash (%s) and the download must fit in RAM. Otherwise nothing is flashed.').format(common.bytes(data.capacity))),
				E('li', {}, hookNames.length
					? _('Hooks save their data: %s.').format(hookNames.join(', '))
					: _('No hooks are enabled, so no hook saves anything.')),
				E('li', {}, _('The router is flashed and reboots. The network is unavailable for a few minutes.')),
				E('li', {}, _('After the reboot %d packages are reinstalled from the repositories and the hooks restore their data. The log shows the result.').format(restored))
			];
			return items;
		}

		function renderSteps() {
			steps.innerHTML = '';
			stepList(chosenVersion()).forEach(function (li) { steps.appendChild(li); });
		}

		function setButtons() {
			testBtn.disabled = !idle;
			upgradeBtn.disabled = !idle;
			if (!idle)
				reason.textContent = _('An upgrade is in progress or has not finished; only checking for updates is possible.');
		}

		function showChecking() {
			availableBox.innerHTML = '';
			availableBox.appendChild(E('span', { 'class': 'spinning' }, _('Checking for updates…')));
		}

		function showCheckError(message) {
			availableBox.innerHTML = '';
			availableBox.appendChild(E('div', {}, [
				_('Could not check for updates: %s').format(message), ' ',
				E('button', {
					'class': 'btn cbi-button cbi-button-action',
					'click': ui.createHandlerFn(null, function () { return doCheck(true); })
				}, _('Check again'))
			]));
		}

		function showFound(res) {
			var versions = res.versions || [];
			var def = versions.length ? defaultVersion(versions, res.current_branch) : '';
			found = { versions: versions, branch: res.current_branch };
			availableBox.innerHTML = '';
			if (versions.length) {
				availableBox.appendChild(E('span', {}, [ _('Available: '), E('strong', {}, def) ]));
			} else {
				availableBox.appendChild(E('span', {}, _('You have the latest version (%s).').format(res.current_branch || current)));
			}
			versionSelect.innerHTML = '';
			versions.forEach(function (v) {
				var label = branchOf(v) == res.current_branch ? v : _('%s (new series)').format(v);
				versionSelect.appendChild(E('option', { 'value': v }, label));
			});
			versionSelect.value = def;
			// With a single choice there is nothing to select.
			versionRow.style.display = versions.length > 1 ? '' : 'none';
			renderSteps();
		}

		function doCheck(refresh) {
			showChecking();
			checkBtn.disabled = true;
			return common.runJob(common.check(!!refresh), null).then(function (st) {
				checkBtn.disabled = false;
				if (st.gone)
					return showCheckError(_('The router did not return the result.'));
				if (st.error)
					return showCheckError(common.errorText(st.error));
				showFound(st.result || {});
			});
		}

		// The result of a test build, also when the image did not fit.
		function showTestResult(st) {
			var r = st.result || {};
			var fits = r.fits, failed = !!st.error;
			var memory = r.ram == 'ok' ? _('enough') : (r.ram == 'unknown' ? _('unknown') : _('not checked'));
			ui.showModal(_('Test build'), [
				E('p', {}, failed
					? common.errorText(st.error)
					: _('The image was built and checked. Nothing was flashed.')),
				E('div', { 'class': 'cbi-section' }, [
					row(_('Target version'), r.target_version || '?'),
					row(_('Image size'), common.bytes(r.image_size)),
					row(_('Flash capacity'), common.bytes(r.capacity)),
					row(_('Fits the flash'), fits == 'yes' ? _('yes') : (fits == 'no' ? _('no') : _('unknown'))),
					row(_('Free memory'), memory)
				]),
				fits == 'no'
					? E('p', {}, _('The image does not fit into the flash. On the Packages page, switch some baked packages to restore after the flash.'))
					: '',
				E('div', { 'class': 'right' }, [
					E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Close'))
				])
			]);
		}

		function doTestBuild() {
			var tick = common.showProgress(_('Test build'));
			return common.runJob(common.testBuild(chosenVersion()), tick).then(function (st) {
				if (st.gone) {
					ui.hideModal();
					return common.notify(_('The router did not return the result.'));
				}
				// A build that does not fit still reports what it measured (fits is set).
				if (st.error && !(st.result && st.result.fits)) {
					ui.hideModal();
					return common.notify(common.errorText(st.error));
				}
				showTestResult(st);
			});
		}

		function doUpgrade() {
			var reinstall = E('input', { 'type': 'checkbox' });
			var intro = E('p', {});
			var list = E('ol', {});
			var canNewer = !!(found && found.versions.length);

			function target() {
				return reinstall.checked ? current : chosenVersion();
			}

			function refresh() {
				intro.textContent = _('OpenWrt %s will be installed. This is what happens:').format(target());
				list.innerHTML = '';
				stepList(target()).forEach(function (li) { list.appendChild(li); });
			}

			reinstall.checked = !canNewer;
			reinstall.disabled = !canNewer;
			reinstall.addEventListener('change', refresh);
			refresh();

			ui.showModal(_('Upgrade the router?'), [
				intro,
				list,
				E('p', {}, E('label', {}, [
					reinstall, ' ',
					_('Reinstall the current version (%s) instead').format(current || '?')
				])),
				E('div', { 'class': 'right' }, [
					E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Cancel')), ' ',
					E('button', {
						'class': 'btn cbi-button cbi-button-negative',
						'click': ui.createHandlerFn(this, function () {
							var version = target();
							var tick = common.showProgress(_('Upgrading'));
							return common.runJob(common.upgrade(version), tick).then(function (st) {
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

		checkBtn.addEventListener('click', ui.createHandlerFn(this, function () { return doCheck(true); }));
		testBtn.addEventListener('click', ui.createHandlerFn(this, doTestBuild));
		upgradeBtn.addEventListener('click', ui.createHandlerFn(this, doUpgrade));
		versionSelect.addEventListener('change', renderSteps);
		setButtons();
		renderSteps();

		if (data.check_on_open !== false)
			doCheck(false);
		else
			availableBox.appendChild(E('span', {}, _('Press "Check for updates" to look for a newer version.')));

		var last = resultText(data);
		var rows = [
			row(_('Installed'), (data.release_name || ('OpenWrt ' + (current || _('unknown')))) + (data.board ? ' (' + data.board + ')' : '')),
			row(_('Available'), availableBox),
			versionRow,
			row(_('Upgrade'), phaseText(data.phase))
		];
		if (last)
			rows.push(row(_('Last result'), last));
		if (data.phase == 'failed')
			rows.push(row(_('Resume'), E('button', {
				'class': 'btn cbi-button cbi-button-action',
				'click': ui.createHandlerFn(this, function () {
					return common.resume().then(function (res) {
						if (res && res.error)
							return common.notify(common.errorText(res.error));
						window.setTimeout(function () { location.reload(); }, 750);
					});
				})
			}, _('Resume'))));
		rows.push(row('', [ checkBtn, ' ', testBtn, ' ', upgradeBtn, reason ]));

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, _('Firmware Upgrade')),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('Firmware')),
				E('div', {}, rows)
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('What happens when you press Upgrade')),
				steps,
				E('div', { 'class': 'cbi-section-descr' }, _('"Test build" runs steps 1 and 2 only and flashes nothing.'))
			])
		]);
	}
});
