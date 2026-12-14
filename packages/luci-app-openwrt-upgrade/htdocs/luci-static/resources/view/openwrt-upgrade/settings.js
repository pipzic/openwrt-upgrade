// SPDX-License-Identifier: Apache-2.0
'use strict';
'require view';
'require form';
'require uci';
'require openwrt-upgrade.common as common';

var CONFIG = 'openwrt-upgrade';

// The names in the disabled_hook list, whether uci gives an array or a string.
function disabledHooks() {
	var v = uci.get(CONFIG, 'main', 'disabled_hook');
	return Array.isArray(v) ? v.slice() : (v ? String(v).split(/\s+/) : []);
}

return view.extend({
	load: function () {
		return Promise.all([ uci.load(CONFIG), common.hooks() ]);
	},

	render: function (data) {
		var hooks = (data[1] && data[1].hooks) || [];
		var m, s, o;

		m = new form.Map(CONFIG, _('Upgrade Settings'),
			_('These settings apply to the next upgrade and to the background service.'));

		s = m.section(form.NamedSection, 'main', 'settings', _('Main settings'));
		s.anonymous = true;

		o = s.option(form.Flag, 'autosave', _('Save the package profile automatically'),
			_('The service updates the profile once a minute and writes files only when something changed.'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.DynamicList, 'image_package', _('Packages baked into the image'),
			_('Only packages from official feeds. The Packages page is the easier way to change this list.'));
		o.validate = function (section_id, value) {
			if (value == '' || /^[A-Za-z0-9][A-Za-z0-9+_.-]*$/.test(value))
				return true;
			return _('Enter a package name');
		};

		o = s.option(form.Value, 'min_overlay_kb', _('Room kept for the new overlay (kB)'),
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

		o = s.option(form.DynamicList, 'keep', _('Directories kept unchanged'),
			_('These directories move to the external disk as they are. Default: /opt.'));
		o.placeholder = '/opt';
		o.validate = function (section_id, value) {
			if (value == '' || /^\/[^\s]*$/.test(value))
				return true;
			return _('Enter an absolute path');
		};

		// One switch per hook; unticking adds the name to disabled_hook, ticking removes it.
		s = m.section(form.NamedSection, 'main', 'settings', _('Hooks'),
			_('Hooks save and restore the state of a component around the upgrade. A disabled hook is skipped.'));
		s.anonymous = true;

		hooks.forEach(function (h) {
			var last = h.last ? ' ' + _('Last result: %s').format(h.last) : '';
			var f = s.option(form.Flag, '_hook_' + h.name, h.name,
				(h.source == 'user' ? _('User hook.') : _('Built-in hook.')) + last);
			f.rmempty = false;
			f.cfgvalue = function () { return disabledHooks().indexOf(h.name) < 0 ? '1' : '0'; };
			f.write = function (section_id, value) {
				var list = disabledHooks().filter(function (n) { return n != h.name; });
				if (value != '1')
					list.push(h.name);
				uci.set(CONFIG, 'main', 'disabled_hook', list.length ? list : null);
			};
			f.remove = f.write;
		});

		return m.render();
	}
});
