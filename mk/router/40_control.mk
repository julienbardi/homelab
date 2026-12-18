# mk/40_router-control.mk
# ------------------------------------------------------------
# ROUTER CONTROL PLANE — ORCHESTRATION ONLY
# ------------------------------------------------------------

.PHONY: router-disable-asus-ca
router-disable-asus-ca: secrets-ready
	@$(call verbose_echo,🛡️ Disabling ASUS internal certificate generation)
	@$(call WITH_SECRETS, \
		ssh "$(SSH_HOST_ROUTER)" ' \
			set -e; \
			cur_gen="$$(nvram get https_crt_gen 2>/dev/null || echo)"; \
			cur_save="$$(nvram get https_crt_save 2>/dev/null || echo)"; \
			changed=0; \
			if [ "$$cur_gen" != "0" ]; then \
				echo "🔧 Setting https_crt_gen=0"; \
				nvram set https_crt_gen=0; \
				changed=1; \
			fi; \
			if [ "$$cur_save" != "0" ]; then \
				echo "🔧 Setting https_crt_save=0"; \
				nvram set https_crt_save=0; \
				changed=1; \
			fi; \
			if [ "$$changed" -eq 1 ]; then \
				nvram commit; \
				echo "✅ ASUS internal CA disabled"; \
			else \
				if [ "$(VERBOSE)" -ge 1 ]; then
					echo "ℹ️ ASUS internal CA already converged"; \
				fi; \
			fi \
	')

.PHONY: check-tools
check-tools:
	@echo "🔍 Router capability report"
	@echo
	@command -v ssh >/dev/null 2>&1 \
		&& echo "✅ CAP_REMOTE_EXEC: enabled" \
		|| echo "❌ CAP_REMOTE_EXEC: unavailable"
	@command -v scp >/dev/null 2>&1 \
		&& echo "✅ CAP_FILE_DEPLOY: enabled" \
		|| echo "❌ CAP_FILE_DEPLOY: unavailable"

	# CAP_CONTENT_ADDRESSING: check sha256sum availability on router
	@ssh "$(SSH_HOST_ROUTER)" \
		'command -v sha256sum >/dev/null 2>&1 || echo test | busybox sha256sum >/dev/null 2>&1' \
		&& echo "✅ CAP_CONTENT_ADDRESSING: enabled" \
		|| echo "⚠️ CAP_CONTENT_ADDRESSING: degraded"

	# CAP_FIREWALL: check firewall-start presence
	@ssh "$(SSH_HOST_ROUTER)" '[ -x /jffs/scripts/firewall-start ]' >/dev/null 2>&1 \
		&& echo "✅ CAP_FIREWALL: enabled" \
		|| echo "⚠️ CAP_FIREWALL: degraded"

	@echo
	@echo "ℹ️ Informational only"

# ------------------------------------------------------------
# Router readiness
# ------------------------------------------------------------

.PHONY: router-ready
router-ready: router-firewall-hardened
	@$(call verbose_echo,🛡️ Router base services converged)

.PHONY: router-prepare
router-prepare: router-ready router-require-run-as-root router-certs-prepare

.PHONY: router-dnsmasq-invariant
router-dnsmasq-invariant:
	@$(call verbose_echo,🔍 Checking router dnsmasq singleton invariant...)
	@if ! ssh "$(SSH_HOST_ROUTER)" "/jffs/scripts/dns-watchdog.sh --invariant"; then \
		echo "❌ ERROR: dnsmasq singleton invariant failed — aborting converge"; \
		exit 1; \
	fi
	@echo "✅ dnsmasq singleton invariant OK"

# 	router-caddy \ removed before router-health \
.PHONY: router-converge
router-converge: \
	router-ssh-check \
	router-bootstrap \
	router-dnsmasq-invariant \
	router-firewall-hardened \
	router-certs-deploy \
	router-health \
	router-health-strict
	@echo "🚀 Router fully converged"

.PHONY: router-verify
router-verify: \
	router-ssh-check \
	router-firewall-hardened \
	router-wg-health-strict \
	router-wg-audit \
	router-health-strict
	@echo "✅ Router verification passed"

