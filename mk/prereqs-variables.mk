# mk/prereqs-variables.mk
# ------------------------------------------------------------
# Variables, paths, package lists, repo URLs
# ------------------------------------------------------------

PREREQS_PACKAGES := \
	acl \
	apt-cacher-ng \
	aspell \
	aspell-en \
	shellcheck \
	codespell \
	ripgrep \
	gh \
	ethtool \
	ndppd \
	wireguard-tools \
	unzip \
	libc-ares-dev \
	qrencode \
	ldnsutils \
	coreutils \
	util-linux \
	imagemagick \
	avahi-utils \
	samba-common-bin \
	ndisc6

PREREQS_SOURCES := \
	mk/00_prereqs.mk \
	mk/20_deps.mk \
	mk/71_dns-warm.mk \
	mk/prereqs-variables.mk \
	mk/prereqs-core.mk

TAILSCALE_KEYRING := /usr/share/keyrings/tailscale-archive-keyring.gpg
TAILSCALE_KEY_URL := https://pkgs.tailscale.com/stable/debian/bookworm.noarmor.gpg
TAILSCALE_REPO_FILE := /etc/apt/sources.list.d/tailscale.list
TAILSCALE_REPO_LINE := deb [signed-by=$(TAILSCALE_KEYRING)] https://pkgs.tailscale.com/stable/debian bookworm main

PYTHON_MIN ?= 3.11.2

# Prerequisite convergence stamp.
# Defined before prereqs-core.mk is parsed.
STAMP_PREREQS_OK := $(call STAMP_PATH_FROM_KEY,prereqs-ok)
