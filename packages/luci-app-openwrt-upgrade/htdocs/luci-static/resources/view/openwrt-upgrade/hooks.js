// SPDX-License-Identifier: Apache-2.0
'use strict';
'require view';
'require ui';
'require openwrt-upgrade.common as common';

// The text of a new hook. scripts/check.sh extracts it and runs "sh -n" on it.
// TEMPLATE-BEGIN
var TEMPLATE = [
	'#!/bin/sh',
	'# Hook template: called as "sh <this file> <event>".',
	'# Events: image-packages, pre-upgrade, firstboot, pre-restore, post-restore.',
	'# Exit codes: 0 ok, 1 failure, 3 reboot needed (firstboot only), 75 try again later.',
	'# Environment: OU_EVENT, OU_STATE_DIR (a private directory of this hook), OU_FROM_RELEASE,',
	'# OU_TO_RELEASE, OU_BACKUP_ID, OU_ROOT.',
	'# A line "warning: text" on stdout or stderr is shown as a warning in the log.',
	'',
	'set -eu',
	'',
	'case ${1-} in',
	'\timage-packages)',
	'\t\t# Print the names of the packages to include in the image, one per line.',
	'\t\t;;',
	'\tpre-upgrade)',
	'\t\t# Save the state into "$OU_STATE_DIR". Exit 1 cancels the upgrade.',
	'\t\t;;',
	'\tfirstboot)',
	'\t\t# First boot after the flash.',
	'\t\t;;',
	'\tpre-restore)',
	'\t\t# Before the packages are installed again.',
	'\t\t;;',
	'\tpost-restore)',
	'\t\t# Restore the state from "$OU_STATE_DIR". Exit 75 to be called again later.',
	'\t\t;;',
	'\t*)',
	'\t\t# Any other event: do nothing.',
	'\t\t;;',
	'esac',
	'exit 0',
	''
].join('\n');
// TEMPLATE-END

var NAME_RE = /^[0-9][0-9]-[a-z0-9][a-z0-9_-]*$/;

function sourceText(source) {
	switch (source) {
	case 'user':     return _('User-defined');
	case 'override': return _('Modified built-in');
	default:         return _('Built-in');
	}
}

return view.extend({
	handleSaveApply: null,
	handleSave:      null,
	handleReset:     null,

	load: function () {
		return common.hooks();
	},

	render: function (data) {
		var content = E('div', {});

		function failure(res) {
			if (res && res.error)
				common.notify(common.errorText(res.error));
			return redraw();
		}

		function redraw() {
			return common.hooks().then(function (res) {
				draw((res && res.hooks) || []);
			});
		}

		// The editor is a dialog. "file" is the file name; it can be typed only for a new hook.
		function openEditor(file, text, isNew) {
			var error = E('div', { 'class': 'alert-message danger', 'style': 'display:none' }, '');
			var nameInput = E('input', { 'type': 'text', 'class': 'cbi-input-text', 'placeholder': '60-mine', 'style': 'width:20em;max-width:100%', 'value': file });
			var area = E('textarea', {
				'class': 'cbi-input-textarea',
				'rows': '22',
				'wrap': 'off',
				'spellcheck': 'false',
				'style': 'width:100%;font-family:monospace;white-space:pre;tab-size:4'
			}, text);
			if (!isNew)
				nameInput.readOnly = true;

			function showError(msg) {
				error.textContent = msg;
				error.style.display = '';
			}

			var save = E('button', {
				'class': 'btn cbi-button cbi-button-save',
				'click': ui.createHandlerFn(this, function () {
					var name = nameInput.value.trim();
					error.style.display = 'none';
					if (!NAME_RE.test(name))
						return showError(_('Invalid file name.'));
					return common.hookSave(name, area.value).then(function (res) {
						if (res && res.error)
							return showError(_('Could not save the hook.') + ' ' + common.errorText(res.error));
						ui.hideModal();
						return redraw();
					});
				})
			}, _('Save'));

			ui.showModal(isNew ? _('Create hook') : _('Edit hook %s').format(file), [
				error,
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title' }, _('File name')),
					E('div', { 'class': 'cbi-value-field' }, [
						nameInput,
						isNew ? E('div', { 'class': 'cbi-value-description' },
							_('Use two digits, a hyphen, then a name made of lowercase Latin letters, digits, _ and -. The number sets the run order. Example: 60-mine.')) : ''
					])
				]),
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title' }, _('Script')),
					E('div', { 'class': 'cbi-value-field' }, area)
				]),
				E('div', { 'class': 'right' }, [
					E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Cancel')), ' ',
					save
				])
			]);
		}

		function edit(h) {
			return common.hookGet(h.name).then(function (res) {
				if (!res || res.error)
					return common.notify(common.errorText(res && res.error));
				openEditor(res.file, res.content || '', false);
			});
		}

		function ask(title, text, label, action) {
			ui.showModal(title, [
				E('p', {}, text),
				E('div', { 'class': 'right' }, [
					E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Cancel')), ' ',
					E('button', {
						'class': 'btn cbi-button cbi-button-negative',
						'click': ui.createHandlerFn(this, function () {
							ui.hideModal();
							return action().then(failure);
						})
					}, label)
				])
			]);
		}

		function help() {
			var events = [
				[ 'image-packages', _('Before the image is built: output package names to include in the image, one per line.') ],
				[ 'pre-upgrade', _('After the image is downloaded, before flashing: save component data. Exit code 1 cancels the upgrade.') ],
				[ 'firstboot', _('First boot after flashing. Exit code 3 requests a reboot.') ],
				[ 'pre-restore', _('Before packages are reinstalled.') ],
				[ 'post-restore', _('After packages are installed: restore component data.') ]
			];

			return E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('How hooks work')),
				E('p', {}, _('A hook is a shell script that saves a component’s data (for example, Docker data) before an upgrade and restores it afterwards.')),
				E('ul', {}, [
					E('li', {}, _('Built-in hooks are included with the package. Editing one saves a user copy with the same file name, which runs in place of the built-in hook. “Reset to default” removes that copy.')),
					E('li', {}, _('User hooks are stored in /etc/openwrt-upgrade/hooks.d and kept when the router is flashed.')),
					E('li', {}, _('Deleting a built-in hook disables and hides it. You can restore it from Deleted hooks.')),
					E('li', {}, _('Hooks run in the order set by the number in the file name (NN-name), using: sh <file> <event>.')),
					E('li', {}, _('Click “Create hook” to open the editor with a template.'))
				]),
				E('table', { 'class': 'table cbi-section-table ou-table' }, [
					E('tr', { 'class': 'tr table-titles' }, [
						E('th', { 'class': 'th' }, _('Event')),
						E('th', { 'class': 'th' }, _('When it runs'))
					])
				].concat(events.map(function (e) {
					return E('tr', { 'class': 'tr' }, [
						E('td', { 'class': 'td', 'data-title': _('Event') }, E('code', {}, e[0])),
						E('td', { 'class': 'td', 'data-title': _('When it runs') }, e[1])
					]);
				}))),
				E('ul', {}, [
					E('li', {}, _('Exit codes: 0 — success; 1 — failure; 3 — reboot required (firstboot only); 75 — retry later.')),
					E('li', {}, _('For events it does not handle, a hook must exit with code 0.')),
					E('li', {}, _('Environment variables: OU_EVENT, OU_STATE_DIR (this hook’s data directory), OU_FROM_RELEASE, OU_TO_RELEASE, OU_BACKUP_ID, OU_ROOT.')),
					E('li', {}, _('Lines starting with “warning:” appear as warnings in the log.'))
				])
			]);
		}

		function draw(hooks) {
			var active = hooks.filter(function (h) { return !h.deleted; });
			var deleted = hooks.filter(function (h) { return h.deleted; });
			var rows = active.map(function (h) {
				var toggle = E('input', { 'type': 'checkbox' });
				var actions = [
					E('button', {
						'class': 'btn cbi-button cbi-button-action',
						'click': ui.createHandlerFn(this, function () { return edit(h); })
					}, _('Edit'))
				];
				toggle.checked = h.enabled;
				toggle.addEventListener('change', ui.createHandlerFn(this, function () {
					return common.hookEnable(h.name, toggle.checked).then(failure);
				}));
				if (h.source == 'override')
					actions.push(E('button', {
						'class': 'btn cbi-button',
						'click': ui.createHandlerFn(this, function () {
							ask(_('Reset to default'), _('Reset hook %s to the built-in version? Your changes will be discarded.').format(h.name),
								_('Reset to default'), function () { return common.hookRestore(h.name); });
						})
					}, _('Reset to default')));
				actions.push(E('button', {
					'class': 'btn cbi-button cbi-button-remove',
					'click': ui.createHandlerFn(this, function () {
						var text = h.source == 'user'
							? _('Delete hook %s? Its file will be removed.').format(h.name)
							: _('Delete built-in hook %s? It will be disabled and hidden, and your changes will be discarded. You can restore it later.').format(h.name);
						ask(_('Delete hook'), text, _('Delete'), function () { return common.hookDelete(h.name); });
					})
				}, _('Delete')));
				return E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td', 'data-title': _('Name') }, h.name),
					E('td', { 'class': 'td', 'data-title': _('Source') }, sourceText(h.source)),
					E('td', { 'class': 'td', 'data-title': _('Enabled') }, toggle),
					E('td', { 'class': 'td', 'data-title': _('Last result'), 'title': h.last ? '' : _('Not run yet') }, h.last || '—'),
					E('td', { 'class': 'td', 'data-title': '' }, E('div', { 'class': 'ou-actions' }, actions))
				]);
			});

			var parts = [
				active.length ? E('table', { 'class': 'table cbi-section-table ou-table' }, [
					E('tr', { 'class': 'tr table-titles' }, [
						E('th', { 'class': 'th' }, _('Name')),
						E('th', { 'class': 'th' }, _('Source')),
						E('th', { 'class': 'th' }, _('Enabled')),
						E('th', { 'class': 'th' }, _('Last result')),
						E('th', { 'class': 'th' }, '')
					])
				].concat(rows)) : E('p', {}, E('em', {}, _('No hooks available.'))),
				E('div', { 'class': 'cbi-section-create ou-actions' }, E('button', {
					'class': 'btn cbi-button cbi-button-add',
					'click': ui.createHandlerFn(this, function () { openEditor('', TEMPLATE, true); })
				}, _('Create hook')))
			];

			if (deleted.length)
				parts.push(E('details', { 'class': 'cbi-section' }, [
					E('summary', {}, _('Deleted hooks') + ' (' + deleted.length + ')'),
					E('table', { 'class': 'table cbi-section-table ou-table' }, deleted.map(function (h) {
						return E('tr', { 'class': 'tr' }, [
							E('td', { 'class': 'td', 'data-title': _('Name') }, h.name),
							E('td', { 'class': 'td', 'data-title': '' }, E('button', {
								'class': 'btn cbi-button cbi-button-action',
								'click': ui.createHandlerFn(this, function () { return common.hookRestore(h.name).then(failure); })
							}, _('Restore')))
						]);
					}))
				]));

			content.innerHTML = '';
			parts.forEach(function (n) { content.appendChild(n); });
		}

		draw((data && data.hooks) || []);

		return E('div', { 'class': 'cbi-map' }, [
			E('style', {}, common.CSS),
			E('h2', {}, _('Hooks')),
			help(),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('Installed hooks')),
				E('div', { 'class': 'cbi-section-node' }, content)
			])
		]);
	}
});
