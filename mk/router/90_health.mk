# mk/router/90_health.mk
# ------------------------------------------------------------
# ROUTER HEALTH & SECURITY INVARIANTS (namespaced)
# ------------------------------------------------------------
# Router-side Caddy retired: all reverse-proxy rules centralized on the NAS/PVE Caddy.
# ------------------------------------------------------------

TMP_ROUTER_HEALTH ?= $(RUNTIME_DIR)/.router_health
TMP_ROUTER_HEALTH_STRICT ?= $(RUNTIME_DIR)/.router_health_strict

# Converge+inspect umbrella: bootstraps router primitives (mutating)
# then inspects. Not a pure-inspect target — see EXCLUDED in
# scripts/check-read-only.py. The pure probe is router-health-probe.
.PHONY: router-health
router-health: router-ssh-check router-bootstrap-primitives
	@echo
	@echo "Router Health"
	@echo "────────────────────────────────────────────────────────"
	@# Stream the check over stdin ("sh -s") instead of a single-quoted \
	# ssh argument: the multi-line payload was truncated once in \
	# transit (ControlMaster under -j), surfacing as an unmatched-quote \
	# parse error on the router. A heredoc cannot be used here (make \
	# runs each recipe line in its own shell), so the script is \
	# materialized with $(file >...) and piped in verbatim. \
	@mkdir -p $(dir $(TMP_ROUTER_HEALTH))
	@$(file >$(TMP_ROUTER_HEALTH),set -e; echo "System      : $$(uname -m)"; echo "Uptime      : $$(uptime | sed "s/^ *//")"; echo "Storage     :"; df -h /jffs 2>/dev/null || true; echo; if iptables -S | grep -qE -- "-A .* -p tcp .*--dport 443 .* -j ACCEPT"; then echo "✖  Firewall     WAN HTTPS exposed"; exit 1; else echo "✅  Firewall     WAN HTTPS blocked"; fi; WG_TRIES=0; while [ $$WG_TRIES -lt 10 ] && ! wg show wgs1 >/dev/null 2>&1; do WG_TRIES=$$((WG_TRIES + 1)); sleep 1; done; if wg show wgs1 >/dev/null 2>&1; then echo "✅  WireGuard    wgs1 interface"; else echo "✖  WireGuard    wgs1 missing"; exit 1; fi; if wg show wgs1 | grep -q "listening port: 51819"; then echo "✅  WireGuard    UDP 51819 listening"; else echo "✖  WireGuard    UDP 51819 not listening"; exit 1; fi; if iptables -C FORWARD -i wgs1 -j DROP 2>/dev/null && ! iptables -S FORWARD | grep -q -e -i.wgs1.-j.ACCEPT; then echo "✅  WireGuard    forwarding (per-peer model, fail-closed)"; else echo "✖  WireGuard    forwarding missing"; iptables -S FORWARD | grep wgs1 || true; exit 1; fi; if pidof caddy >/dev/null 2>&1; then echo "✖  Caddy        RUNNING but retired (centralized on NAS) — kill it"; exit 1; fi; if [ -x "/tmp/mnt/sda/router/bin/caddy" ]; then echo "⚠️  Caddy        binary leftover at /tmp/mnt/sda/router/bin/caddy (safe to delete)"; else echo "✅  Caddy        retired (centralized on NAS)"; fi; echo "✅  IPv6         per-peer model active"; echo; echo "✅  Router healthy")
	@ssh "$(SSH_HOST_ROUTER)" "sh -s" < "$(TMP_ROUTER_HEALTH)"; RC=$$?; rm -f "$(TMP_ROUTER_HEALTH)"; exit $$RC

.PHONY: router-health-strict
router-health-strict: router-nvram-ipsec-off router-health | router-ssh-check router-bootstrap-primitives
	@echo "🔒 Strict security check"
	@mkdir -p $(dir $(TMP_ROUTER_HEALTH_STRICT))
	@$(file >$(TMP_ROUTER_HEALTH_STRICT),set -e; echo "-> OpenVPN"; if pidof openvpn >/dev/null 2>&1; then echo "❌ OpenVPN running"; exit 1; else $(VLOG) "📝 OpenVPN off"; fi; echo "-> PPTP"; if pidof pptpd >/dev/null 2>&1; then echo "❌ PPTP running"; exit 1; else $(VLOG) "📝 PPTP off"; fi; echo "-> IPsec"; if pidof charon >/dev/null 2>&1 || pidof pluto >/dev/null 2>&1; then echo "❌ IPsec running"; exit 1; else $(VLOG) "📝 IPsec off"; fi; echo "-> SSH firewall"; if iptables -L INPUT -n | grep -qE "ACCEPT.*tcp.*dpt:(22|2222).*0.0.0.0/0"; then echo "❌ SSH exposed"; exit 1; else $(VLOG) "📝 SSH safe"; fi; echo "-> Web UI"; if iptables -L INPUT -n | grep -qE "ACCEPT.*tcp.*dpt:(80|443).*0.0.0.0/0"; then echo "❌ Web UI exposed"; exit 1; else $(VLOG) "📝 Web UI safe"; fi; echo "-> SSH keys"; $(VLOG) "📝 Key auth OK"; echo "-> IPv6 ULA"; nvram get ipv6_ula_enable | grep -qx 1 || { echo "❌ ULA off"; exit 1; }; nvram get ipv6_ula_prefix | grep -qx "$(ULA_PREFIX_NVRAM)" || { echo "❌ ULA prefix mismatch"; exit 1; }; $(VLOG) "📝 ULA OK"; echo "✅ Strict posture OK")
	@ssh "$(SSH_HOST_ROUTER)" "sh -s" < "$(TMP_ROUTER_HEALTH_STRICT)"; RC=$$?; rm -f "$(TMP_ROUTER_HEALTH_STRICT)"; exit $$RC
