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

// What the router is doing, by phase; the page says nothing about an idle router.
function phaseText(phase) {
	switch (phase) {
	case 'prepared':     return _('Image ready. Flashing the router');
	case 'await-reboot': return _('Waiting to reboot and finish preparing the disk');
	case 'waiting-disk': return _('Rebooting to finish preparing the disk');
	case 'staged':       return _('Reinstalling packages after flashing');
	case 'failed':       return _('Upgrade stopped after flashing: a first boot stage failed. Fix the problem, then click Resume.');
	default:             return phase || _('unknown');
	}
}

// The last result is shown only when an upgrade has run.
function resultText(data) {
	var from = data.from_release || '?', to = data.target_version || '?';
	switch (data.result) {
	case 'ok':       return _('Last upgrade: %s → %s, completed.').format(from, to);
	case 'warnings': return _('Last upgrade: %s → %s, completed with warnings.').format(from, to);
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
		// The package counts come from the analysis (required, chosen and hook packages are in the
		// image; the other packages of the profile are reinstalled). status has them when the
		// analysis cache is warm; otherwise the analysis runs once in the background.
		var counts = null, countsError = '';
		if (data.image_count != null && data.reinstall_count != null)
			counts = { image: data.image_count, reinstall: data.reinstall_count };
		// Known flash space and the check set to refuse: the strict promise; otherwise only a warning.
		var capacityKnown = !isNaN(parseInt(data.capacity, 10));
		var sizeStrict = capacityKnown && data.size_check !== false;

		// The state of the light check: null until it ran.
		var found = null;
		var availableBox = E('div', {});
		var versionSelect = E('select', { 'class': 'cbi-input-select' });
		var versionRow = row(_('Upgrade to'), versionSelect);
		var checkBtn = E('button', { 'class': 'btn cbi-button cbi-button-action' }, _('Check for updates'));
		var testBtn = E('button', { 'class': 'btn cbi-button cbi-button-action' }, _('Test build'));
		var upgradeBtn = E('button', { 'class': 'btn cbi-button cbi-button-negative' }, _('Upgrade…'));
		var reason = E('div', { 'class': 'cbi-value-description' }, '');
		var steps = E('ol', { 'class': 'ou-steps' });

		versionRow.style.display = 'none';

		// The version the buttons work with: the chosen one, or the current one when nothing is newer.
		function chosenVersion() {
			return (found && found.versions.length && versionSelect.value) || current;
		}

		function stepList(version) {
			var pending = countsError || _('Analyzing packages…');
			var sizeText = sizeStrict
				? _('The image must fit in flash (%s), and there must be enough RAM to download it. If either check fails, the router is not flashed.').format(common.bytes(data.capacity))
				: (capacityKnown
					? _('The image size is checked against flash (%s), but the check only warns: the router is flashed even if the image is too large. There must still be enough RAM to download the image.').format(common.bytes(data.capacity))
					: _('Flash space for the image is unknown, so the flash size check is skipped. There must be enough RAM to download the image; if RAM cannot be read, that check is skipped too.'));
			var items = [
				E('li', {}, [
					counts ? _('An OpenWrt %s image is built with the selected packages (%d).').format(version, counts.image) : pending, ' ',
					E('a', { 'href': L.url('admin/services/openwrt-upgrade/packages') }, _('Choose packages'))
				]),
				E('li', {}, sizeText),
				E('li', {}, hookNames.length
					? _('These hooks save component data: %s.').format(hookNames.join(', '))
					: _('No hooks are enabled, so they will not save component data.')),
				E('li', {}, _('The router is flashed and restarts (twice when extroot is used). The SSH session and this page drop, and the package restore continues by itself. The network will be unavailable for a few minutes.')),
				E('li', {}, counts
					? _('After reboot, %d packages are reinstalled from repositories, and hooks restore component data. See the log for results.').format(counts.reinstall)
					: pending)
			];
			return items;
		}

		function renderSteps() {
			steps.innerHTML = '';
			stepList(chosenVersion()).forEach(function (li) { steps.appendChild(li); });
		}

		// Counts from the analysis result: the rows are the top-level packages of the image and the profile.
		function loadCounts() {
			return common.runJob(common.analyze(false), null).then(function (st) {
				if (!st || st.gone || st.error) {
					countsError = st && st.error ? common.errorText(st.error) : _('No result was received from the router.');
				} else {
					var rows = (st.result && st.result.packages) || [];
					counts = { image: 0, reinstall: 0 };
					rows.forEach(function (p) {
						if (p.mode == 'baked')
							counts.image++;
						else if (p.profile)
							counts.reinstall++;
					});
				}
				renderSteps();
				setButtons();
			});
		}

		function setButtons() {
			// Also wait for the package analysis, so the confirmation never shows a pending count.
			var ready = idle && (counts || countsError);
			testBtn.disabled = !ready;
			upgradeBtn.disabled = !ready;
			if (!idle)
				reason.textContent = _('An upgrade is running or unfinished. You can only check for updates.');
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
				// Only a release version (for example 25.12.5) is compared with the releases; SNAPSHOT and rc are not.
				if (/^\d+\.\d+\.\d+$/.test(current))
					availableBox.appendChild(E('span', {}, _('You have the latest version (%s).').format(res.latest_in_branch || current || res.current_branch)));
				else
					availableBox.appendChild(E('span', {}, _('Updates are not checked for this version (%s).').format(current || '?')));
			}
			// A feed without an index for a newer release: the upgrade to it waits for the feed.
			if (res.feeds_missing)
				availableBox.appendChild(E('div', { 'class': 'cbi-section-descr' },
					_('These feeds have no packages for a newer release yet (release:list): %s').format(String(res.feeds_missing).replace(/,/g, ', '))));
			versionSelect.innerHTML = '';
			versions.forEach(function (v) {
				var label = branchOf(v) == res.current_branch ? v : _('%s (new release branch)').format(v);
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
					return showCheckError(_('No result was received from the router.'));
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
					: _('The image was built and checked. The router was not flashed.')),
				E('div', { 'class': 'cbi-section' }, [
					row(_('Target version'), r.target_version || '?'),
					row(_('Image size'), common.bytes(r.image_size)),
					row(_('Flash space for the image'), common.bytes(r.capacity)),
					row(_('Fits in flash'), fits == 'yes' ? _('yes') : (fits == 'no' ? _('no') : _('unknown'))),
					row(_('RAM check'), memory)
				]),
				fits == 'no'
					? E('p', {}, _('The image is too large for flash. On the Packages page, clear “Include in image” for some packages so they are reinstalled after flashing.'))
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
					return common.notify(_('No result was received from the router.'));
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
			var list = E('ol', { 'class': 'ou-steps' });
			var canNewer = !!(found && found.versions.length);

			function target() {
				return reinstall.checked ? current : chosenVersion();
			}

			function refresh() {
				intro.textContent = _('OpenWrt %s will be installed. Here are the steps:').format(target());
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
		if (!counts)
			loadCounts();

		if (data.check_on_open !== false)
			doCheck(false);
		else
			availableBox.appendChild(E('span', {}, _('Click “Check for updates” to look for a newer version.')));

		// The last upgrade, only when there was one. Packages that could not be installed can be retried here.
		var lastLine = null;
		var last = idle ? resultText(data) : '';
		if (last) {
			var failedPackages = data.failed_packages || 0;
			lastLine = E('div', { 'class': 'ou-last' }, [
				E('span', {}, last), ' ',
				E('a', { 'href': L.url('admin/services/openwrt-upgrade/log') }, _('View log'))
			]);
			if (failedPackages > 0)
				lastLine.appendChild(E('div', { 'class': 'ou-actions' }, [
					E('span', {}, _('Packages that could not be installed: %d.').format(failedPackages)),
					E('button', {
						'class': 'btn cbi-button cbi-button-action',
						'click': ui.createHandlerFn(this, function () {
							var tick = common.showProgress(_('Installing missing packages'));
							return common.runJob(common.retry(), tick).then(function (st) {
								ui.hideModal();
								if (!st || st.gone || st.error)
									return common.notify(st && st.error ? common.errorText(st.error) : _('No result was received from the router.'));
								location.reload();
							});
						})
					}, _('Retry package installation'))
				]));
		}

		// While an upgrade runs or waits, a banner says which stage it is in.
		var banner = null;
		if (!idle) {
			banner = E('div', { 'class': 'alert-message ' + (data.phase == 'failed' ? 'danger' : 'warning') }, [
				E('strong', {}, _('Upgrade in progress:')), ' ', phaseText(data.phase)
			]);
			if (data.phase == 'failed')
				banner.appendChild(E('div', { 'class': 'ou-actions' }, E('button', {
					'class': 'btn cbi-button cbi-button-action',
					'click': ui.createHandlerFn(this, function () {
						return common.resume().then(function (res) {
							if (res && res.error)
								return common.notify(common.errorText(res.error));
							window.setTimeout(function () { location.reload(); }, 750);
						});
					})
				}, _('Resume'))));
		}

		var rows = [
			row(_('Installed'), 'OpenWrt ' + (current || _('unknown'))),
			row(_('Available'), availableBox),
			versionRow
		];
		if (lastLine)
			rows.push(row(_('Last upgrade'), lastLine));

		return E('div', { 'class': 'cbi-map' }, [
			E('style', {}, common.CSS + '\n.ou-steps { list-style: decimal outside; padding-left: 2em; margin: .5em 0; }\n.ou-steps > li { display: list-item; list-style: decimal outside; margin: .25em 0; }'),
			E('h2', {}, _('Firmware upgrade')),
			banner || '',
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('Firmware')),
				E('div', { 'class': 'cbi-section-node' }, rows),
				E('div', { 'class': 'cbi-section-create ou-actions' }, [ checkBtn, testBtn, upgradeBtn ]),
				reason
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('Upgrade steps')),
				E('div', { 'class': 'cbi-section-node' }, steps),
				E('div', { 'class': 'cbi-section-descr' }, _('“Test build” runs only steps 1 and 2. The router is not flashed.'))
			])
		]);
	}
});
