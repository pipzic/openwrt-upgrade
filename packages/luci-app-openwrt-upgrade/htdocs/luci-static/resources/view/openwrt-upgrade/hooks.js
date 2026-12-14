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
	'\t\t# Print the names of the packages to bake into the image, one per line.',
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
	case 'user':     return _('User');
	case 'override': return _('Built-in, modified');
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
			var nameInput = E('input', { 'type': 'text', 'class': 'cbi-input-text', 'placeholder': '60-mine', 'style': 'width:20em', 'value': file });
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
							return showError(_('The hook was not saved.') + ' ' + common.errorText(res.error));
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
							_('Two digits, a dash and a name of lowercase Latin letters, digits, _ and -. The number sets the order of the hooks. Example: 60-mine.')) : ''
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
				[ 'image-packages', _('Before the image is built: print the names of the packages to bake into the image, one per line.') ],
				[ 'pre-upgrade', _('After the image is downloaded, before the flash: save the state. Exit code 1 cancels the upgrade.') ],
				[ 'firstboot', _('First boot after the flash. Exit code 3 asks for a reboot.') ],
				[ 'pre-restore', _('Before the packages are installed again.') ],
				[ 'post-restore', _('After the packages are installed: restore the state.') ]
			];

			return E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('How hooks work')),
				E('p', {}, _('A hook is a small shell script that saves and restores the state of one component (for example Docker) around an upgrade.')),
				E('ul', {}, [
					E('li', {}, _('Built-in hooks come with the package. Editing one saves your own copy with the same file name, which replaces the built-in hook. "Reset to default" removes your copy.')),
					E('li', {}, _('Your own hooks are stored in /etc/openwrt-upgrade/hooks.d and survive a flash.')),
					E('li', {}, _('Deleting a built-in hook disables and hides it. You can bring it back from the list of deleted hooks.')),
					E('li', {}, _('Hooks run in the order of the number in the file name (NN-name), as: sh <file> <event>.')),
					E('li', {}, _('To make your own hook, press "Create hook": the editor opens with a template.'))
				]),
				E('table', { 'class': 'table' }, [
					E('tr', { 'class': 'tr table-titles' }, [
						E('th', { 'class': 'th' }, _('Event')),
						E('th', { 'class': 'th' }, _('When it is called'))
					])
				].concat(events.map(function (e) {
					return E('tr', { 'class': 'tr' }, [
						E('td', { 'class': 'td' }, E('code', {}, e[0])),
						E('td', { 'class': 'td' }, e[1])
					]);
				}))),
				E('ul', {}, [
					E('li', {}, _('Exit codes: 0 - success, 1 - failure, 3 - a reboot is needed (firstboot only), 75 - try again later.')),
					E('li', {}, _('A hook must exit with 0 on an event it does not handle.')),
					E('li', {}, _('Environment variables: OU_EVENT, OU_STATE_DIR (a private directory of the hook), OU_FROM_RELEASE, OU_TO_RELEASE, OU_BACKUP_ID, OU_ROOT.')),
					E('li', {}, _('A line that starts with "warning:" is shown as a warning in the log.'))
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
					}, _('Edit')), ' '
				];
				toggle.checked = h.enabled;
				toggle.addEventListener('change', ui.createHandlerFn(this, function () {
					return common.hookEnable(h.name, toggle.checked).then(failure);
				}));
				if (h.source == 'override')
					actions.push(E('button', {
						'class': 'btn cbi-button',
						'click': ui.createHandlerFn(this, function () {
							ask(_('Reset to default'), _('Reset the hook %s to the built-in text? Your changes are lost.').format(h.name),
								_('Reset to default'), function () { return common.hookRestore(h.name); });
						})
					}, _('Reset to default')), ' ');
				actions.push(E('button', {
					'class': 'btn cbi-button cbi-button-remove',
					'click': ui.createHandlerFn(this, function () {
						var text = h.source == 'user'
							? _('Delete the hook %s? The file is removed.').format(h.name)
							: _('Delete the built-in hook %s? It is disabled and hidden, and your changes to it are discarded. You can restore it later.').format(h.name);
						ask(_('Delete hook'), text, _('Delete'), function () { return common.hookDelete(h.name); });
					})
				}, _('Delete')));
				return E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td' }, h.name),
					E('td', { 'class': 'td' }, sourceText(h.source)),
					E('td', { 'class': 'td' }, toggle),
					E('td', { 'class': 'td' }, h.last || ''),
					E('td', { 'class': 'td' }, actions)
				]);
			});

			var parts = [
				active.length ? E('table', { 'class': 'table' }, [
					E('tr', { 'class': 'tr table-titles' }, [
						E('th', { 'class': 'th' }, _('Name')),
						E('th', { 'class': 'th' }, _('Source')),
						E('th', { 'class': 'th' }, _('Enabled')),
						E('th', { 'class': 'th' }, _('Last result')),
						E('th', { 'class': 'th' }, '')
					])
				].concat(rows)) : E('p', {}, E('em', {}, _('There are no hooks.'))),
				E('div', { 'class': 'cbi-page-actions' }, E('button', {
					'class': 'btn cbi-button cbi-button-add',
					'click': ui.createHandlerFn(this, function () { openEditor('', TEMPLATE, true); })
				}, _('Create hook')))
			];

			if (deleted.length)
				parts.push(E('details', { 'class': 'cbi-section' }, [
					E('summary', {}, _('Deleted hooks') + ' (' + deleted.length + ')'),
					E('table', { 'class': 'table' }, deleted.map(function (h) {
						return E('tr', { 'class': 'tr' }, [
							E('td', { 'class': 'td' }, h.name),
							E('td', { 'class': 'td' }, E('button', {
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
			E('h2', {}, _('Hooks')),
			help(),
			content
		]);
	}
});
