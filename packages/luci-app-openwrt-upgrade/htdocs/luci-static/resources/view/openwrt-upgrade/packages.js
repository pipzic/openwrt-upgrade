// SPDX-License-Identifier: Apache-2.0
'use strict';
'require view';
'require ui';
'require openwrt-upgrade.common as common';

// Baked rows get the colour of the positive button of the active theme (see bakedColors), set on
// the table as two custom properties. Dependencies are hidden until the table gets the class
// ou-deps-on.
var CSS = [
	'.ou-baked > .td { background-color: var(--ou-baked-bg, #2e7d32) !important; color: var(--ou-baked-fg, #fff) !important; }',
	'.ou-baked > .td a { color: inherit; }',
	'.ou-dep { display: none; }',
	'.ou-deps-on .ou-dep { display: table-row; }',
	'.ou-dep > .td { font-size: 90%; }',
	'.ou-removed > .td:first-child { text-decoration: line-through; }',
	'.ou-changed > .td:first-child::after { content: " *"; font-weight: bold; }'
].join('\n');

var NAME_RE = /^[A-Za-z0-9][A-Za-z0-9+_.-]*$/;

// The background and text colour of the positive button of the theme (the "save" or "apply" green).
// The colours are read from hidden buttons at runtime, so they match every theme, light or dark.
// When nothing can be read, a fixed green is used.
function bakedColors() {
	var fallback = { bg: '#2e7d32', fg: '#ffffff' };

	function read(cls) {
		var probe = E('button', { 'class': 'btn cbi-button ' + cls, 'style': 'display:none', 'tabindex': '-1', 'aria-hidden': 'true' });
		document.body.appendChild(probe);
		var st = window.getComputedStyle(probe);
		var colors = { bg: st.backgroundColor, fg: st.color };
		document.body.removeChild(probe);
		return colors;
	}

	function transparent(c) {
		return !c || c == 'transparent' || /^rgba\(\s*\d+\s*,\s*\d+\s*,\s*\d+\s*,\s*0(\.0+)?\s*\)$/.test(c);
	}

	try {
		var plain = read('');
		var classes = [ 'cbi-button-positive', 'cbi-button-save', 'cbi-button-apply' ];
		for (var i = 0; i < classes.length; i++) {
			var c = read(classes[i]);
			if (!transparent(c.bg) && c.bg != plain.bg)
				return { bg: c.bg, fg: transparent(c.fg) ? fallback.fg : c.fg };
		}
	} catch (e) {
		// fall through to the fixed colours
	}
	return fallback;
}

function requiredText(reason) {
	if (reason == 'list')
		return _('Required: listed for inclusion in the image');
	if (reason == 'stock')
		return _('Stock firmware package: included in the image so it is not reinstalled after flashing');
	if (String(reason).indexOf('hook:') == 0)
		return _('Required by hook %s').format(String(reason).slice(5));
	return _('Required');
}

return view.extend({
	load: function () {
		return Promise.resolve();
	},

	render: function () {
		var self = this;
		var summary = E('div', { 'class': 'cbi-section-descr' }, '');
		var table = E('div', {});
		var changesNote = E('div', { 'class': 'alert-message warning', 'style': 'display:none' },
			_('You have unsaved changes. Click Save to save them and recalculate, or Reset to discard them.'));
		var nameInput = E('input', { 'type': 'text', 'class': 'cbi-input-text', 'placeholder': 'curl' });
		var showDeps = E('input', { 'type': 'checkbox', 'id': 'ou-show-deps' });

		// What the router reported, and the changes made on this page that are not saved yet.
		var base = [], required = {}, result = {};
		var draft = { bake: {}, remove: {}, add: {} };

		function dirty() {
			return Object.keys(draft.bake).length + Object.keys(draft.remove).length + Object.keys(draft.add).length > 0;
		}

		showDeps.addEventListener('change', function () {
			var t = table.querySelector('table');
			if (t)
				t.classList.toggle('ou-deps-on', showDeps.checked);
		});

		// The analysis runs on the router as a background job and can take a while. The router keeps
		// the result until packages or settings change; "force" recalculates it.
		function refresh(force) {
			draft = { bake: {}, remove: {}, add: {} };
			table.innerHTML = '';
			summary.textContent = '';
			changesNote.style.display = 'none';
			table.appendChild(E('p', { 'class': 'spinning' }, _('Analyzing packages…')));
			return common.runJob(common.analyze(!!force)).then(function (st) {
				table.innerHTML = '';
				if (!st || st.gone || st.error) {
					table.appendChild(E('p', {}, st && st.error ? common.errorText(st.error) : _('No result was received from the router.')));
					return;
				}
				result = st.result || {};
				base = result.packages || [];
				required = result.required || {};
				drawSummary();
				draw();
			});
		}

		function drawSummary() {
			var est = parseInt(result.estimate, 10), cap = parseInt(result.capacity, 10);
			var known = !isNaN(est) && !isNaN(cap) && cap > 0;
			var percent = known ? Math.min(100, Math.round(est * 100 / cap)) : 0;

			summary.innerHTML = '';
			summary.appendChild(E('div', {}, _('Estimated image size: %s. Flash space for the image: %s.').format(common.bytes(result.estimate), common.bytes(result.capacity))));
			if (known)
				summary.appendChild(E('div', { 'class': 'cbi-progressbar', 'title': percent + '%' }, E('div', { 'style': 'width:' + percent + '%' })));
			if (result.restore_size != null)
				summary.appendChild(E('div', {}, _('Space needed for packages reinstalled after flashing: %s.').format(common.bytes(result.restore_size))));
			if (result.fits == 'no')
				summary.appendChild(E('div', { 'class': 'alert-message warning' }, _('The image is too large for flash. Clear “Include in image” for some packages so they are reinstalled after flashing.')));
			if (result.cache == 'hit')
				summary.appendChild(E('div', {}, _('This list is cached. On the next load, it is recalculated if packages, settings or hooks have changed, or if the cache is an hour old. Click Recalculate to update it now.')));
		}

		// A change of the draft only redraws the table from the data already known.
		function touch() {
			changesNote.style.display = dirty() ? '' : 'none';
			draw();
		}

		function toggleBake(p, checked) {
			if (checked == (p.mode == 'baked'))
				delete draft.bake[p.name];
			else
				draft.bake[p.name] = checked;
			touch();
		}

		function toggleRemove(p) {
			if (draft.add[p.name])
				delete draft.add[p.name];
			else if (draft.remove[p.name])
				delete draft.remove[p.name];
			else
				draft.remove[p.name] = true;
			touch();
		}

		function addName(name) {
			var known = null;
			base.forEach(function (p) { if (p.name == name) known = p; });
			if (!NAME_RE.test(name) || name.length > 64)
				return common.notify(_('Invalid package name.'), 'warning');
			if (known && known.profile && !draft.remove[name])
				return common.notify(_('%s is already in the profile.').format(name), 'warning');
			if (draft.remove[name])
				delete draft.remove[name];
			else
				draft.add[name] = true;
			touch();
		}

		function draw() {
			var colors = bakedColors();
			var rows = [];
			var list = base.slice();

			// Packages added on this page are not known to the router yet: they get a row without sizes.
			Object.keys(draft.add).forEach(function (name) {
				if (!base.some(function (p) { return p.name == name; }))
					list.push({ name: name, mode: 'restore', profile: false, isNew: true, deps: [] });
			});

			list.forEach(function (p) {
				var third = p.source == 'third-party';
				var lock = required[p.name];
				var baked = lock ? true : (p.name in draft.bake ? draft.bake[p.name] : p.mode == 'baked');
				var inProfile = draft.remove[p.name] ? false : (draft.add[p.name] ? true : !!p.profile);
				var changed = (p.name in draft.bake) || !!draft.remove[p.name] || !!draft.add[p.name];
				var cls = (baked ? ' ou-baked' : '') + (changed ? ' ou-changed' : '') + (draft.remove[p.name] ? ' ou-removed' : '');
				var bake = E('input', { 'type': 'checkbox' });
				var title = '';
				bake.checked = baked;
				if (lock) {
					bake.disabled = true;
					title = requiredText(lock);
				} else if (p.isNew) {
					bake.disabled = true;
					title = _('Save your changes before including this package in the image.');
				} else if (third) {
					bake.disabled = true;
					title = _('Only official packages can be included in the image.');
				}
				bake.addEventListener('change', function () { toggleBake(p, bake.checked); });

				var action = '';
				if (draft.add[p.name] || draft.remove[p.name] || inProfile)
					action = E('button', {
						'class': 'btn cbi-button ' + (draft.add[p.name] || draft.remove[p.name] ? 'cbi-button-neutral' : 'cbi-button-remove'),
						'click': function () { toggleRemove(p); }
					}, draft.add[p.name] ? _('Cancel') : (draft.remove[p.name] ? _('Undo') : _('Remove from profile')));

				rows.push(E('tr', { 'class': 'tr' + cls, 'title': changed ? _('Unsaved changes') : '' }, [
					E('td', { 'class': 'td', 'data-title': _('Package') }, p.name),
					E('td', { 'class': 'td', 'data-title': _('Source') }, p.isNew ? '' : (third ? _('Third-party') : _('Official'))),
					E('td', { 'class': 'td', 'data-title': _('Size') }, p.isNew ? '' : common.bytes(p.size)),
					E('td', { 'class': 'td', 'data-title': _('Dependencies') }, p.isNew ? '' : String(p.ndeps || 0)),
					E('td', { 'class': 'td', 'data-title': _('In profile') }, inProfile ? _('yes') : _('no')),
					E('td', { 'class': 'td', 'data-title': _('Include in image'), 'title': title }, bake),
					E('td', { 'class': 'td', 'data-title': '' }, action)
				]));
				// The dependencies of a baked package are baked with it.
				(p.deps || []).forEach(function (d) {
					rows.push(E('tr', { 'class': 'tr ou-dep' + (baked ? ' ou-baked' : '') }, [
						E('td', { 'class': 'td', 'colspan': '2', 'style': 'padding-left:' + (1 + d.depth * 1.5) + 'em' }, d.name),
						E('td', { 'class': 'td', 'data-title': _('Size') }, common.bytes(d.size)),
						E('td', { 'class': 'td', 'colspan': '4' }, '')
					]));
				});
			});

			var t = E('table', { 'class': 'table cbi-section-table ou-table' + (showDeps.checked ? ' ou-deps-on' : '') }, [
				E('tr', { 'class': 'tr table-titles cbi-section-table-titles' }, [
					E('th', { 'class': 'th' }, _('Package')),
					E('th', { 'class': 'th' }, _('Source')),
					E('th', { 'class': 'th', 'title': _('Installed size, including all dependencies.') }, _('Size')),
					E('th', { 'class': 'th' }, _('Dependencies')),
					E('th', { 'class': 'th' }, _('In profile')),
					E('th', { 'class': 'th' }, _('Include in image')),
					E('th', { 'class': 'th' }, '')
				])
			].concat(rows));
			t.style.setProperty('--ou-baked-bg', colors.bg);
			t.style.setProperty('--ou-baked-fg', colors.fg);
			table.innerHTML = '';
			table.appendChild(t);
		}

		// Save: all changes go to the router in one call, then the list is calculated once.
		this.handleSave = function () {
			if (!dirty())
				return Promise.resolve();
			var plan = { remove: [], add: [], image_remove: [], image_add: [] };
			Object.keys(draft.remove).forEach(function (n) { plan.remove.push(n); });
			Object.keys(draft.add).forEach(function (n) { plan.add.push(n); });
			Object.keys(draft.bake).forEach(function (n) { (draft.bake[n] ? plan.image_add : plan.image_remove).push(n); });
			ui.showModal(_('Saving'), [ E('p', { 'class': 'spinning' }, _('Applying changes…')) ]);
			return common.packagesApply(plan.remove, plan.add, plan.image_remove, plan.image_add).then(function (res) {
				ui.hideModal();
				if (res && res.error)
					common.notify(common.errorText(res.error));
				return refresh(false);
			}, function (e) {
				ui.hideModal();
				common.notify((e && e.message) || _('Unknown error'));
				return refresh(false);
			});
		};

		this.handleReset = function () {
			draft = { bake: {}, remove: {}, add: {} };
			touch();
			return Promise.resolve();
		};

		this.handleSaveApply = null;

		window.addEventListener('beforeunload', function (ev) {
			if (!dirty())
				return;
			ev.preventDefault();
			ev.returnValue = '';
		});

		var addBtn = E('button', {
			'class': 'btn cbi-button cbi-button-add',
			'click': function () {
				var name = nameInput.value.trim();
				if (!name)
					return;
				nameInput.value = '';
				addName(name);
			}
		}, _('Add to profile'));

		var refreshBtn = E('button', {
			'class': 'btn cbi-button cbi-button-action',
			'title': _('Recalculate the list now.'),
			'click': ui.createHandlerFn(this, function () {
				if (dirty())
					return common.notify(_('Save or reset your changes first.'), 'warning');
				return refresh(true);
			})
		}, _('Recalculate'));

		refresh(false);

		return E('div', { 'class': 'cbi-map' }, [
			E('style', {}, common.CSS + '\n' + CSS),
			E('h2', {}, _('Packages')),
			E('div', { 'class': 'cbi-map-descr' },
				_('Packages in the profile are reinstalled after flashing. Select “Include in image” to include a package and its dependencies in the firmware image instead.')),
			E('div', { 'class': 'cbi-map-descr' },
				_('The profile lists packages installed in addition to those in the stock firmware.')),
			changesNote,
			E('div', { 'class': 'cbi-section' }, [
				summary,
				E('div', { 'class': 'cbi-section-node' }, [
					E('div', { 'class': 'ou-actions' }, [
						E('label', {}, [ showDeps, ' ', _('Show dependencies') ]),
						refreshBtn
					]),
					table
				]),
				E('div', { 'class': 'cbi-section-create ou-actions' }, [ nameInput, addBtn ])
			])
		]);
	}
});
