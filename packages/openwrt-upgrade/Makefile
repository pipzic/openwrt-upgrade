#
# openwrt-upgrade -- upgrade OpenWrt by a full image flash and restore the extra
# packages afterwards. Shell only, so the package is architecture independent.
#

include $(TOPDIR)/rules.mk

PKG_NAME:=openwrt-upgrade
# scripts/build.sh substitutes these two values from versions.env.
PKG_VERSION:=0.6.4
PKG_RELEASE:=11

PKG_LICENSE:=Apache-2.0
PKG_LICENSE_FILES:=LICENSE
PKG_MAINTAINER:=openwrt-upgrade contributors

include $(INCLUDE_DIR)/package.mk

define Package/openwrt-upgrade
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=Image-based upgrade with package reinstall
  PKGARCH:=all
  # Runtime only: owut and jsonfilter need no build here, so the SDK must not compile them.
  EXTRA_DEPENDS:=owut (>=0), jsonfilter (>=0)
endef

define Package/openwrt-upgrade/description
  Upgrades the router with a stock image plus the packages you chose to include in the
  image, then reinstalls the other packages from the repositories after flashing. Hooks
  save and restore component data; extroot, third-party feeds and Docker are built in.
endef

define Package/openwrt-upgrade/conffiles
/etc/config/openwrt-upgrade
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
endef

define Build/Configure
endef

define Build/Compile
endef

define Package/openwrt-upgrade/install
	$(INSTALL_DIR) $(1)/usr/sbin $(1)/etc/init.d $(1)/etc/config $(1)/etc/openwrt-upgrade/hooks.d
	$(INSTALL_DIR) $(1)/lib/upgrade/keep.d $(1)/usr/libexec/openwrt-upgrade $(1)/usr/share/openwrt-upgrade/hooks.d
	$(INSTALL_BIN) ./files/usr/sbin/openwrt-upgrade $(1)/usr/sbin/openwrt-upgrade
	$(INSTALL_BIN) ./files/etc/init.d/openwrt-upgrade $(1)/etc/init.d/openwrt-upgrade
	$(INSTALL_CONF) ./files/etc/config/openwrt-upgrade $(1)/etc/config/openwrt-upgrade
	$(INSTALL_DATA) ./files/etc/openwrt-upgrade/hooks.d/.keep $(1)/etc/openwrt-upgrade/hooks.d/.keep
	$(INSTALL_DATA) ./files/lib/upgrade/keep.d/openwrt-upgrade $(1)/lib/upgrade/keep.d/openwrt-upgrade
	$(INSTALL_BIN) ./files/usr/libexec/openwrt-upgrade/* $(1)/usr/libexec/openwrt-upgrade/
	$(INSTALL_BIN) ./files/usr/share/openwrt-upgrade/hooks.d/* $(1)/usr/share/openwrt-upgrade/hooks.d/
	$(INSTALL_DATA) ./files/usr/share/openwrt-upgrade/image-packages $(1)/usr/share/openwrt-upgrade/image-packages
endef

# A running upgrade is never restarted from here: when the restore itself installs this
# package, the lock exists and the daemon is only started, not restarted.
define Package/openwrt-upgrade/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
# Enable on the first install only; an upgrade keeps a service the user has disabled.
[ -e /etc/rc.d/S98openwrt-upgrade ] || [ -e /etc/openwrt-upgrade/phase ] || /etc/init.d/openwrt-upgrade enable
if [ -d /var/run/openwrt-upgrade.lock ]; then
	/etc/init.d/openwrt-upgrade start
else
	/etc/init.d/openwrt-upgrade restart
fi
exit 0
endef

# Stop and disable on removal. While a restore installs or removes packages, the lock exists and
# the daemon is left alone.
define Package/openwrt-upgrade/prerm
#!/bin/sh
[ -z "$${IPKG_INSTROOT}" ] || exit 0
[ ! -d /var/run/openwrt-upgrade.lock ] || exit 0
/etc/init.d/openwrt-upgrade stop
/etc/init.d/openwrt-upgrade disable
exit 0
endef

$(eval $(call BuildPackage,openwrt-upgrade))
