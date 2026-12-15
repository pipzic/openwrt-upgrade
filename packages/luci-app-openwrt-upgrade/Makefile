# SPDX-License-Identifier: Apache-2.0
#
# luci-app-openwrt-upgrade -- LuCI frontend for openwrt-upgrade.
#
include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-openwrt-upgrade
# scripts/build.sh substitutes these two values from versions.env.
PKG_VERSION:=0.6.4
PKG_RELEASE:=11

PKG_LICENSE:=Apache-2.0
PKG_LICENSE_FILES:=LICENSE
PKG_MAINTAINER:=openwrt-upgrade contributors

LUCI_TITLE:=LuCI support for openwrt-upgrade
LUCI_DEPENDS:=+openwrt-upgrade
LUCI_PKGARCH:=all

PKG_BUILD_DIR:=$(BUILD_DIR)/$(PKG_NAME)

include $(INCLUDE_DIR)/package.mk

define Package/$(PKG_NAME)
  SECTION:=luci
  CATEGORY:=LuCI
  SUBMENU:=3. Applications
  TITLE:=$(LUCI_TITLE)
  DEPENDS:=$(LUCI_DEPENDS)
  # Runtime only: the view files need no LuCI or jsonfilter build, so the SDK must not compile it.
  EXTRA_DEPENDS:=luci-base (>=0), jsonfilter (>=0)
  PKGARCH:=$(LUCI_PKGARCH)
endef

define Package/$(PKG_NAME)/description
  LuCI web UI for openwrt-upgrade: status and upgrade, the package profile and what is
  included in the image, settings and hooks, and the upgrade log.
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
endef

define Build/Configure
endef

# PO2LMO is passed in by scripts/build.sh, built from the SDK's LuCI feed.
define Build/Compile
	$(PO2LMO) ./po/ru/openwrt-upgrade.po $(PKG_BUILD_DIR)/openwrt-upgrade.ru.lmo
endef

define Package/$(PKG_NAME)/install
	$(INSTALL_DIR) $(1)/www
	$(CP) -r ./htdocs/* $(1)/www/
	$(INSTALL_DIR) $(1)/usr/lib/lua/luci/i18n
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/openwrt-upgrade.ru.lmo $(1)/usr/lib/lua/luci/i18n/openwrt-upgrade.ru.lmo
	$(CP) -r ./root/. $(1)/
	chmod 0755 $(1)/usr/libexec/rpcd/openwrt-upgrade
endef

# rpcd scans its plugin directory when it starts or reloads.
define Package/$(PKG_NAME)/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
rm -rf /tmp/luci-modulecache /tmp/luci-indexcache*
# HUP reloads plugins and ACLs and keeps LuCI sessions; "rpcd reload" restarts rpcd and logs everyone out.
for pid in $$(pidof rpcd); do kill -HUP "$$pid"; done
exit 0
endef

$(eval $(call BuildPackage,$(PKG_NAME)))
