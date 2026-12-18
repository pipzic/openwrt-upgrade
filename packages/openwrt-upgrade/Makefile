#
# openwrt-upgrade -- upgrade OpenWrt by a full image flash and restore the extra
# packages afterwards. Shell only, so the package is architecture independent.
#

include $(TOPDIR)/rules.mk

PKG_NAME:=openwrt-upgrade
# scripts/build.sh substitutes these two values from versions.env.
PKG_VERSION:=0.7.0
PKG_RELEASE:=12
# The OpenWrt release this build is for; scripts/build.sh substitutes it for every release of
# versions.env. "unset" is never a real release, so an unsubstituted build refuses to install.
OU_RELEASE:=unset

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
	echo '$(OU_RELEASE)' > $(1)/usr/share/openwrt-upgrade/release
endef

# The package is built and tested for one OpenWrt release and must not run on another. Image builds
# (IPKG_INSTROOT set) have no running release to compare with.
#!NOTE: apk 3 does not abort the installation when a pre-install script fails (checked in the official
# 25.12.5 rootfs): it prints the script's message, unpacks the files anyway, runs the post-install script
# and exits with code 1. So the refusal is the message and the exit code of apk. Making apk refuse for real
# would take a version dependency on a base package, which the project forbids (apk would upgrade it after
# an extroot flash).
define Package/openwrt-upgrade/preinst
#!/bin/sh
[ -z "$${IPKG_INSTROOT}" ] || exit 0
have=$$(. /etc/openwrt_release 2>/dev/null; echo "$$DISTRIB_RELEASE")
[ "$$have" = "$(OU_RELEASE)" ] || {
	echo "openwrt-upgrade: this package is built for OpenWrt $(OU_RELEASE), but this router runs OpenWrt $${have:-unknown}; run install.sh again to get the matching package" >&2
	exit 1
}
exit 0
endef

# A running upgrade is never restarted from here: when the restore itself installs this
# package, the lock exists and the daemon is only started, not restarted.
define Package/openwrt-upgrade/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
# A package of another release is left inactive (apk 3 installs it anyway, see the preinst note).
# The generated post-install enables the init script before this code runs, so it is disabled here.
have=$$(. /etc/openwrt_release 2>/dev/null; echo "$$DISTRIB_RELEASE")
[ "$$have" = "$(OU_RELEASE)" ] || { /etc/init.d/openwrt-upgrade disable 2>/dev/null; exit 0; }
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
