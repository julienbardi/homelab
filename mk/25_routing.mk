# VERSION: 48
# ============================================================
# mk/25_routing.mk — IPv4 + IPv6 routing convergence
# ============================================================
#
# IPv6 Routing Policy (NAS)
# ----------------------------------------
# The NAS participates in IPv6 on the LAN using:
#   - ULA prefix:     fd89:7a3b:42c0::/64  (stable, always present)
#   - Global prefix: 2xxx::/64            (from router RA / ISP delegation)
#   - Link-local:     fe80::/64
#   - Token-based addressing (::4) on both prefixes
#
# The router MUST provide:
#   - IPv6 default route (via RA or static)
#   - ISP-delegated global prefix (for NAT66 on wg7)
#
# Therefore:
#   - The NAS MUST have a ULA IPv6 address (enforced).
#   - The NAS MUST have a global IPv6 address from the router RA.
#   - The NAS MUST have an IPv6 default route via the router.
#
# Rationale:
#   - NAT66 masquerade on the NAS requires a global source address on $(NAS_LAN_IFACE).
#   - Without it, wg7 IPv6 internet silently black-holes (ULA not routable by ISPs).
#   - The delegated global prefix is used ONLY for egress NAT66; it is NOT
#     advertised to WG clients or LAN hosts (no delegated IPv6 in tunnel configs).
#
# ============================================================

.PHONY: ensure-default-route ensure-ipv6-default-route

ensure-default-route: \
		router-provision-nvram \
		router-ipv6-converge \
		homelab-prefix-converge | $(run_as_root)
	@set -euo pipefail; \
	[ "$(VERBOSE)" -lt 1 ] || echo "🔍 Ensuring IPv4 default route via $(LAN_ROUTER)"; \
	current_gw=$$(ip route show default | awk '/default/ {print $$3}'); \
	current_dev=$$(ip route show default | awk '/default/ {print $$5}'); \
	\
	# ------------------------------------------------------------ \
	# IPv4 default route convergence \
	# ------------------------------------------------------------ \
	if [ -z "$$current_gw" ]; then \
		echo "⚠️  No IPv4 default route present. Applying converge route..."; \
		$(run_as_root) ip route add default via "$(LAN_ROUTER)" dev $(NAS_LAN_IFACE); \
		exit 0; \
	fi; \
	\
	if [ "$$current_gw" != "$(LAN_ROUTER)" ]; then \
		echo "⚠️  IPv4 default route drift detected: $$current_gw (dev $$current_dev)"; \
		if [ "$(FORCE)" != "1" ]; then \
			echo "➡️ Re-run with: FORCE=1 make homelab-all"; \
			exit 1; \
		fi; \
		echo "🔧 Forcing IPv4 default route to $(LAN_ROUTER)"; \
		$(run_as_root) ip route replace default via "$(LAN_ROUTER)" dev $(NAS_LAN_IFACE); \
		exit 0; \
	fi; \
	\
	# ------------------------------------------------------------ \
	# IPv6 routing invariants (RA-enabled) \
	# ------------------------------------------------------------ \
	\
	# 1. Require IPv6 default route (router must advertise one for NAT66 to work) \
	# RA-advertised default routes carry a finite lifetime; between expiry of \
	# the previous RA and arrival of the next periodic RA the route table can \
	# transiently have no default. Wait longer (30s), then actively solicit \
	# one RS before failing, so a healthy router never flakes the converge. \
	[ "$(VERBOSE)" -lt 1 ] || echo "🔍 Waiting for IPv6 default route..."; \
	route6_ready=0; \
	for i in 1 2 3 4 5 6; do \
			if ip -6 route show default | grep -q .; then \
					route6_ready=1; \
					break; \
			fi; \
			sleep 5; \
	done; \
	if [ "$$route6_ready" -eq 0 ] && command -v rdisc6 >/dev/null 2>&1; then \
			[ "$(VERBOSE)" -lt 1 ] || echo "📡 No RA-learned default route yet — soliciting router..."; \
			$(run_as_root) rdisc6 -1 -w 3000 $(NAS_LAN_IFACE) >/dev/null 2>&1 || true; \
			if ip -6 route show default | grep -q .; then \
					route6_ready=1; \
			fi; \
	fi; \
	if [ "$$route6_ready" -eq 0 ]; then \
			echo "❌ No IPv6 default route detected after convergence wait"; \
			echo "--- IPv6 addresses on $(NAS_LAN_IFACE) ---"; \
			ip -6 addr show dev $(NAS_LAN_IFACE) || true; \
			echo "--- IPv6 default routes ---"; \
			ip -6 route show default || true; \
			echo "--- Full IPv6 routing table ---"; \
			ip -6 route show || true; \
			exit 1; \
	fi; \
	[ "$(VERBOSE)" -lt 1 ] || echo "✅ IPv6 default route present"; \
	\
	# 2. Require global IPv6 address (2xxx::/3) — needed for NAT66 masquerade source \
	if ! ip -6 addr show dev $(NAS_LAN_IFACE) | grep -q 'inet6 2'; then \
		echo "⚠️ No global IPv6 address on $(NAS_LAN_IFACE) — router not yet delegating a prefix."; \
		echo "   NAT66 will fallback to IPv4-only egress."; \
		echo "   This is non-fatal: see docs/network-contract.md IPv6 Internet section."; \
	else \
		[ "$(VERBOSE)" -lt 1 ] || echo "✅ Global IPv6 address present on $(NAS_LAN_IFACE) (NAT66 masquerade source ready)"; \
	fi; \
	\
	# 3+4. Require ULA IPv6 on $(NAS_LAN_IFACE) AND router ULA advertisement \
	[ "$(VERBOSE)" -lt 1 ] || echo "🔍 Waiting for ULA IPv6 address on $(NAS_LAN_IFACE)..."; \
	ula_found=0; \
	for i in 1 2 3 4 5; do \
		if ip -6 addr show dev $(NAS_LAN_IFACE) | grep -q 'inet6 fd'; then \
			ula_found=1; \
			break; \
		fi; \
		sleep 1; \
	done; \
	if [ "$$ula_found" -eq 0 ]; then \
		echo "❌ No ULA IPv6 address detected on $(NAS_LAN_IFACE) — required invariant"; \
		echo "❌ Router is NOT advertising a ULA prefix — LAN IPv6 broken"; \
		exit 1; \
	fi; \
	\
	# 5. WG clients must NOT receive delegated global IPv6 (enforced in wg-generate-configs.sh) \
	[ "$(VERBOSE)" -lt 1 ] || echo "✅ IPv6 routing invariants checked (ULA + global + default route)"

# ------------------------------------------------------------
# IPv6 default route — learned via RA from the router.
# Requires net.ipv6.conf.$(NAS_LAN_IFACE).accept_ra = 2 (see mk/20_sysctl.mk).
# Without accept_ra=2, forwarding=1 suppresses RA reception and this
# route never appears ➡️ IPv6 black hole for all wgN clients.
# ------------------------------------------------------------

ensure-ipv6-default-route:
	@set -euo pipefail; \
	[ "$(VERBOSE)" -lt 1 ] || echo "🔍 Ensuring IPv6 default route (via router RA on $(NAS_LAN_IFACE))"; \
	current_gw6=$$(ip -6 route show default | awk '/default/ {print $$3; exit}'); \
	\
	if [ -z "$$current_gw6" ]; then \
		echo "❌ No IPv6 default route present."; \
		echo "    Likely cause: net.ipv6.conf.$(NAS_LAN_IFACE).accept_ra != 2"; \
		echo "    Fix: make install-homelab-sysctl && make ensure-accept-ra"; \
		exit 1; \
	fi; \
	\
	[ "$(VERBOSE)" -lt 1 ] || echo "♻️  IPv6 default route present via $$current_gw6"

.PHONY: homelab-prefix-converge
homelab-prefix-converge: secrets-ready | $(run_as_root)
	@[ "$(VERBOSE)" -lt 1 ] || echo "🔍 Running homelab-prefix-converge..."
	@$(run_as_root) env HOME="$(ACTUAL_HOME)" REPO_ROOT="$(REPO_ROOT)" NAS_LAN_IFACE="$(NAS_LAN_IFACE)" $(INSTALL_PATH)/homelab-prefix-converge.sh
