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

# Unified sudo wrapper for homelab root operations.
# MUST be $(run_as_root), not a bare `sudo`: a bare sudo here bypasses
# the flock-serialized, single-prompt authentication in run-as-root.sh
# and re-prompts mid-run under make -j (the second "[sudo] password
# for julie:" in homelab-all output). The WG-specific env keys
# (ROUTER_HOST, ROUTER_WG_DIR, WG_SUBNETS_MK, SSH_AUTH_SOCK,
# SSH_CONTROL_PATH, ROUTER_LAN_IFACE, NAS_LAN_IFACE) are forwarded by
# the wrapper's PRESERVE_ENV list in scripts/run-as-root.sh.
# The trailing `env` is required: recipes place $(WG_ENV) assignments
# AFTER $(WG_SUDO) (e.g. wg-up-nas), and run-as-root.sh execs its first
# argument as the command — without `env`, sudo would try to run a
# command literally named "ROUTER_HOST=...". With `env`, assignments
# after $(WG_SUDO) are set inside the escalation, and assignments
# before it are forwarded via PRESERVE_ENV.
WG_SUDO := $(run_as_root) env

WG_SUBNETS_MK := $(STAMP_DIR_ROOT)/wg-subnets.mk
WG_INTERFACE_LIST_STAMP := $(call STAMP_PATH_FROM_KEY,wg-interfaces)
