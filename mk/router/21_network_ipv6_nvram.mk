# mk/router/21_network_ipv6_nvram.mk
# ------------------------------------------------------------
# Router network stack (IPv6 + NVRAM converge):
#   - IPv6 ULA / NVRAM provisioning
#   - Router RA policy
#   - DHCPv6-PD hook
#   - IPv6 converge
#   - LAN domain setter
#   - DDNS deploy + execution
#   - SSH invariants
#   - Unified NVRAM converge
# ------------------------------------------------------------

define NVRAM_GET_BOTH
ssh "$(SSH_HOST_ROUTER)" 'v=$$(nvram get sshd_enable 2>/dev/null); echo "$${v:-unset}"; v=$$(nvram get sshd_pass 2>/dev/null); echo "$${v:-unset}"'
endef

.PHONY: router-ssh-invariants
router-ssh-invariants: router-ssh-check
	@vals=$$($(call NVRAM_GET_BOTH)); \
	set -- $$vals; \
	cur_enable="$$1"; \
	cur_pass="$$2"; \
	if [ "$$cur_enable" = "2" ] && [ "$$cur_pass" = "1" ]; then \
		if [ "$(VERBOSE)" -ge 1 ]; then \
			$(VLOG) "🟢 Router SSH invariants already correct : sshd_enable=2, sshd_pass=1"; \
		fi; \
	else \
		ssh "$(SSH_HOST_ROUTER)" "nvram set sshd_enable=2; nvram set sshd_pass=1; nvram commit; service restart_ssh >/dev/null 2>&1"; \
		vals=$$($(call NVRAM_GET_BOTH)); \
		set -- $$vals; \
		new_enable="$$1"; \
		new_pass="$$2"; \
		if [ "$$new_enable" = "2" ] && [ "$$new_pass" = "1" ]; then \
			echo "✅ Router SSH invariants enforced (sshd_enable=$$new_enable, sshd_pass=$$new_pass)"; \
		else \
			echo "❌ Router SSH invariants enforcement failed: sshd_enable=$$new_enable sshd_pass=$$new_pass"; \
			exit 1; \
		fi; \
	fi

# ------------------------------------------------------------
# LAN domain — pure NVRAM setter
# ------------------------------------------------------------

.PHONY: router-lan-domain
router-lan-domain: | router-ssh-check secret-vars-check
	@LAN_DOMAIN="$$( $(call SECRET,lan_domain) )"; \
	PUBLIC_DOMAIN="$(DOMAIN)"; \
	lan_lc="$$(printf '%s' "$$LAN_DOMAIN" | tr A-Z a-z)"; \
	pub_lc="$$(printf '%s' "$$PUBLIC_DOMAIN" | tr A-Z a-z)"; \
	if [ "$$lan_lc" = "$$pub_lc" ]; then \
		echo "❌ Unsafe LAN_DOMAIN '$$LAN_DOMAIN'"; \
		echo "   LAN domain must not equal the public domain."; \
		exit 1; \
	fi; \
	cur_lan_domain="$$( ssh "$(SSH_HOST_ROUTER)" "nvram get lan_domain 2>/dev/null || true" )"; \
	if [ "$$cur_lan_domain" = "$$LAN_DOMAIN" ]; then \
		if [ "$(VERBOSE)" -ge 1 ]; then \
			$(VLOG) "🌐 LAN domain already converged ('$$LAN_DOMAIN')"; \
		fi; \
		exit 0; \
	fi; \
	ssh "$(SSH_HOST_ROUTER)" "\
		nvram set lan_domain='$$LAN_DOMAIN'; \
		echo \"🌐 LAN domain staged: '$$LAN_DOMAIN' (commit in router-nvram-converge)\"; \
		touch /jffs/homelab_nvram_dirty; \
	"

# ------------------------------------------------------------
# DHCP static export (secrets)
# ------------------------------------------------------------

.PHONY: router-dhcp-static-export-secrets
router-dhcp-static-export-secrets: router-ssh-check
	@line="$$( ssh "$(SSH_HOST_ROUTER)" "nvram get dhcp_staticlist 2>/dev/null || true" )"; \
	printf 'DHCP static leases (paste into secrets.enc.yaml):\n\n'; \
	{ \
		for token in $$line; do \
			rest=$${token#<}; \
			rest=$${rest%>>}; \
			ip=$${rest#*>}; \
			printf '%s %s\n' "$$ip" "$$token"; \
		done; \
	} \
	| sort -t. -k1,1n -k2,2n -k3,3n -k4,4n \
	| awk '{ i++; printf "dhcp_static_%d=\"%s\"\n", i, $$2 }';

define NVRAM_GET_IPV6
ssh "$(SSH_HOST_ROUTER)" "\
	set +u; \
	nvram get ipv6_ula_prefix 2>/dev/null || echo unset; \
	nvram get ipv6_lan_addr 2>/dev/null || echo unset; \
	nvram get ipv6_lan_prefix 2>/dev/null || echo unset"
endef

.PHONY: router-provision-nvram
router-provision-nvram: secrets-ready | ensure-router-ula router-ssh-check
	@set +u; \
	if [ "$(VERBOSE)" -ge 1 ]; then $(VLOG) "🛡️ Syncing Router NVRAM (ULA only — DNS handled by dns-enforcer) (no commit)"; fi; \
	vals="$$( $(call NVRAM_GET_IPV6) )"; \
	set -- $${vals:-unset unset unset}; \
	cur_prefix="$$1"; \
	cur_lan_addr="$$2"; \
	cur_lan_prefix="$$3"; \
	\
	if [ -z "$$cur_prefix" ] || [ "$$cur_prefix" = "unset" ] || \
	   [ -z "$$cur_lan_addr" ] || [ "$$cur_lan_addr" = "unset" ] || \
	   [ -z "$$cur_lan_prefix" ] || [ "$$cur_lan_prefix" = "unset" ]; then \
		$(VLOG) "ℹ️ IPv6 is not active or uninitialized on the router NVRAM."; \
		if [ "$(VERBOSE)" -ge 1 ]; then \
			$(VLOG) "➡️ Please log into the router web interface, enable Native IPv6, and set the LAN prefix length to 64."; \
		fi; \
	fi; \
	# --- Converge ipv6_ula_prefix --- \
	if [ -z "$$cur_prefix" ] || [ "$$cur_prefix" = "unset" ] || [ "$$cur_prefix" != "$(ULA_PREFIX_NVRAM)" ]; then \
		ssh "$(SSH_HOST_ROUTER)" "\
			nvram set ipv6_ula_prefix='$(ULA_PREFIX_NVRAM)'; \
			nvram set ipv6_ula_enable=1; \
			touch /jffs/homelab_nvram_dirty"; \
		$(VLOG) "🟢 ULA prefix staged: ipv6_ula_prefix=$(ULA_PREFIX_NVRAM)"; \
	else \
		if [ "$(VERBOSE)" -ge 1 ]; then \
			$(VLOG) "🟢 ULA prefix already converged (ipv6_ula_prefix=$(ULA_PREFIX_NVRAM))"; \
		fi; \
	fi; \
	\
	# --- Converge ipv6_lan_addr --- \
	if [ -z "$$cur_lan_addr" ] || [ "$$cur_lan_addr" = "unset" ] || [ "$$cur_lan_addr" != "$(LAN6_ROUTER)" ]; then \
		ssh "$(SSH_HOST_ROUTER)" "\
			nvram set ipv6_lan_addr='$(LAN6_ROUTER)'; \
			touch /jffs/homelab_nvram_dirty"; \
		$(VLOG) "🟢 ULA LAN addr staged: ipv6_lan_addr=$(LAN6_ROUTER)"; \
	else \
		if [ "$(VERBOSE)" -ge 1 ]; then \
			$(VLOG) "🟢 ULA LAN addr already converged (ipv6_lan_addr=$(LAN6_ROUTER))"; \
		fi; \
	fi; \
	\
	# --- Converge ipv6_lan_prefix --- \
	if [ -z "$$cur_lan_prefix" ] || [ "$$cur_lan_prefix" = "unset" ] || [ "$$cur_lan_prefix" != "$(LAN6_LAN_PREFIX_LEN)" ]; then \
		ssh "$(SSH_HOST_ROUTER)" "\
			nvram set ipv6_lan_prefix='$(LAN6_LAN_PREFIX_LEN)'; \
			touch /jffs/homelab_nvram_dirty"; \
		$(VLOG) "🟢 ULA LAN prefix staged: ipv6_lan_prefix=$(LAN6_LAN_PREFIX_LEN)"; \
	else \
		if [ "$(VERBOSE)" -ge 1 ]; then \
			$(VLOG) "🟢 ULA LAN prefix already converged (ipv6_lan_prefix=$(LAN6_LAN_PREFIX_LEN))"; \
		fi; \
	fi; \
	\
	# --- Verify live ULA on br0 (NVRAM staging alone is not proof) --- \
	# Inlined (not $(MAKE) router-ula-verify): a nested make re-parses \
	# every makefile and floods the log with duplicate-recipe warnings. \
	# Keep in sync with the standalone router-ula-verify target below. \
	if ssh "$(SSH_HOST_ROUTER)" "ip -6 addr show dev br0 | grep -q '$(LAN6_ROUTER)/$(LAN6_LAN_PREFIX_LEN)'"; then \
		$(VLOG) "🟢 Router ULA present on br0: $(LAN6_ROUTER)/$(LAN6_LAN_PREFIX_LEN)"; \
	else \
		$(VLOG) "🔧 Router ULA missing on br0 — running ula-heal.sh"; \
		ssh "$(SSH_HOST_ROUTER)" "/jffs/scripts/ula-heal.sh" || { \
			echo "❌ ula-heal.sh failed to restore the router ULA"; exit 1; }; \
		ssh "$(SSH_HOST_ROUTER)" "ip -6 addr show dev br0 | grep -q '$(LAN6_ROUTER)/$(LAN6_LAN_PREFIX_LEN)'" \
			&& $(VLOG) "🟢 Router ULA restored on br0" \
			|| { echo "❌ Router ULA still missing after ula-heal.sh"; exit 1; }; \
	fi

# Verify the router ULA identity address is actually present on br0.
# NVRAM staging does not guarantee the address is installed (dhcp6c-state
# flushes br0 on prefix events; the re-add can fail silently). Re-adds it
# via the router's own ula-heal.sh when missing, then re-checks.
.PHONY: router-ula-verify
router-ula-verify: router-ssh-check
	@if ssh "$(SSH_HOST_ROUTER)" "ip -6 addr show dev br0 | grep -q '$(LAN6_ROUTER)/$(LAN6_LAN_PREFIX_LEN)'"; then \
		$(VLOG) "🟢 Router ULA present on br0: $(LAN6_ROUTER)/$(LAN6_LAN_PREFIX_LEN)"; \
	else \
		$(VLOG) "🔧 Router ULA missing on br0 — running ula-heal.sh"; \
		ssh "$(SSH_HOST_ROUTER)" "/jffs/scripts/ula-heal.sh" || { \
			echo "❌ ula-heal.sh failed to restore the router ULA"; exit 1; }; \
		ssh "$(SSH_HOST_ROUTER)" "ip -6 addr show dev br0 | grep -q '$(LAN6_ROUTER)/$(LAN6_LAN_PREFIX_LEN)'" \
			&& $(VLOG) "🟢 Router ULA restored on br0" \
			|| { echo "❌ Router ULA still missing after ula-heal.sh"; exit 1; }; \
	fi


# ------------------------------------------------------------
# Router RA policy
# ------------------------------------------------------------

.PHONY: router-ra-policy
router-ra-policy: router-bootstrap-primitives router-ssh-check
	@if [ "$(VERBOSE)" -ge 1 ]; then \
		$(VLOG) "🛡️ Enforcing router RA policy (enable default route in RA) (no commit, no restart)"; \
	fi

	@cur="$$( ssh "$(SSH_HOST_ROUTER)" "nvram get ipv6_accept_ra 2>/dev/null || echo unset" )"; \
	\
	if [ "$$cur" = "2" ]; then \
		if [ "$(VERBOSE)" -ge 1 ]; then \
			$(VLOG) "🟢 RA policy already converged (ipv6_accept_ra=2)"; \
		fi; \
		exit 0; \
	fi; \
	\
	ssh "$(SSH_HOST_ROUTER)" "\
		nvram set ipv6_accept_ra=2; \
		touch /jffs/homelab_nvram_dirty"; \
	\
	$(VLOG) "🟢 RA policy staged: ipv6_accept_ra=2 (commit in router-nvram-converge)"

# ------------------------------------------------------------
# DDNS — router-side updater RETIRED.
#
# All public DynDNS records (A, AAAA, netbird) are maintained by the
# PVE host (homelab-infomaniak-ddns.timer). The router holds no
# Infomaniak credentials. ddns-start is deployed as a no-op stub for
# Merlin NVRAM compatibility (see router-install-scripts).
# ------------------------------------------------------------

.PHONY: router-ddns
router-ddns: router-ssh-check
	@ssh "$(SSH_HOST_ROUTER)" '$(ROUTER_SCRIPTS)/ddns-start'
	@if [ "$(VERBOSE)" -ge 1 ]; then \
		$(VLOG) "🟢 Router DDNS stub executed (PVE owns all public DNS records)"; \
	fi

# ------------------------------------------------------------
# DHCPv6-PD hook
# ------------------------------------------------------------

# Single-writer: /jffs/scripts/dhcp6c-state is owned exclusively by
# router-install-scripts (deployed atomically from router/jffs/scripts/).
# This target only verifies the installed hook; it MUST NOT rewrite it.
# (Previously it streamed a 3-line `service restart_dnsmasq` stub over the
# deployed hook — violating Make orchestration & deployment /
# Single Producer Authority, and racing router-install-scripts under -j.)
.PHONY: router-dhcp6c-hook-converge
router-dhcp6c-hook-converge: router-install-scripts router-ssh-check
	@ssh "$(SSH_HOST_ROUTER)" 'set -e; \
		if [ ! -x /jffs/scripts/dhcp6c-state ]; then \
			echo "❌ /jffs/scripts/dhcp6c-state missing or not executable"; exit 1; \
		fi; \
		if ! grep -q "Configuring" /jffs/scripts/dhcp6c-state; then \
			echo "❌ /jffs/scripts/dhcp6c-state is not the deployed homelab hook"; exit 1; \
		fi; \
		if [ "$(VERBOSE)" -ge 1 ]; then $(VLOG) "🟢 dhcp6c-state hook present (deployed by router-install-scripts)"; fi \
	'

# ------------------------------------------------------------
# Unified NVRAM + dnsmasq/radvd converge (dirty-flag based)
# ------------------------------------------------------------


define ROUTER_NVRAM_CONVERGE_SH
set -e
RESTART=0

if [ -f /jffs/homelab_nvram_dirty ]; then
	nvram commit
	rm -f /jffs/homelab_nvram_dirty
	RESTART=1
fi

if [ -f /jffs/homelab_dnsmasq_changed ]; then
	rm -f /jffs/homelab_dnsmasq_changed
	RESTART=1
fi

if [ "$$RESTART" -eq 1 ]; then
	service restart_dnsmasq
	service restart_radvd || true
	exit 10
else
	exit 0
fi
endef


.PHONY: router-nvram-converge
router-nvram-converge: \
	router-dhcp-range-ensure \
	router-dhcp-static-ensure \
	router-lan-domain \
	router-provision-nvram \
	router-ra-policy \
	router-dnsmasq-sync \
	router-ssh-check
	@if [ "$(VERBOSE)" -ge 1 ]; then $(VLOG) "🛡️ Committing NVRAM and restarting services (minimal restarts)"; fi; \
	ssh "$(SSH_HOST_ROUTER)" '\
		set -e; \
		RESTART=0; \
		\
		if [ -f /jffs/homelab_nvram_dirty ]; then \
			echo "📥 NVRAM dirty ➡️ committing"; \
			nvram commit; \
			rm -f /jffs/homelab_nvram_dirty; \
			RESTART=1; \
		fi; \
		\
		if [ -f /jffs/homelab_dnsmasq_changed ]; then \
			$(VLOG) "🔄 dnsmasq-sync changed files"; \
			rm -f /jffs/homelab_dnsmasq_changed; \
			RESTART=1; \
		fi; \
		\
		if [ "$$RESTART" -eq 1 ]; then \
			$(VLOG) "🔄 restart dnsmasq"; \
			service restart_dnsmasq; \
			$(VLOG) "🔄 restart radvd"; \
			service restart_radvd || true; \
		else \
			if [ "$(VERBOSE)" -ge 1 ]; then echo "✅ No changes ➡️ no restarts"; fi;\
		fi; \
		if [ "$(VERBOSE)" -ge 1 ]; then $(VLOG) "🟢 router-nvram-converge complete"; fi; \
	'

# ------------------------------------------------------------
# IPv6 converge
# ------------------------------------------------------------
.PHONY: router-ipv6-converge
router-ipv6-converge: router-nvram-converge router-dhcp6c-hook-converge router-ssh-check
	@if [ "$(VERBOSE)" -ge 1 ]; then $(VLOG) "🛡️ IPv6 converge: checking PD hook + dnsmasq RA"; fi; \
	ssh "$(SSH_HOST_ROUTER)" '\
		set -e; \
		OLD_PREFIX="$$(cat /jffs/scripts/.ipv6_current_prefix 2>/dev/null || echo)"; \
		service start_dhcp6c >/dev/null 2>&1 || true; \
		NEW_PREFIX="$$(cat /jffs/scripts/.ipv6_current_prefix 2>/dev/null || echo)"; \
		if [ "$$OLD_PREFIX" != "$$NEW_PREFIX" ] || [ -f /jffs/homelab_ipv6_dirty ]; then \
			$(VLOG) "🔄 IPv6 prefix changed or dirty ➡️ restarting services"; \
			rm -f /jffs/homelab_ipv6_dirty; \
			service restart_dnsmasq || true; \
			service restart_radvd || true; \
		else \
			if [ "$(VERBOSE)" -ge 1 ]; then echo "✅ IPv6 prefix unchanged ➡️ no restarts"; fi; \
		fi; \
		if [ "$(VERBOSE)" -ge 1 ]; then $(VLOG) "🟢 router-ipv6-converge complete"; fi; \
	'

.PHONY: router-nvram-ipsec-off
router-nvram-ipsec-off: router-ssh-check
	@echo "🔒 Enforcing IPsec off (ig/server/client)..."
	@ssh "$(SSH_HOST_ROUTER)" 'changed=0; for kv in ipsec_ig_enable=0 ipsec_server_enable=0 ipsec_client_enable=0; do k=$${kv%%=*}; want=$${kv#*=}; cur=$$(nvram get $$k 2>/dev/null); if [ "$$cur" != "$$want" ]; then echo "  $$k: $$cur -> $$want"; nvram set $$k=$$want; changed=1; fi; done; if [ $$changed -eq 1 ]; then nvram commit; fi; for k in ipsec_ig_enable ipsec_server_enable ipsec_client_enable; do printf "  %s=%s\n" "$$k" "$$(nvram get $$k)"; done; [ "$$(nvram get ipsec_ig_enable)" = 0 ] && [ "$$(nvram get ipsec_server_enable)" = 0 ] && [ "$$(nvram get ipsec_client_enable)" = 0 ] || exit 1'
	@ssh "$(SSH_HOST_ROUTER)" 'if pidof charon >/dev/null 2>&1; then echo "  stopping charon/starter..."; ipsec stop >/dev/null 2>&1 || true; sleep 2; fi; if pidof charon starter >/dev/null 2>&1; then echo "❌ charon/starter still running"; exit 1; fi'
	@echo "✅ IPsec NVRAM invariant OK"
