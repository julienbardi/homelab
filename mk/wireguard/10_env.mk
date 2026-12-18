# --------------------------------------------------------------------
# mk/wireguard/10_env.mk — WireGuard Environment & Constants
# --------------------------------------------------------------------

WG_OUTPUT_ROUTER := $(WG_ROOT)/output/router
WG_OUTPUT_SERVER := $(WG_ROOT)/output/server
WG_FIREWALL      := $(WG_OUTPUT_ROUTER)/wg-firewall.sh

# Runtime-generated artifacts (not stored in git)
WG_RUNTIME_DIR := /run/homelab/wireguard
WG_PSK_DIR := $(WG_RUNTIME_DIR)/psk

# Persistent state tracking markers
WG_ROUTER_DIRTY_STAMP := $(call STAMP_PATH_FROM_KEY,wg-router-dirty)
WG_NAS_DIRTY_STAMP    := $(call STAMP_PATH_FROM_KEY,wg-nas-dirty)

# Explicit interface inventory managed by the control plane
WG_INTERFACES_ROUTER := wgs1

# Canonical environment block for router/NAS control-plane operations
WG_ENV = \
		ROUTER_HOST="$(ROUTER_HOST)" \
		ROUTER_SSH_PORT="$(ROUTER_SSH_PORT)" \
		ROUTER_WG_DIR="$(ROUTER_WG_DIR)" \
		WG_ROOT="$(WG_ROOT)" \
		ROUTER_IDENTITY="$(ROUTER_IDENTITY)" \
		ROUTER_LAN_IFACE="$(ROUTER_LAN_IFACE)" \
		NAS_LAN_IFACE="$(NAS_LAN_IFACE)"

# Unified sudo wrapper for homelab root operations
WG_SUDO := sudo --preserve-env=ROUTER_HOST,ROUTER_ADDR,ROUTER_SSH_PORT,ROUTER_WG_DIR,WG_ROOT,WG_SUBNETS_MK,SSH_AUTH_SOCK,ROUTER_IDENTITY,SSH_CONTROL_PATH,ROUTER_LAN_IFACE,NAS_LAN_IFACE

WG_SUBNETS_MK := $(STAMP_DIR_ROOT)/wg-subnets.mk
WG_INTERFACE_LIST_STAMP := $(call STAMP_PATH_FROM_KEY,wg-interfaces)
