# --------------------------------------------------------------------
# mk/wireguard/40_router.mk — Router Control Plane
# --------------------------------------------------------------------

router-ensure-wg-module: router-install-scripts
	@if [ -z "$(ROUTER_WG_DIR)" ]; then echo "ERROR: ROUTER_WG_DIR undefined"; exit 1; fi; \
	$(VLOG) "🛡️ [router] Ensuring WireGuard kernel module on $(ROUTER_ADDR):$(ROUTER_SSH_PORT)..."; \
	ssh "$(SSH_HOST_ROUTER)" '\
		modprobe wireguard 2>/dev/null || true; \
		if ! ip link add type wireguard help 2>/dev/null && ! lsmod | grep -q wireguard; then \
			echo "❌ WireGuard kernel module or support is not active on the router."; \
			$(VLOG) "➡️ Please log into the Asuswrt-Merlin router web interface, enable Wireguard under VPN, or ensure the kernel module can load."; \
			exit 1; \
		fi \
	'

# VERSION: 2026.08.17-clean-router-keys
router-bootstrap-wg-keys:
	@ssh "$(SSH_HOST_ROUTER)" ' \
		set -eu; \
		priv="$$(nvram get wgs1_priv 2>/dev/null || true)"; \
		pub="$$(nvram get wgs1_pub 2>/dev/null || true)"; \
		if [ -n "$$priv" ] && [ -n "$$pub" ]; then \
			$(VLOG) "ℹ️ Existing WireGuard identity found in NVRAM (wgs1)."; \
			exit 0; \
		fi; \
		$(VLOG) "🔐 Generating new WireGuard identity for wgs1 in NVRAM..."; \
		wgs1_priv="$$(wg genkey)"; \
		wgs1_pub="$$(printf "%s" "$$wgs1_priv" | wg pubkey)"; \
		nvram set wgs1_priv="$$wgs1_priv"; \
		nvram set wgs1_pub="$$wgs1_pub"; \
		nvram commit; \
		unset wgs1_priv wgs1_pub; \
		echo "✅ Router WireGuard identity stored in NVRAM (wgs1_priv / wgs1_pub)."; \
	'

router-firewall: router-firewall-started | wg-generate
	@$(VLOG) "🛡️ [router] Installing firewall for WireGuard..."; \
	$(call TMPFILE_BLOCK,"$(TMP_ROUTER_WG_FIREWALL)", \
		umask 022; \
		$(WG_SUDO) cat "$(WG_FIREWALL)" > "$(TMP_ROUTER_WG_FIREWALL)"; \
		FEC=0; \
		SSH_CONTROL_PATH="$(SSH_SOCK_FILE_ROUTER)" \
		$(INSTALL_FILE_IF_CHANGED) "-q" \
			"" "" "$(TMP_ROUTER_WG_FIREWALL)" \
			$(ROUTER_HOST) $(ROUTER_SSH_PORT) "$(ROUTER_SCRIPTS)/wg-firewall.sh" \
			"0" "0" "0755" || FEC=$$?; \
		if [ "$$FEC" != "0" ] && [ "$$FEC" != "3" ]; then exit "$$FEC"; fi; \
		ssh "$(SSH_HOST_ROUTER)" "$(ROUTER_SCRIPTS)/wg-firewall.sh" || { \
				echo "❌ Failed to apply router WireGuard firewall" >&2; \
				exit 1; \
			}; \
	)

router-ensure-wg-dir:
	@ssh -i "$(ROUTER_IDENTITY)" -p "$(ROUTER_SSH_PORT)" "$(ROUTER_HOST)" "mkdir -p $(ROUTER_WG_DIR)"

# VERSION: 2026.08.17-router-mk-production
wg-install-router: router-ensure-wg-module \
		router-ensure-wg-dir \
		$(INSTALL_PATH)/wgctl.sh \
		$(INSTALL_PATH)/wg-readiness-probe.sh \
		router-firewall \
		wg-generate | $(run_as_root)
	@$(VLOG) "📦 Checking and deploying WireGuard configuration files to router..."
	@bash -eu -o pipefail -c '\
		EXECUTE_DEPLOY=0; \
		if ! ssh "$(SSH_HOST_ROUTER)" "test -f $(ROUTER_WG_DIR)/wgs1.conf"; then \
				EXECUTE_DEPLOY=1; \
		fi; \
		STAGE_DIR="$$(mktemp -d)"; \
		trap "rm -rf '\''$$STAGE_DIR'\''" EXIT; \
		$(run_as_root) sh -c "cp $(WG_OUTPUT_ROUTER)/*.conf '\''$$STAGE_DIR'\''" 2>/dev/null || { \
			echo "❌ ERROR: Failed to copy .conf files from root-owned directory $(WG_OUTPUT_ROUTER)."; \
			exit 1; \
		}; \
		$(run_as_root) chown -R "$$USER" "$$STAGE_DIR"; \
		$(run_as_root) chmod -R u+r "$$STAGE_DIR"; \
		for iface in $(WG_INTERFACES_ROUTER); do \
				if [ ! -f "$$STAGE_DIR/$$iface.conf" ]; then continue; fi; \
				EXPECTED_GEN=$$(grep -E "^#[[:space:]]*WG_GENERATION:" "$$STAGE_DIR/$$iface.conf" | awk "{print \$$3}" 2>/dev/null || echo "0"); \
				if [ -x "$(INSTALL_PATH)/wg-readiness-probe.sh" ]; then \
						if ! ROUTER_HOST="$(ROUTER_HOST)" ROUTER_SSH_PORT="$(ROUTER_SSH_PORT)" ROUTER_IDENTITY="$(ROUTER_IDENTITY)" "$(INSTALL_PATH)/wg-readiness-probe.sh" "$$iface" "$$STAGE_DIR/$$iface.conf" "$$EXPECTED_GEN" "$(STAMP_DIR_ROOT)" "router"; then \
								EXECUTE_DEPLOY=1; \
						fi; \
				else \
						EXECUTE_DEPLOY=1; \
				fi; \
		done; \
		if [ "$$EXECUTE_DEPLOY" -eq 1 ]; then \
				$(VLOG) "📦 Deploying WireGuard configuration files to router..."; \
				for conf in "$$STAGE_DIR"/*.conf; do \
					[ -e "$$conf" ] || continue; \
					basename_conf=$$(basename "$$conf"); \
					ssh -i "$(ROUTER_IDENTITY)" -p "$(ROUTER_SSH_PORT)" \
						-o ControlPath="$(SSH_SOCK_FILE_ROUTER)" \
						-o ControlMaster=auto \
						"$(SSH_HOST_ROUTER)" "cat > $(ROUTER_WG_DIR)/$$basename_conf && chmod 0600 $(ROUTER_WG_DIR)/$$basename_conf" \
						< "$$conf" \
						|| { echo "❌ SSH stream deployment failed for $$basename_conf"; exit 1; }; \
				done; \
				EC=0; \
				SSH_CONTROL_PATH="$(SSH_SOCK_FILE_ROUTER)" \
				$(WG_SUDO) \
				$(WG_ENV) \
				ROUTER_CONTROL_PLANE=1 \
				$(INSTALL_PATH)/wgctl.sh router install-up || EC=$$?; \
				if [ "$$EC" != "0" ] && [ "$$EC" != "3" ]; then \
					echo ""; \
					echo "❌ ERROR: Failed to bring up WireGuard interface on router."; \
					$(VLOG) "➡️ Configuration details extracted from wireguard/input/wg-interfaces.tsv:"; \
					awk '\''NR>1 && $2=="router" { \
						printf "   - Interface: %s\n", $1; \
						printf "   - Host: %s\n", $2; \
						printf "   - Listen Port: %s\n", $3; \
						printf "   - MTU: %s\n", $4; \
						printf "   - IPv4 Address: %s\n", $5; \
						printf "   - IPv6 Address: %s\n", $6; \
					}'\'' wireguard/input/wg-interfaces.tsv; \
					echo ""; \
					exit "$$EC"; \
				fi; \
				$(WG_SUDO) rm -f "$(WG_ROUTER_DIRTY_STAMP)"; \
		else \
				echo "✨ Router interfaces match runtime expectations (skipping processing)"; \
		fi; \
		$(VLOG) "🛡️ Re-applying WireGuard firewall invariants"; \
		ssh "$(SSH_HOST_ROUTER)" "/jffs/scripts/wg-firewall.sh" || { \
			echo "❌ wg-firewall.sh failed"; \
			exit 1; \
		}; \
		ssh "$(SSH_HOST_ROUTER)" "\
			iptables -C FORWARD -i wgs1 -j DROP && \
			! iptables -S FORWARD | grep -q -e -i.wgs1.-j.ACCEPT \
		" || { \
			echo "❌ WireGuard firewall invariants not present after apply"; \
			exit 1; \
		}; \
	'

wg-up-router: router-ipv6-converge wg-install-router | $(run_as_root)
	@SSH_CONTROL_PATH="$(SSH_SOCK_FILE_ROUTER)" \
	$(WG_SUDO) \
	$(WG_ENV) \
	ROUTER_CONTROL_PLANE=1 \
	$(INSTALL_PATH)/wgctl.sh router up || { \
		EC=$$?; \
		echo ""; \
		echo "❌ ERROR: Failed to bring up WireGuard interface on router."; \
		$(VLOG) "➡️ Configuration details extracted from wireguard/input/wg-interfaces.tsv:"; \
		awk 'NR>1 && $$2=="router" { \
			printf "   - Interface: %s\n", $$1; \
			printf "   - Host: %s\n", $$2; \
			printf "   - Listen Port: %s\n", $$3; \
			printf "   - MTU: %s\n", $$4; \
			printf "   - IPv4 Address: %s\n", $$5; \
			printf "   - IPv6 Address: %s\n", $$6; \
		}' wireguard/input/wg-interfaces.tsv; \
		echo ""; \
		exit "$$EC"; \
	}

wg-down-router: | $(run_as_root)
	@	@SSH_CONTROL_PATH="$(SSH_SOCK_FILE_ROUTER)" \
				$(WG_SUDO) \
				$(WG_ENV) \
				ROUTER_CONTROL_PLANE=1 \
				$(INSTALL_PATH)/wgctl.sh router down

router-wg-health-strict:
	@	@$(VLOG) "🔍 Strict WireGuard health check on router"; \
		ssh "$(SSH_HOST_ROUTER)" 'set -e; \
				if ! wg show wgs1 >/dev/null 2>&1; then \
						echo "❌ WireGuard interface wgs1 missing or down"; \
						exit 1; \
				fi; \
				$(VLOG) "🟢 WireGuard interface wgs1 present"; \
		'

router-wg-audit:
	@	@$(VLOG) "🔍 Auditing WireGuard configuration on router"; \
		ssh "$(SSH_HOST_ROUTER)" 'set -e; \
				$(VLOG) "📝 WireGuard interfaces:"; \
				wg show; \
				$(VLOG) "📝 Routing table:"; \
				ip route show table all | grep -E "wgs1|wg"; \
		'

wg-router-ipv6-probe: | $(run_as_root)
	@	@$(VLOG) "🔍 Probing router IPv6 stack..."; \
		ssh "$(SSH_HOST_ROUTER)" ' \
				$(VLOG) "🛡️ NAT66 (ip6tables nat) — expected FAIL on Merlin"; \
				ip6tables -t nat -L 2>&1 || echo "  ⚠️  NAT66 not available — expected"; \
				echo ""; \
				$(VLOG) "🌐 Router Global IPv6 Addresses"; \
				ip -6 addr show scope global 2>/dev/null || echo "  ❌ No global IPv6"; \
				echo ""; \
				echo "🔌 wgs1 IPv6 Addresses"; \
				ip -6 addr show dev wgs1 2>/dev/null || echo "  ⚠️  wgs1 not up"; \
				echo ""; \
				echo "🔁 IPv6 Forwarding State"; \
				if [ -f /proc/sys/net/ipv6/conf/all/forwarding ]; then \
						printf "  forwarding: %s\n" "$$(cat /proc/sys/net/ipv6/conf/all/forwarding)"; \
				else \
						echo "  ⚠️ BusyBox build does not expose IPv6 forwarding"; \
				fi; \
				echo ""; \
				$(VLOG) "⚙️ Merlin IPv6 Service Mode (NVRAM)"; \
				printf "  ipv6_service: %s\n" "$$(nvram get ipv6_service 2>/dev/null)"; \
		'; \
		echo ""; \
		$(VLOG) "📡 NAS $(NAS_LAN_IFACE) Global IPv6"; \
		$(WG_SUDO) ip -6 addr show dev $(NAS_LAN_IFACE) scope global 2>/dev/null \
				&& echo "  🟢 NAS receiving RA/PD correctly" \
				|| echo "  ❌ NAS has no global IPv6"
