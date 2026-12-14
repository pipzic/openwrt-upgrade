// SPDX-License-Identifier: Apache-2.0
'use strict';
'require view';
'require ui';
'require openwrt-upgrade.common as common';

// A baked row is green over any theme: the colour is translucent, so the theme background and
// text colour stay readable in the light and in the dark theme. Dependencies are hidden until the
// table gets the class ou-deps-on.
var CSS = [
	'.ou-baked, .ou-baked > .td { background-color: rgba(76, 175, 80, 0.22) !important; }',
	'.ou-dep { display: none; }',
	'.ou-deps-on .ou-dep { display: table-row; }',
	'.ou-dep > .td { font-size: 90%; opacity: 0.85; }',
	'.ou-swatch { display: inline-block; width: 1em; height: 1em; margin-right: 0.4em; vertical-align: -0.15em; border: 1px solid rgba(76, 175, 80, 0.9); background-color: rgba(76, 175, 80, 0.22); }',
	'.ou-toolbar > * { margin-right: 1em; }'
].join('\n');

return view.extend({
	handleSaveApply: null,
	handleSave:      null,
	handleReset:     null,

	load: function () {
		return Promise.resolve();
	},

	render: function () {
		var summary = E('div', { 'class': 'cbi-section-descr' }, '');
		var table = E('div', {});
		var nameInput = E('input', { 'type': 'text', 'class': 'cbi-input-text', 'placeholder': 'curl' });
		var showDeps = E('input', { 'type': 'checkbox', 'id': 'ou-show-deps' });

		showDeps.addEventListener('change', function () {
			var t = table.querySelector('table');
			if (t)
				t.classList.toggle('ou-deps-on', showDeps.checked);
		});

		// The analysis runs on the router as a background job and can take a while. The router keeps
		// the result until packages or settings change; "force" recalculates it.
		function refresh(force) {
			table.innerHTML = '';
			summary.textContent = '';
			table.appendChild(E('p', { 'class': 'spinning' }, _('Analyzing the packages...')));
			return common.runJob(common.analyze(!!force)).then(function (st) {
				table.innerHTML = '';
				if (!st || st.gone || st.error) {
					table.appendChild(E('p', {}, st && st.error ? common.errorText(st.error) : _('The router did not return the result.')));
					return;
				}
				draw(st.result || {});
			});
		}

		// Run a change, then analyze again.
		function change(promise) {
			return promise.then(function (res) {
				if (res && res.error)
					common.notify(common.errorText(res.error));
				return refresh(false);
			});
		}

		function draw(result) {
			var packages = result.packages || [];
			var est = parseInt(result.estimate, 10), cap = parseInt(result.capacity, 10);
			var known = !isNaN(est) && !isNaN(cap) && cap > 0;
			var percent = known ? Math.min(100, Math.round(est * 100 / cap)) : 0;

			summary.innerHTML = '';
			summary.appendChild(E('div', {}, _('Estimated image size: %s of %s flash capacity.').format(common.bytes(result.estimate), common.bytes(result.capacity))));
			if (known)
				summary.appendChild(E('div', { 'class': 'cbi-progressbar', 'title': percent + '%' }, E('div', { 'style': 'width:' + percent + '%' })));
			if (result.restore_size != null)
				summary.appendChild(E('div', {}, _('Installed size of the packages restored after the flash: %s.').format(common.bytes(result.restore_size))));
			if (result.fits == 'no')
				summary.appendChild(E('div', { 'class': 'alert-message warning' }, _('The image does not fit. Switch some baked packages to restore after the flash.')));
			if (result.cache == 'hit')
				summary.appendChild(E('div', {}, _('This list is from the cache. It is rebuilt when packages, settings or hooks change, after an hour, or when you press Recalculate.')));

			var rows = [];
			packages.forEach(function (p) {
				var third = p.source == 'third-party';
				var baked = p.mode == 'baked';
				var cls = baked ? ' ou-baked' : '';
				var bake = E('input', { 'type': 'checkbox' });
				bake.checked = baked;
				bake.disabled = third;
				bake.addEventListener('change', ui.createHandlerFn(this, function () {
					return change(common.imageSet(p.name, bake.checked));
				}));
				rows.push(E('tr', { 'class': 'tr' + cls }, [
					E('td', { 'class': 'td' }, p.name),
					E('td', { 'class': 'td' }, third ? _('Third-party') : _('Official')),
					E('td', { 'class': 'td' }, common.bytes(p.size)),
					E('td', { 'class': 'td' }, String(p.ndeps || 0)),
					E('td', { 'class': 'td' }, p.profile ? _('yes') : _('no')),
					E('td', { 'class': 'td', 'title': third ? _('Only official packages can be baked into the image.') : '' }, bake),
					E('td', { 'class': 'td' }, p.profile ? E('button', {
						'class': 'btn cbi-button cbi-button-remove',
						'click': ui.createHandlerFn(this, function () { return change(common.packageRemove(p.name)); })
					}, _('Remove from profile')) : '')
				]));
				// The dependencies of a baked package are baked with it.
				(p.deps || []).forEach(function (d) {
					rows.push(E('tr', { 'class': 'tr ou-dep' + cls }, [
						E('td', { 'class': 'td', 'colspan': '2', 'style': 'padding-left:' + (1 + d.depth * 1.5) + 'em' }, d.name),
						E('td', { 'class': 'td' }, common.bytes(d.size)),
						E('td', { 'class': 'td', 'colspan': '4' }, '')
					]));
				});
			});

			var t = E('table', { 'class': 'table' + (showDeps.checked ? ' ou-deps-on' : '') }, [
				E('tr', { 'class': 'tr table-titles' }, [
					E('th', { 'class': 'th' }, _('Package')),
					E('th', { 'class': 'th' }, _('Source')),
					E('th', { 'class': 'th', 'title': _('The package with all its dependencies.') }, _('Size')),
					E('th', { 'class': 'th' }, _('Dependencies')),
					E('th', { 'class': 'th' }, _('In profile')),
					E('th', { 'class': 'th' }, _('Bake into image')),
					E('th', { 'class': 'th' }, '')
				])
			].concat(rows));
			table.appendChild(t);
		}

		var addBtn = E('button', {
			'class': 'btn cbi-button cbi-button-add',
			'click': ui.createHandlerFn(this, function () {
				var name = nameInput.value.trim();
				if (!name)
					return;
				nameInput.value = '';
				return change(common.packageAdd(name));
			})
		}, _('Add to profile'));

		var refreshBtn = E('button', {
			'class': 'btn cbi-button cbi-button-action',
			'title': _('Recalculate the list now.'),
			'click': ui.createHandlerFn(this, function () { return refresh(true); })
		}, _('Recalculate'));

		refresh(false);

		return E('div', { 'class': 'cbi-map' }, [
			E('style', {}, CSS),
			E('h2', {}, _('Packages')),
			E('div', { 'class': 'cbi-map-descr' },
				_('Packages of the profile are installed again after the upgrade. A package with "Bake into image" ticked is built into the new firmware instead, together with its dependencies.')),
			E('div', { 'class': 'cbi-map-descr' }, [
				E('span', { 'class': 'ou-swatch' }), _('Green rows are baked into the image.'), ' ',
				_('Dependencies of a package are listed under it. Tick "Show dependencies" to see them.')
			]),
			summary,
			E('div', { 'class': 'ou-toolbar' }, [
				E('label', {}, [ showDeps, ' ', _('Show dependencies') ]),
				refreshBtn
			]),
			table,
			E('div', { 'class': 'cbi-section' }, [ nameInput, ' ', addBtn ])
		]);
	}
});
