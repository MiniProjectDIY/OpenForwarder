# SPDX-License-Identifier: Apache-2.0
#
# LuCI web interface for smsforward (inbox + settings).

include $(TOPDIR)/rules.mk

PKG_VERSION:=1.2.0
PKG_RELEASE:=1

PKG_MAINTAINER:=leavic <leavic@gmail.com>
PKG_LICENSE:=Apache-2.0

LUCI_TITLE:=LuCI support for smsforward (SMS inbox and Pushover forwarding)
LUCI_DESCRIPTION:=Inbox (view, delete, clear, re-push) and settings for the \
	smsforward daemon that reads SMS from a modem AT port.
LUCI_DEPENDS:=+luci-base +smsforward
LUCI_PKGARCH:=all
LUCI_URL:=https://github.com/leavic/OpenForwarder
LUCI_MAINTAINER:=$(PKG_MAINTAINER)

# This feed is built next to the official luci feed, which provides luci.mk.
# Inside the luci repository itself this would be: include ../../luci.mk
include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
