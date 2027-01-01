# --------------------------------------------------------------------
# mk/wireguard/50_nas.mk — NAS Control Plane
# --------------------------------------------------------------------

wg-install-nas: $(INSTALL_PATH)/wgctl.sh \
		$(INSTALL_PATH)/wg-readiness-probe.sh \
		| wg-generate $(run_as_root)
		@$(VLOG) "📦 [nas   ] Installing WireGuard configurations..."; \
		EXECUTE_DEPLOY=0; \
		if [ -f "$(WG_NAS_DIRTY_STAMP)" ]; then EXECUTE_DEPLOY=1; fi; \
		for iface in $(WG_INTERFACES_NAS); do \
				if ! [ -f "$(WG_OUTPUT_SERVER)/$$iface.conf" ]; then continue; fi; \
				EXPECTED_GEN=$$(grep -E '^#[[:space:]]*WG_GENERATION:' "$(WG_OUTPUT_SERVER)/$$iface.conf" | awk '{print $$3}' 2>/dev/null || echo "0"); \
				if [ -x "$(INSTALL_PATH)/wg-readiness-probe.sh" ]; then \
						if ! $(run_as_root) "$(INSTALL_PATH)/wg-readiness-probe.sh" "$$iface" "$(WG_OUTPUT_SERVER)/$$iface.conf" "$$EXPECTED_GEN" "$(STAMP_DIR_ROOT)"; then \
								echo "⚠️  Kernel link drift verified on NAS interface $$iface"; \
								EXECUTE_DEPLOY=1; \
						fi; \
				else \
						echo "⚠️  Readiness probe missing — forcing execution pass"; \
						EXECUTE_DEPLOY=1; \
				fi; \
		done; \
		if [ "$$EXECUTE_DEPLOY" -eq 1 ]; then \
				$(VLOG) "🚀 Executing NAS control plane tunnel provision..."; \
				EC=0; \
				$(WG_ENV) \
				NAS_CONTROL_PLANE=1 \
				$(WG_SUDO) $(INSTALL_PATH)/wgctl.sh nas install-up || EC=$$?; \
				if [ "$$EC" != "0" ] && [ "$$EC" != "3" ]; then exit "$$EC"; fi; \
				$(WG_SUDO) rm -f "$(WG_NAS_DIRTY_STAMP)"; \
		else \
				$(VLOG) "ℹ️ NAS interfaces match runtime expectations (skipping processing)"; \
		fi

wg-up-nas: wg-install-nas | $(run_as_root)
	@	@$(WG_SUDO) \
				$(WG_ENV) \
				NAS_CONTROL_PLANE=1 \
				$(INSTALL_PATH)/wgctl.sh nas up

wg-down-nas: | $(run_as_root)
	@	@$(WG_SUDO) \
				$(WG_ENV) \
				NAS_CONTROL_PLANE=1 \
				$(INSTALL_PATH)/wgctl.sh nas down

wg7-validate: | $(run_as_root)
	@	@$(VLOG) "🔍 [wg7] Step 1/6 — checking wg7 interface on NAS..."; \
		$(WG_SUDO) wg show wg7 >/dev/null 2>&1 \
				&& echo "   ✅ wg7 interface present" \
				|| { echo "   ❌ wg7 interface missing — run: make wg-install-nas"; exit 1; }; \
		$(VLOG) "🔍 [wg7] Step 2/6 — kernel peers match declared config peers..."; \
		conf_peers="$$(awk '/^\[Peer\]/{p=1} p&&/^PublicKey/{sub(/^PublicKey *= */,""); print; p=0}' "$(WG_OUTPUT_SERVER)/wg7.conf" | tr '\n\r\t' '   ')"; \
		live_peers="$$( $(WG_SUDO) wg show wg7 peers | tr '\n\r\t' '   ' )"; \
		missing=0; \
		for k in $$conf_peers; do \
				case " $$live_peers " in *" $$k "*) ;; *) echo "   ❌ config peer missing from kernel: $$k"; missing=1 ;; esac; \
		done; \
		for k in $$live_peers; do \
				case " $$conf_peers " in *" $$k "*) ;; *) echo "   ❌ stale kernel peer not in config: $$k"; missing=1 ;; esac; \
		done; \
		[ "$$missing" -eq 0 ] && echo "   ✅ peer set converged ($$(printf '%s' "$$conf_peers" | wc -w) peers)" || exit 1; \
		$(VLOG) "🔍 [wg7] Step 3/6 — IPv4 connectivity..."; \
		wg7_ip="$$( $(WG_SUDO) ip -4 addr show dev wg7 2>/dev/null | awk '/inet /{print $$2}' | cut -d/ -f1 )"; \
		if [ -n "$$wg7_ip" ]; then \
				ping -c2 -W2 "$$wg7_ip" >/dev/null 2>&1 \
						&& echo "   ✅ wg7 IPv4 self-ping OK ($$wg7_ip)" \
						|| echo "   ⚠️  wg7 IPv4 self-ping failed ($$wg7_ip)"; \
		else \
				echo "   ⚠️  wg7 has no assigned IPv4 address"; \
		fi; \
		$(VLOG) "🔍 [wg7] Step 4/6 — NAS primary interface global IPv6..."; \
		nas_if=""; \
		for cand in vmbr0 eth0 bond0 nic0; do \
				if $(WG_SUDO) ip link show dev $$cand >/dev/null 2>&1; then nas_if=$$cand; break; fi; \
		done; \
		if [ -n "$$nas_if" ] && $(WG_SUDO) ip -6 addr show dev $$nas_if scope global | grep -q 'inet6'; then \
				echo "   ✅ NAS $$nas_if has a global IPv6 address"; \
		elif $(WG_SUDO) ip -6 addr show scope global 2>/dev/null | grep -q 'inet6'; then \
				echo "   ⚠️  $$nas_if has no global IPv6, but another interface does"; \
		else \
				echo "   ❌ NAS has NO global IPv6 on any interface"; \
		fi; \
		$(VLOG) "🔍 [wg7] Step 5/6 — nftables NAT66 rule..."; \
		$(WG_SUDO) nft list chain ip6 homelab_nat6 postrouting 2>/dev/null | grep -q 'masquerade' \
				&& echo "   ✅ homelab_nat6 masquerade rule active" \
				|| echo "   ❌ homelab_nat6 masquerade not loaded"; \
		$(VLOG) "🔍 [wg7] Step 6/6 — outbound IPv6 reachability..."; \
		$(WG_SUDO) curl -6 -s --max-time 5 https://ifconfig.io >/dev/null 2>&1 \
				&& echo "   ✅ NAS has outbound IPv6" \
				|| echo "   ⚠️  NAS outbound IPv6 unreachable"; \
