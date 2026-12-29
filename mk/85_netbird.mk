# mk/85_netbird.mk — Included by top-level Makefile

# Correct NetBird directory path
NETBIRD_DIR := $(REPO_ROOT)/netbird

NETBIRD_COMPOSE_FILE := $(NETBIRD_DIR)/docker-compose.yml
NETBIRD_TEMPLATE_FILE := $(NETBIRD_DIR)/config.yaml.template
NETBIRD_CONFIG_FILE  := $(NETBIRD_DIR)/config.yaml

COMPOSE_NETBIRD := docker compose -p netbird -f $(NETBIRD_COMPOSE_FILE)

# Shadow files (user-level)
NETBIRD_COMPOSE_SHADOW := $(STAMP_DIR_USER)/netbird_compose.shadow
NETBIRD_CONFIG_SHADOW  := $(STAMP_DIR_USER)/netbird_config.shadow

# Restart stamps
NETBIRD_RESTART_STAMP := $(STAMP_DIR_USER)/netbird_restart.stamp

###############################################################################
# Dedicated NetBird exit-node LXC (CT 227)
#
# The exit-node role lives on a dedicated container, NOT on the PVE host:
# when a peer is an exit node, the NetBird daemon installs a fwmark rule
# (rule 110 -> table 7120, default dev wt0) that hijacks the host's own
# outbound traffic. Keeping the role in CT 227 leaves PVE's Samba, DNS and
# management paths untouched. Peers opt in per-peer in the dashboard
# (Peers -> <peer> -> Exit node); there is no CLI toggle in 0.85.2.
#
# Performance: the CT is pinned to 2 dedicated cores / 4 GiB and forwards
# only (no services). Bulk transfers (Samba) should still go peer-to-peer
# via the NetBird IP, not through the exit node.
###############################################################################
export NETBIRD_EXIT_CT := 227
export NETBIRD_EXIT_TEMPLATE := debian-13-standard_13.6-1_amd64.tar.zst
export NETBIRD_EXIT_TEMPLATE_DIR := /tank/templates/template/cache
export NETBIRD_EXIT_HOSTNAME := netbird-exit
export NETBIRD_EXIT_IPV4 := $(LAN_NETBIRD_EXIT)/24
export NETBIRD_EXIT_GATEWAY4 := 10.89.12.1
export NETBIRD_EXIT_IPV6 := $(LAN6_NETBIRD_EXIT)/64
# No static gw6: the router's LAN GUA is derived from the ISP-delegated
# prefix (dhcp6c-state sets ${ipv6_prefix}::1 on br0), so any hardcoded
# gw6 breaks on prefix change. The CT takes its default route from RA
# (accept_ra=2 on eth0, forwarding-aware) via the router link-local.
# A static gw6 pointing at the decommissioned ULA fd89:7a3b:42c0::1
# (2026-12-15) left the CT with a FAILED neighbour and no IPv6 egress.
export NETBIRD_EXIT_CORES := 2
export NETBIRD_EXIT_MEMORY_MB := 4096
export NETBIRD_EXIT_SWAP_MB := 4096
export NETBIRD_EXIT_STORAGE := vmdata
export NETBIRD_EXIT_ONBOOT := 1
export NETBIRD_EXIT_ROOTFS_GB := 16
export NETBIRD_EXIT_UNPRIVILEGED := 1
export NETBIRD_EXIT_FEATURES := nesting=1,keyctl=1
export NETBIRD_EXIT_TAGS := netbird,exit-node

###############################################################################
# NetBird Proxy Token Rotation
###############################################################################
.PHONY: netbird-rotate-token
netbird-rotate-token: ensure-state-dirs
	@$(VLOG) "🔄 Token rotation requested — scheduling NetBird stack redeploy..."
	@touch $(NETBIRD_RESTART_STAMP)

###############################################################################
# NetBird compose + config deployment (idempotent)
###############################################################################

.PHONY: render-netbird-config
render-netbird-config: enforce-groups | $(run_as_root)
	@$(call require_file,$(NETBIRD_TEMPLATE_FILE))
	@$(call WITH_SECRETS, \
		command -v envsubst >/dev/null 2>&1 || { \
			echo "❌ Missing required tool: envsubst"; \
			exit 1; \
		}; \
		case "$$netbird_auth_secret" in \
			""|null) \
				echo "❌ netbird_auth_secret is missing or null"; \
				exit 1; \
				;; \
		esac; \
		case "$$netbird_encryption_key" in \
			""|null) \
				echo "❌ netbird_encryption_key is missing or null"; \
				exit 1; \
				;; \
		esac; \
		[ "$(VERBOSE)" -lt "1" ] || \
			$(VLOG) "📝 Rendering NetBird config from template..."; \
		tmp="$$(mktemp)"; \
		trap 'rm -f "$$tmp"' EXIT; \
		export NB_AUTH_SECRET="$$netbird_auth_secret"; \
		export NB_ENCRYPTION_KEY="$$netbird_encryption_key"; \
		envsubst '$$NB_AUTH_SECRET $$NB_ENCRYPTION_KEY' \
			< "$(NETBIRD_TEMPLATE_FILE)" \
			> "$$tmp"; \
		[ -s "$$tmp" ] || { \
			echo "❌ Rendered NetBird config is empty"; \
			exit 1; \
		}; \
		$(call install_file,"$$tmp",$(NETBIRD_CONFIG_FILE),$(USER_UID),admins,0640) || { \
			rc=$$?; \
			[ "$$rc" -eq "$(INSTALL_IF_CHANGED_EXIT_CHANGED)" ] || exit "$$rc"; \
		}; \
	)

.PHONY: deploy-netbird-compose
deploy-netbird-compose: \
	render-netbird-config $(NETBIRD_COMPOSE_FILE) ensure-state-dirs enforce-groups | $(run_as_root)
	@$(call require_file,$(NETBIRD_COMPOSE_FILE))
	@$(call require_file,$(NETBIRD_CONFIG_FILE))
	@if [ "$(VERBOSE)" -ge "1" ]; then $(VLOG) "📦 Checking NetBird compose + config changes..."; fi; \
	changed=0; rc=0; \
	$(call install_file,$(NETBIRD_COMPOSE_FILE),$(NETBIRD_COMPOSE_SHADOW),$(USER_UID),admins,0644) || rc=$$?; \
	case "$${rc:-0}" in \
		0) ;; \
		$(INSTALL_IF_CHANGED_EXIT_CHANGED)) changed=1 ;; \
		*) exit "$$rc" ;; \
	esac; \
	if [ $$changed -eq 1 ]; then \
		$(VLOG) "🔄 docker-compose.yml changed — scheduling NetBird restart"; \
		touch $(NETBIRD_RESTART_STAMP); \
	fi; \
	\
	changed=0; rc=0; \
	$(call install_file,$(NETBIRD_CONFIG_FILE),$(NETBIRD_CONFIG_SHADOW),$(USER_UID),$(USER_GID),0640) || rc=$$?; \
	case "$${rc:-0}" in \
		0) ;; \
		$(INSTALL_IF_CHANGED_EXIT_CHANGED)) changed=1 ;; \
		*) exit "$$rc" ;; \
	esac; \
	if [ $$changed -eq 1 ]; then \
		$(VLOG) "🔄 config.yaml changed — scheduling NetBird restart"; \
		touch $(NETBIRD_RESTART_STAMP); \
	fi

###############################################################################
# NetBird stack deployment (idempotent & zero-at-rest secrets)
###############################################################################

.PHONY: netbird-deploy
netbird-deploy: docker-daemon deploy-nas-caddyfile deploy-netbird-compose
	@$(call require_file,$(NETBIRD_COMPOSE_FILE))
	@$(call require_file,$(NETBIRD_CONFIG_FILE))
	@if [ ! -f "$(NETBIRD_RESTART_STAMP)" ]; then \
		[ "$(VERBOSE)" -lt "1" ] || $(VLOG) "🟢 NetBird already up-to-date"; \
	else \
		$(call WITH_SECRETS, \
			echo " Cleaning up any existing NetBird stack..."; \
			$(COMPOSE_NETBIRD) down --remove-orphans 2>/dev/null || true; \
			\
			export LAN_ROUTER="$(LAN_ROUTER)"; \
			export LAN_NAS="$(LAN_NAS)"; \
			export INFOMANIAK_ACCESS_TOKEN="$$infomaniak_api_token"; \
			export ACME_EMAIL="$$acme_email"; \
			export NB_PROXY_DOMAIN="$$ddns_netbird_domain"; \
			export NB_PROXY_TOKEN="$$netbird_proxy_token"; \
			\
			$(VLOG) "🚀 Ensuring NetBird server is running..."; \
			$(COMPOSE_NETBIRD) up -d netbird-server; \
			\
			for i in $$(seq 1 30); do \
				if docker exec netbird-server true >/dev/null 2>&1; then \
					break; \
				fi; \
				sleep 1; \
			done; \
			\
			docker exec netbird-server true >/dev/null 2>&1 || { \
				echo "❌ netbird-server failed to become ready"; \
				exit 1; \
			}; \
			\
			if [ -z "$$NB_PROXY_TOKEN" ] || [ "$$NB_PROXY_TOKEN" = "null" ]; then \
				$(VLOG) "🔐 Generating proxy token in RAM..."; \
				TOKEN_OUTPUT=$$(docker exec -i netbird-server /go/bin/netbird-server --config /etc/netbird/config.yaml admin token create --name proxy-token-$$(date +%s)) && \
				export NB_PROXY_TOKEN=$$(echo "$$TOKEN_OUTPUT" | grep "Token:" | awk '{print $$2}'); \
			fi; \
			\
			if [ -z "$$NB_PROXY_TOKEN" ]; then \
				echo "❌ Error: Could not obtain NB_PROXY_TOKEN"; \
				exit 1; \
			fi; \
			\
			$(VLOG) "📦 Applying full docker compose stack with in-memory secrets..."; \
			$(COMPOSE_NETBIRD) up -d; \
			rm -f $(NETBIRD_RESTART_STAMP) \
		); \
	fi

###############################################################################
# Convenience targets
###############################################################################

.PHONY: netbird-up
netbird-up: netbird-deploy

.PHONY: netbird-down
netbird-down:
	@$(call require_file,$(NETBIRD_COMPOSE_FILE))
	@echo "🛑 Stopping NetBird stack..."
	@$(COMPOSE_NETBIRD) down

.PHONY: netbird-restart
netbird-restart:
	@$(call require_file,$(NETBIRD_COMPOSE_FILE))
	@$(VLOG) "🔄 Restarting NetBird stack..."
	@$(COMPOSE_NETBIRD) restart

.PHONY: netbird-logs
netbird-logs:
	@$(call require_file,$(NETBIRD_COMPOSE_FILE))
	@$(COMPOSE_NETBIRD) logs -f

.PHONY: netbird-reset
netbird-reset:
	@rm -f $(NETBIRD_COMPOSE_SHADOW) $(NETBIRD_CONFIG_SHADOW) $(NETBIRD_RESTART_STAMP)

.PHONY: netbird-nuke
netbird-nuke:
	@$(call require_file,$(NETBIRD_COMPOSE_FILE))
	@echo "☢️ Destroying NetBird persistent state..."
	@$(COMPOSE_NETBIRD) down --remove-orphans

	@docker volume rm netbird_netbird_data 2>/dev/null || true

	@rm -f \
		$(NETBIRD_COMPOSE_SHADOW) \
		$(NETBIRD_CONFIG_SHADOW) \
		$(NETBIRD_RESTART_STAMP)

.PHONY: netbird-upgrade
netbird-upgrade: netbird-backup
	@$(call require_file,$(NETBIRD_COMPOSE_FILE))

	@$(VLOG) "⬇️ Pulling latest NetBird images..."
	@$(COMPOSE_NETBIRD) pull

	@$(VLOG) "🔄 Recreating NetBird containers..."
	@$(COMPOSE_NETBIRD) up -d --force-recreate \
		netbird-server \
		dashboard \
		crowdsec

.PHONY: netbird-pve-install
netbird-pve-install: | $(run_as_root)
	@curl -fsSL https://pkgs.netbird.io/install.sh | $(run_as_root) bash

.PHONY: netbird-pve-enroll
# Re-enroll the PVE client from scratch. A stale /etc/netbird/config.json
# (e.g. from a previous setup-key registration) makes the management server
# refuse SSO with "peer is already registered by a different User or a
# Setup Key", so the local identity is cleared first. The server-side peer
# must already be deleted in the dashboard (Peers -> Delete) or the SSO
# login will be refused again. Interactive: run in a terminal, not CI.
netbird-pve-enroll: | $(run_as_root)
	@$(run_as_root) netbird down >/dev/null 2>&1 || true
	@$(run_as_root) rm -f /etc/netbird/config.json /etc/netbird/management.json
	@$(run_as_root) systemctl restart netbird
	@# Wait for the daemon socket — netbird up races the restart otherwise.
	@for _ in 1 2 3 4 5 6 7 8 9 10; do \
		[ -S /var/run/netbird.sock ] && break; \
		sleep 1; \
	done
	@# Claim the profile for the operator (uid:1000) so the CLI accepts
	@# configuration changes; idempotent, safe to re-run.
	@$(run_as_root) netbird profile claim default --owner uid:1000
	@echo "⚠️ Requires interactive SSO login — complete it in your browser."
	@echo "⚠️ If the server still refuses, delete the stale peer in the"
	@echo "   dashboard first (Peers -> Delete), then re-run this target."
	@# ML-KEM strict: block traffic to a peer until the hybrid X25519 +
	@# ML-KEM-1024 preshared key is established. Without these flags a
	@# re-enroll silently drops post-quantum protection (status then
	@# reports "Quantum resistance: false").
	@netbird up --management-url https://netbird.bardi.ch \
		--enable-pq-mlkem --pq-mlkem-strict

.PHONY: netbird-pve-exitnode

netbird-pve-exitnode: | $(run_as_root)
	@$(VLOG) "ℹ️ This enables forwarding on PVE only; it does not advertise an exit node."
	@$(run_as_root) sysctl \
		net.ipv4.ip_forward=1 \
		net.ipv6.conf.all.forwarding=1 >/dev/null
	@echo "⚠️ If PVE is intentionally being used as an exit node, enable that peer manually in the NetBird dashboard."

###############################################################################
# Exit-node LXC lifecycle
###############################################################################

.PHONY: netbird-exitnode-template-verify
netbird-exitnode-template-verify:
	@test -f "$(NETBIRD_EXIT_TEMPLATE_DIR)/$(NETBIRD_EXIT_TEMPLATE)" || { \
		echo "❌ Missing template $(NETBIRD_EXIT_TEMPLATE_DIR)/$(NETBIRD_EXIT_TEMPLATE)"; \
		exit 1; \
	}
	@[ "$(VERBOSE)" -lt "1" ] || echo "✅ Template available"

.PHONY: netbird-exitnode-ct-create
netbird-exitnode-ct-create: netbird-exitnode-template-verify | $(run_as_root)
	@[ "$(VERBOSE)" -lt "1" ] || $(VLOG) "📦 Creating NetBird exit-node CT $(NETBIRD_EXIT_CT)..."
	@if $(run_as_root) pct config $(NETBIRD_EXIT_CT) >/dev/null 2>&1; then \
		[ "$(VERBOSE)" -lt "1" ] || \
			$(VLOG) "ℹ️ CT $(NETBIRD_EXIT_CT) already exists"; \
	else \
		$(run_as_root) pct create $(NETBIRD_EXIT_CT) \
			$(NETBIRD_EXIT_TEMPLATE_DIR)/$(NETBIRD_EXIT_TEMPLATE) \
			--hostname $(NETBIRD_EXIT_HOSTNAME) \
			--ostype debian \
			--unprivileged $(NETBIRD_EXIT_UNPRIVILEGED) \
			--features $(NETBIRD_EXIT_FEATURES) \
			--cores $(NETBIRD_EXIT_CORES) \
			--memory $(NETBIRD_EXIT_MEMORY_MB) \
			--swap $(NETBIRD_EXIT_SWAP_MB) \
			--rootfs $(NETBIRD_EXIT_STORAGE):$(NETBIRD_EXIT_ROOTFS_GB) \
			--onboot $(NETBIRD_EXIT_ONBOOT) \
			--tags $(NETBIRD_EXIT_TAGS) \
			--net0 name=eth0,bridge=vmbr0,ip=$(NETBIRD_EXIT_IPV4),gw=$(NETBIRD_EXIT_GATEWAY4),ip6=$(NETBIRD_EXIT_IPV6); \
		echo "✅ CT $(NETBIRD_EXIT_CT) created"; \
	fi
	@[ "$(VERBOSE)" -lt "1" ] || echo "✅ CT $(NETBIRD_EXIT_CT) ready"
	@$(VLOG) "➡️ Next: make netbird-exitnode-install"

.PHONY: netbird-exitnode-ct-verify
netbird-exitnode-ct-verify: | $(run_as_root)
	@$(VLOG) "🔍 Verifying NetBird exit-node CT..."
	@$(run_as_root) pct config $(NETBIRD_EXIT_CT) >/dev/null 2>&1 || { \
		echo "❌ CT $(NETBIRD_EXIT_CT) does not exist"; \
		$(VLOG) "💡 Fix: make netbird-exitnode-ct-create"; \
		exit 1; \
	}
	@echo "✅ CT $(NETBIRD_EXIT_CT) exists"

.PHONY: netbird-exitnode-install
netbird-exitnode-install: netbird-exitnode-ct-verify | $(run_as_root)
	@[ "$(VERBOSE)" -lt "1" ] || echo "🐧 Installing NetBird client in CT $(NETBIRD_EXIT_CT)..."
	@$(run_as_root) pct start $(NETBIRD_EXIT_CT) >/dev/null 2>&1 || true
	@# Fresh Debian templates ship without curl; install it first.
	@$(run_as_root) pct exec $(NETBIRD_EXIT_CT) -- sh -eu -c '\
			if ! command -v curl >/dev/null 2>&1; then \
			apt-get update; \
			apt-get install -y curl; \
		fi'
	@$(run_as_root) pct exec $(NETBIRD_EXIT_CT) -- sh -eu -c '\
			if ! command -v netbird >/dev/null 2>&1; then \
			curl -fsSL https://pkgs.netbird.io/install.sh | bash; \
		fi'
	@# Persistent forwarding inside the CT (runtime sysctl alone is lost on reboot).
	@# Apply only the two forwarding keys: sysctl --system re-applies host
	@# keys an unprivileged CT cannot set and fails under set -e.
	@$(run_as_root) pct exec $(NETBIRD_EXIT_CT) -- sh -eu -c '\
			install -d -m 0755 /etc/sysctl.d; \
			printf "%s\n" "net.ipv4.ip_forward = 1" "net.ipv6.conf.all.forwarding = 1" > /etc/sysctl.d/99-netbird-exitnode.conf; \
			sysctl -w net.ipv4.ip_forward=1 net.ipv6.conf.all.forwarding=1 >/dev/null'
	@[ "$(VERBOSE)" -lt "1" ] || echo "✅ NetBird client installed and forwarding enabled"
	@$(VLOG) "➡️ Next: make netbird-exitnode-enroll (interactive SSO required)"

.PHONY: netbird-exitnode-enroll
# Interactive: run in a terminal, not CI. Mirrors netbird-pve-enroll
# (identity reset, socket wait, profile claim) but inside the CT.
# The exit-node role itself is enabled afterwards in the dashboard
# (Peers -> <this peer> -> Exit node); there is no CLI toggle in 0.85.2.
netbird-exitnode-enroll: netbird-exitnode-ct-verify | $(run_as_root)
	@$(run_as_root) pct start $(NETBIRD_EXIT_CT) >/dev/null 2>&1 || true
	@$(run_as_root) pct exec $(NETBIRD_EXIT_CT) -- sh -eu -c '\
			netbird down >/dev/null 2>&1 || true; \
			rm -f /etc/netbird/config.json /etc/netbird/management.json; \
			systemctl restart netbird; \
			for _ in 1 2 3 4 5 6 7 8 9 10; do \
				[ -S /var/run/netbird.sock ] && break; \
				sleep 1; \
			done; \
			netbird profile claim default --owner uid:0'
	@echo "⚠️ Requires interactive SSO login — complete it in your browser."
	@echo "⚠️ If the server still refuses, delete the stale peer in the"
	@echo "   dashboard first (Peers -> Delete), then re-run this target."
	@# pct exec runs as root but inherits SUDO_USER=julie from the host;
	@# julie does not exist inside the CT and the CLI refuses to fall back
	@# to root. Strip the SUDO_* vars and claim the profile for uid:0.
	@# ML-KEM strict, same as netbird-pve-enroll: a re-enroll without
	@# these flags silently drops post-quantum protection.
	@$(run_as_root) pct exec $(NETBIRD_EXIT_CT) -- env -u SUDO_USER -u SUDO_UID -u SUDO_GID -u SUDO_COMMAND netbird up -management-url https://netbird.bardi.ch --enable-pq-mlkem --pq-mlkem-strict
	@printf '%s\n' \
		"⚠️ MANUAL ACTION REQUIRED in the NetBird dashboard:" \
		"   Peers -> netbird-exit -> Network Routes -> Set Up Exit Node." \
		"   Assign a distribution group containing your phone; disable Auto Apply if peers should opt in themselves." \
		"   Then select the exit node in the phone app. Verify it appears as Exit Node in Network Routes."

.PHONY: netbird-exitnode-setup
.NOTPARALLEL: netbird-exitnode-setup
netbird-exitnode-setup: \
	netbird-exitnode-ct-create \
	netbird-exitnode-install \
	netbird-exitnode-enroll

.PHONY: netbird-exitnode-status
netbird-exitnode-status: netbird-exitnode-ct-verify | $(run_as_root)
	@$(run_as_root) pct exec $(NETBIRD_EXIT_CT) -- netbird status || true
	@$(VLOG) "ℹ️ Exit-node advertisement is configured manually in the NetBird dashboard; see the enrollment hint."

# Repair a live CT created with a static gw6: pct create only sets gw6
# at creation, so an existing CT keeps the decommissioned ULA gateway
# (FAILED neighbour, no IPv6 egress). The router's LAN GUA follows the
# ISP-delegated prefix, so no static gw6 is correct — the CT takes its
# default route from RA. Idempotent: no-op when net0 has no gw6.
# Preserves the live hwaddr and firewall flag: pct set without hwaddr
# regenerates the MAC (observed on CT 227 in #198).
# Usage: make ct-strip-gw6 CT=224 IPV4=10.89.12.24/24 IPV6=fd89:7a3b:42c0::24/64
.PHONY: ct-strip-gw6
ct-strip-gw6: | $(run_as_root)
	@ct="$(CT)"; ipv4="$(IPV4)"; ipv6="$(IPV6)"; \
	[ -n "$$ct" ] && [ -n "$$ipv4" ] && [ -n "$$ipv6" ] || { \
		echo "❌ Usage: make ct-strip-gw6 CT=<id> IPV4=<addr/prefix> IPV6=<addr/prefix>"; exit 1; }; \
	cfg="$$( $(run_as_root) pct config "$$ct" )" || { echo "❌ pct config $$ct failed"; exit 1; }; \
	net0="$$(printf '%s\n' "$$cfg" | grep '^net0:' )" || { echo "❌ CT $$ct has no net0"; exit 1; }; \
	if ! printf '%s\n' "$$net0" | grep -qE 'gw6='; then \
		echo "✅ CT $$ct already uses RA default route (no static gw6)"; exit 0; \
	fi; \
	hwaddr="$$(printf '%s\n' "$$net0" | sed -n 's/.*hwaddr=\([^,]*\).*/\1/p')"; \
	fw="$$(printf '%s\n' "$$net0" | sed -n 's/.*firewall=\([^,]*\).*/\1/p')"; \
	new_net0="name=eth0,bridge=vmbr0,ip=$$ipv4,gw=10.89.12.1,ip6=$$ipv6"; \
	[ -n "$$hwaddr" ] && new_net0="$$new_net0,hwaddr=$$hwaddr"; \
	[ -n "$$fw" ] && new_net0="$$new_net0,firewall=$$fw"; \
	$(VLOG) "🔧 Removing static gw6 from CT $$ct net0 (RA default route)..."; \
	$(run_as_root) pct set "$$ct" --net0 "$$new_net0"; \
	$(run_as_root) pct reboot "$$ct"; \
	echo "✅ CT $$ct restarted without static gw6"

.PHONY: netbird-backup
netbird-backup: install-all
	@docker info >/dev/null 2>&1 || { \
		echo "❌ Docker daemon unavailable"; \
		exit 1; \
	}
	@$(run_as_root) env \
		SOPS_AGE_KEY_FILE="$(SOPS_AGE_KEY_FILE)" \
		SOPS_AGE_PUBKEY_EXPECTED="$(SOPS_AGE_PUBKEY_EXPECTED)" \
		$(INSTALL_PATH)/netbird-backup.sh
