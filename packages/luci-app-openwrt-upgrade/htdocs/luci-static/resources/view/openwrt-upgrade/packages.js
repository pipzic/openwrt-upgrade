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
		return Promise.resolve();
	},

	render: function () {
		var summary = E('div', { 'class': 'cbi-section-descr' }, '');
		var table = E('div', {});
		var nameInput = E('input', { 'type': 'text', 'class': 'cbi-input-text', 'placeholder': 'curl' });

		// The analysis runs on the router as a background job and can take a while.
		function refresh() {
			table.innerHTML = '';
			summary.textContent = '';
			table.appendChild(E('p', { 'class': 'spinning' }, _('Analyzing the packages...')));
			return common.runJob(common.analyze()).then(function (st) {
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
				return refresh();
			});
		}

		function draw(result) {
			var packages = result.packages || [];
			var est = parseInt(result.estimate, 10), cap = parseInt(result.capacity, 10);
			var known = !isNaN(est) && !isNaN(cap) && cap > 0;
			var percent = known ? Math.min(100, Math.round(est * 100 / cap)) : 0;

			summary.innerHTML = '';
			summary.appendChild(E('div', {}, _('Estimated image: %s of %s flash capacity.').format(common.bytes(result.estimate), common.bytes(result.capacity))));
			if (known)
				summary.appendChild(E('div', { 'class': 'cbi-progressbar', 'title': percent + '%' }, E('div', { 'style': 'width:' + percent + '%' })));
			if (result.fits == 'no')
				summary.appendChild(E('div', { 'class': 'alert-message warning' }, _('The image does not fit. Move baked packages to restore.')));

			var rows = packages.map(function (p) {
				var third = p.source == 'third-party';
				var bake = E('input', { 'type': 'checkbox' });
				bake.checked = p.mode == 'baked';
				bake.disabled = third;
				bake.addEventListener('change', ui.createHandlerFn(this, function () {
					return change(common.imageSet(p.name, bake.checked));
				}));
				return E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td' }, p.name),
					E('td', { 'class': 'td' }, third ? _('third-party') : _('official')),
					E('td', { 'class': 'td' }, common.bytes(p.size)),
					E('td', { 'class': 'td' }, p.profile ? _('yes') : _('no')),
					E('td', { 'class': 'td', 'title': third ? _('Only official packages can be baked into the image.') : '' }, bake),
					E('td', { 'class': 'td' }, p.profile ? E('button', {
						'class': 'btn cbi-button cbi-button-remove',
						'click': ui.createHandlerFn(this, function () { return change(common.packageRemove(p.name)); })
					}, _('Remove')) : '')
				]);
			});

			table.appendChild(E('table', { 'class': 'table' }, [
				E('tr', { 'class': 'tr table-titles' }, [
					E('th', { 'class': 'th' }, _('Package')),
					E('th', { 'class': 'th' }, _('Source')),
					E('th', { 'class': 'th' }, _('Size')),
					E('th', { 'class': 'th' }, _('In profile')),
					E('th', { 'class': 'th' }, _('Bake into image')),
					E('th', { 'class': 'th' }, '')
				])
			].concat(rows)));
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

		refresh();

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, _('Packages')),
			E('div', { 'class': 'cbi-map-descr' },
				_('Packages in the profile are restored after an upgrade. Packages marked "bake into image" are built into the new firmware instead.')),
			summary,
			table,
			E('div', { 'class': 'cbi-section' }, [ nameInput, ' ', addBtn ])
		]);
	}
});
