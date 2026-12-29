# mk/18_ipv6-invariants.mk
# --------------------------------------------------------------------
# CONTRACT: \
# - Ensures IPv6 topology matches homelab design. \
# - $(HOST_IPV6_IFACE): MUST have ULA always. \
# - $(HOST_IPV6_IFACE): MUST have GUA + default route only when router delegates a prefix. \
# - All other interfaces MUST NOT have global IPv6. \
# --------------------------------------------------------------------

HOST_IPV6_IFACE := $(shell \
	iface="$$(ip -o -6 addr show scope global 2>/dev/null | awk '!/docker|br-|veth|wg|wt|tailscale|tun|tap|lo|nic/ {print $$2; exit}')"; \
	if [ -n "$$iface" ]; then \
		echo "$$iface"; \
	else \
		ip -o link show 2>/dev/null | awk -F': ' '!/docker|br-|veth|wg|wt|tailscale|tun|tap|lo|nic/ && (/vmbr0|eth0|eno[0-9]|enp[0-9]|br0/) {print $$2; exit}'; \
	fi \
)

IPV6_CONVERGENCE_TIMEOUT ?= 15

# deploy everything then verify
.PHONY: verify-ipv6-invariants
# Read-only: no service-phase prerequisite. homelab-all orders
# service-phase before this target via graph.mk; standalone runs only
# inspect local IPv6 state.
verify-ipv6-invariants: verify-ipv6-invariants-local

# check only
.PHONY: verify-ipv6-invariants-local
verify-ipv6-invariants-local:
	@set -eu; \
	if [ "$(VERBOSE)" -ge 1 ]; then \
		$(VLOG) "🔍 Verifying IPv6 invariants..."; \
	fi; \
	\
	ULA_OK=no; \
	for _ in $$(seq 1 $(IPV6_CONVERGENCE_TIMEOUT)); do \
		if ip -6 addr show dev "$(HOST_IPV6_IFACE)" 2>/dev/null | grep -Eq 'inet6 fd[0-9a-f]'; then \
			ULA_OK=yes; \
			break; \
		fi; \
		sleep 1; \
	done; \
	\
	if [ "$$ULA_OK" != "yes" ]; then \
		echo "❌ $(HOST_IPV6_IFACE) missing ULA IPv6 address after $(IPV6_CONVERGENCE_TIMEOUT)s"; \
		ip -6 addr show dev "$(HOST_IPV6_IFACE)" || true; \
		exit 1; \
	fi; \
	\
	# dhcp6c-state flushes and re-adds the LAN prefix, so a GUA can \
	# vanish transiently. Re-check GUA presence inside the wait loop: \
	# if it disappears, treat it as the no-delegation case rather \
	# than failing on a stale first sample. \
	ROUTE_OK=no; GUA_GONE=no; \
	for _ in $$(seq 1 $(IPV6_CONVERGENCE_TIMEOUT)); do \
		if ! ip -6 addr show dev "$(HOST_IPV6_IFACE)" 2>/dev/null | grep -Eq 'inet6 2[0-9a-f]'; then \
			GUA_GONE=yes; \
			break; \
		fi; \
		if ip -6 route show default | grep -q "dev $(HOST_IPV6_IFACE)"; then \
			ROUTE_OK=yes; \
			break; \
		fi; \
		sleep 1; \
	done; \
	\
	if [ "$$GUA_GONE" = "yes" ]; then \
		if [ "$(VERBOSE)" -ge 1 ]; then \
			$(VLOG) "ℹ️ $(HOST_IPV6_IFACE) has no global IPv6 — skipping default route check (router not delegating prefix)"; \
		fi; \
	elif [ "$$ROUTE_OK" = "yes" ]; then \
		if [ "$(VERBOSE)" -ge 1 ]; then \
			echo "✅ $(HOST_IPV6_IFACE): GUA + default IPv6 route OK"; \
		fi; \
	else \
		echo "❌ $(HOST_IPV6_IFACE) has global IPv6 but no default IPv6 route after $(IPV6_CONVERGENCE_TIMEOUT)s"; \
		echo "--- IPv6 addresses ---"; \
		ip -6 addr show dev "$(HOST_IPV6_IFACE)" || true; \
		echo "--- Default routes ---"; \
		ip -6 route show default || true; \
		echo "--- All routes ---"; \
		ip -6 route show || true; \
		exit 1; \
	fi; \
	\
	for IFACE in $$(ls /sys/class/net); do \
		if [ "$$IFACE" = "lo" ] || \
		   [ "$$IFACE" = "$(HOST_IPV6_IFACE)" ] || \
		   echo "$$IFACE" | grep -Eq '^(wg|veth|fwbr|docker|br|tap|tun|bonding_masters)'; then \
			continue; \
		fi; \
		\
		if ip -6 addr show dev "$$IFACE" 2>/dev/null | grep -Eq 'inet6 2[0-9a-f]'; then \
			echo "❌ $$IFACE has a global IPv6 but must not"; \
			exit 1; \
		fi; \
	done; \
	\
	if [ "$(VERBOSE)" -ge 1 ]; then \
		echo "✅ IPv6 invariants OK"; \
	fi
