# SPDX-License-Identifier: Apache-2.0
#
# smsforward - read SMS from a modem AT port, keep them, forward to Pushover.
# Backend only; the web interface is luci-app-smsforward.

include $(TOPDIR)/rules.mk

PKG_NAME:=smsforward
PKG_VERSION:=1.1.0
PKG_RELEASE:=1

PKG_MAINTAINER:=leavic <leavic@gmail.com>
PKG_LICENSE:=Apache-2.0

include $(INCLUDE_DIR)/package.mk

define Package/smsforward
  SECTION:=utils
  CATEGORY:=Utilities
  SUBMENU:=Telephony
  TITLE:=SMS reader and Pushover forwarder for modem AT ports
  URL:=https://github.com/leavic/OpenForwarder
  DEPENDS:=+ucode +ucode-mod-fs +ucode-mod-io +ucode-mod-uci +ucode-mod-ubus \
	+ucode-mod-uloop +coreutils-stty +uclient-fetch +ca-bundle
  PKGARCH:=all
endef

define Package/smsforward/description
  Daemon that polls a modem AT command port (e.g. Quectel RM520N) for SMS,
  decodes PDU messages (GSM 7-bit, UCS2/Chinese, concatenated long SMS),
  keeps them in a local store or on the modem, forwards new messages to
  Pushover and exposes everything on ubus (object "smsforward").
endef

define Package/smsforward/conffiles
/etc/config/smsforward
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
endef

define Build/Configure
endef

define Build/Compile
endef

define Package/smsforward/install
	$(INSTALL_DIR) $(1)/usr/sbin
	$(INSTALL_BIN) ./files/smsforwardd $(1)/usr/sbin/smsforwardd
	$(INSTALL_DIR) $(1)/usr/share/ucode/smsforward
	$(INSTALL_DATA) ./files/ucode/*.uc $(1)/usr/share/ucode/smsforward/
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/smsforward.init $(1)/etc/init.d/smsforward
	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_CONF) ./files/smsforward.config $(1)/etc/config/smsforward
	$(INSTALL_DIR) $(1)/lib/upgrade/keep.d
	$(INSTALL_DATA) ./files/smsforward.keep $(1)/lib/upgrade/keep.d/smsforward
endef

$(eval $(call BuildPackage,smsforward))
