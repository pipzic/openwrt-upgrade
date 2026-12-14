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

		m = new form.Map(CONFIG, _('Upgrade settings'),
			_('These settings apply to the next upgrade and the background service. Choose packages to include in the image on the Packages page, and manage hooks on the Hooks page.'));

		s = m.section(form.NamedSection, 'main', 'settings', _('Main settings'));
		s.anonymous = true;

		o = s.option(form.Flag, 'check_on_open', _('Check for updates when the page opens'),
			_('Opening the Status page checks for newer firmware. Results are cached for 15 minutes. No firmware image is built or downloaded.'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Flag, 'autosave', _('Save the package profile automatically'),
			_('The service checks the profile once a minute and saves it only if it has changed.'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Value, 'min_overlay_kb', _('Space reserved for the new overlay (KiB)'),
			_('This space is reserved before checking whether the image fits in flash. Default: 2048.'));
		o.datatype = 'uinteger';
		o.placeholder = '2048';

		o = s.option(form.Flag, 'size_check', _('Block flashing if the image does not fit'),
			_('If disabled, an image that exceeds the flash space available for it produces only a warning.'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Value, 'hook_timeout', _('Hook time limit (seconds)'),
			_('Maximum run time for each hook. Default: 600.'));
		o.datatype = 'and(uinteger,min(1))';
		o.placeholder = '600';

		o = s.option(form.Value, 'retry_limit', _('Retry limit'),
			_('Maximum number of retries when a hook requests another attempt. Default: 10.'));
		o.datatype = 'uinteger';
		o.placeholder = '10';

		s = m.section(form.NamedSection, 'extroot', 'extroot', _('External overlay disk'));
		s.anonymous = true;

		o = s.option(form.DynamicList, 'keep', _('Directories to move unchanged'),
			_('These directories are moved unchanged to the external disk. Default: /opt.'));
		o.placeholder = '/opt';
		o.validate = function (section_id, value) {
			if (value == '' || /^\/[^\s]*$/.test(value))
				return true;
			return _('Enter an absolute path');
		};

		return m.render();
	}
});
