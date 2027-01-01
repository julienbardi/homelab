# mk/host/10_route.mk
# ------------------------------------------------------------
# ROUTING LAYER (HOST + REMOTE)
# ------------------------------------------------------------

# Generic remote default route healer
# Non-interactive by contract: BatchMode ssh + `sudo -n`. An interactive
# remote sudo prompts on the SSH channel (the operator's /dev/tty under
# make -j), racing the local sudo-auth flock and splitting the typed
# password between two prompts. If the remote lacks passwordless sudo,
# fail loudly instead of prompting mid-run.
define REMOTE_DEFAULT_ROUTE_HEALER
	if [ "$(1)" = "$(SSH_HOST_ROUTER)" ]; then \
		echo "❌ REMOTE_DEFAULT_ROUTE_HEALER must NEVER be used on the router (WAN routing is ISP/firmware controlled)"; \
		exit 1; \
	fi; \
	ssh -o BatchMode=yes -o ConnectTimeout=10 "$(1)" ' \
		if ! ip route show default | grep -q "$(LAN_ROUTER)"; then \
			echo "⚠️ Default route missing on $(1) — restoring"; \
			if sudo -n ip route add default via "$(LAN_ROUTER)" dev $(2); then \
				echo "✅ Default route restored on $(1)"; \
			else \
				echo "❌ Default route restore failed on $(1): passwordless sudo required on the remote host"; \
				exit 1; \
			fi; \
		else \
			$(VLOG) "🟢 Default route OK on $(1)"; \
		fi'
endef

# ------------------------------------------------------------
# HOST DEFAULT ROUTE HEALER (always safe, always local)
# ------------------------------------------------------------
.PHONY: ensure-host-default-route
ensure-host-default-route: ensure-state-dirs | $(run_as_root)
	@{ \
		IFACE=$$(ip route get "$(LAN_ROUTER)" | \
			awk '{for(i=1;i<=NF;i++) if($$i=="dev") print $$(i+1)}' | head -n1); \
		if [ -z "$$IFACE" ]; then \
			echo "❌ Cannot determine host LAN interface for reaching $(LAN_ROUTER)"; \
			exit 1; \
		fi; \
		if ! ip route show default | grep -q "$(LAN_ROUTER)"; then \
			$(run_as_root) ip route add default via "$(LAN_ROUTER)" dev "$$IFACE" || true; \
			echo "✅ Default route via $(LAN_ROUTER) on $$IFACE added"; \
		else \
			$(VLOG) "🟢 Default route already via $(LAN_ROUTER) on $$IFACE"; \
		fi; \
	}

# ------------------------------------------------------------
# HOST SPECIFIC ROUTE HEALER
# ------------------------------------------------------------
.PHONY: ensure-hub01-default-route
ensure-hub01-default-route: install-ssh-config secrets-ready
	@$(call REMOTE_DEFAULT_ROUTE_HEALER,$(SSH_HOST_HUB01),$(HUB01_LAN_IFACE))

# ------------------------------------------------------------
# BOOTSTRAP TARGETS (non-recursive, availability-aware)
# ------------------------------------------------------------

# NAS
nas-bootstrap: install-ssh-config ensure-host-default-route
	@if ping -c1 $(LAN_NAS) >/dev/null 2>&1; then \
		$(VLOG) "🟢 NAS $(LAN_NAS) reachable"; \
	else \
		echo "⚠️ NAS $(LAN_NAS) unreachable"; \
		exit 0; \
	fi

# Synology
synology-bootstrap: install-ssh-config ensure-host-default-route
	@if ping -c1 $(LAN_SYNOLOGY) >/dev/null 2>&1; then \
		$(VLOG) "🟢 NAS $(LAN_SYNOLOGY) reachable"; \
	else \
		echo "⚠️ NAS $(LAN_SYNOLOGY) unreachable"; \
		exit 0; \
	fi

# QNAP
.PHONY: qnap-bootstrap
qnap-bootstrap: install-ssh-config ensure-host-default-route
	@if ! ping -c1 $(LAN_QNAP) >/dev/null 2>&1; then \
		echo "⚠️ QNAP unreachable — skipping qnap-bootstrap"; \
		exit 0; \
	fi; \
	$(VLOG) "🔧 QNAP reachable — healing route…"; \
	$(call REMOTE_DEFAULT_ROUTE_HEALER,$(SSH_HOST_QNAP),$(QNAP_LAN_IFACE))

# hub01
.PHONY: hub01-bootstrap
hub01-bootstrap: install-ssh-config ensure-hub01-default-route
	@if ! ssh -o ConnectTimeout=3 $(SSH_HOST_HUB01) 'true' >/dev/null 2>&1; then \
		echo "⚠️ hub01 unreachable — skipping hub01-bootstrap"; \
		exit 0; \
	fi; \
	$(VLOG) "🔧 hub01 reachable — healing route…"; \
	$(call REMOTE_DEFAULT_ROUTE_HEALER,$(SSH_HOST_HUB01),$(HUB01_LAN_IFACE))
