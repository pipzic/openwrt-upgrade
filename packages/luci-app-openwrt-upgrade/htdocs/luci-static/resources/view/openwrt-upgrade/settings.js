// SPDX-License-Identifier: Apache-2.0
'use strict';
'require view';
'require form';
'require uci';

var CONFIG = 'openwrt-upgrade';

return view.extend({
	load: function () {
		return uci.load(CONFIG);
	},

	render: function () {
		var m, s, o;

		m = new form.Map(CONFIG, _('Upgrade Settings'),
			_('These settings apply to the next upgrade and to the background service. Baked packages are chosen on the Packages page and hooks on the Hooks page.'));

		s = m.section(form.NamedSection, 'main', 'settings', _('Main settings'));
		s.anonymous = true;

		o = s.option(form.Flag, 'check_on_open', _('Check for updates when the page opens'),
			_('The Status page looks for a newer firmware every time it is opened (the answer is kept for 15 minutes). Nothing is built or downloaded.'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Flag, 'autosave', _('Save the package profile automatically'),
			_('The service updates the profile once a minute and writes files only when something changed.'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Value, 'min_overlay_kb', _('Room kept for the new overlay (KiB)'),
			_('Subtracted from the flash capacity when the image size is checked. Default: 2048.'));
		o.datatype = 'uinteger';
		o.placeholder = '2048';

		o = s.option(form.Flag, 'size_check', _('Refuse an image that does not fit'),
			_('If disabled, an image larger than the flash capacity only produces a warning.'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Value, 'hook_timeout', _('Hook time limit (seconds)'),
			_('How long one hook may run. Default: 600.'));
		o.datatype = 'and(uinteger,min(1))';
		o.placeholder = '600';

		o = s.option(form.Value, 'retry_limit', _('Retry limit'),
			_('How many times a hook that asks to try again later is retried. Default: 10.'));
		o.datatype = 'uinteger';
		o.placeholder = '10';

		s = m.section(form.NamedSection, 'extroot', 'extroot', _('External overlay disk'));
		s.anonymous = true;

		o = s.option(form.DynamicList, 'keep', _('Directories moved as they are'),
			_('These directories are moved to the external disk unchanged. Default: /opt.'));
		o.placeholder = '/opt';
		o.validate = function (section_id, value) {
			if (value == '' || /^\/[^\s]*$/.test(value))
				return true;
			return _('Enter an absolute path');
		};

		return m.render();
	}
});
