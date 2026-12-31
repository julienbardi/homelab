# ============================================================
# mk/50_certs.mk — Certificate orchestration (STAMP-OPTIMIZED)
# ============================================================
# CONTRACT:
# - Deterministic, stamp-driven certificate pipeline
# - CERTS_DEPLOY runs ONLY when canonical certs change
# - All remote deploys depend on canonical cert stamp
# - SAN validation and canonical store rebuild run only when needed
# ============================================================

CERTS_CREATE        := $(INSTALL_PATH)/certs-create.sh
CERTS_DEPLOY        := $(INSTALL_PATH)/deploy_certificates.sh
GEN_CLIENT_CERT     := $(INSTALL_PATH)/generate-client-cert.sh
GEN_CLIENT_WRAPPER  := $(INSTALL_PATH)/gen-client-cert-wrapper.sh

SSL_CANONICAL_DIR ?= /var/lib/ssl/canonical
CA_KEY            := /etc/ssl/private/ca/homelab_bardi_CA.key
CA_PUB            := /etc/ssl/certs/homelab_bardi_CA.pem
CANON_CA          := $(SSL_CANONICAL_DIR)/ca.cer

CADDY_DEPLOY_DIR ?= /etc/ssl/caddy

# ============================================================
# Canonical certificate stamp (Option A)
# ============================================================
STAMP_CERTS_CANONICAL := $(STAMP_DIR_ROOT)/certs_canonical.sha256
STAMP_PREPARE         := $(call STAMP_PATH_FROM_KEY,prepare)

# ============================================================
# Internal CA lifecycle
# ============================================================
.PHONY: certs-create certs-deploy certs-ensure certs-status certs-expiry \
		certs-rotate certs-rotate-dangerous gen-client-cert

certs-create: $(CERTS_CREATE) | $(run_as_root)
	@$(run_as_root) $(CERTS_CREATE)

gen-client-cert: $(GEN_CLIENT_WRAPPER) $(GEN_CLIENT_CERT) | $(run_as_root)
	@if [ -z "$(CN)" ]; then \
	  echo "❌ Usage: make gen-client-cert CN=<name> [FORCE=1]"; exit 1; \
	fi
	@FORCE_FLAG=''; if [ "$(FORCE)" = "1" ]; then FORCE_FLAG="--force"; fi; \
	$(GEN_CLIENT_WRAPPER) "$(CN)" "$(run_as_root)" "$(INSTALL_PATH)" "$$FORCE_FLAG"

.PHONY: certs-deploy \
        certs-deploy-caddy \
        certs-deploy-dnsdist \
        certs-deploy-headscale \
        certs-deploy-proxmox \
        certs-deploy-router \
        certs-deploy-qnap

certs-deploy: \
        certs-deploy-caddy \
        certs-deploy-dnsdist \
        certs-deploy-headscale \
        certs-deploy-proxmox \
        certs-deploy-router \
        certs-deploy-qnap
	$(VLOG) "🔐 Certificates deployed"; \

certs-deploy-caddy: | $(run_as_root)
	@$(run_as_root) $(CERTS_DEPLOY) deploy caddy

certs-deploy-dnsdist: | $(run_as_root)
	@$(run_as_root) $(CERTS_DEPLOY) deploy dnsdist

certs-deploy-headscale: | $(run_as_root)
	@$(run_as_root) $(CERTS_DEPLOY) deploy headscale

certs-deploy-proxmox: | $(run_as_root)
	@$(run_as_root) $(CERTS_DEPLOY) deploy proxmox

certs-deploy-router: | $(run_as_root)
	@$(run_as_root) $(CERTS_DEPLOY) deploy router

certs-deploy-qnap: | $(run_as_root)
	@$(run_as_root) $(CERTS_DEPLOY) deploy qnap

certs-ensure: certs-deploy
	$(VLOG) "🔄 certificates ensured"; \

certs-status:
	@echo "CA private: $(CA_KEY)"; ls -l "$(CA_KEY)" || true
	@echo "CA public (canonical): $(CANON_CA)"; ls -l "$(CANON_CA)" || true
	@echo "Caddy CA: $(CADDY_DEPLOY_DIR)/homelab_bardi_CA.pem"; ls -l "$(CADDY_DEPLOY_DIR)/homelab_bardi_CA.pem" || true
	@echo "Client store: /etc/ssl/caddy/clients"; ls -l /etc/ssl/caddy/clients || true

certs-expiry: | $(run_as_root)
	@if [ -f "$(CA_PUB)" ]; then \
		if [ "$(VERBOSE)" -ge 1 ]; then \
			$(VLOG) "🔍 CA public cert: $(CA_PUB)"; \
			$(run_as_root) openssl x509 -in "$(CA_PUB)" -noout -enddate -subject; \
		fi; \
		expiry=$$($(run_as_root) openssl x509 -in "$(CA_PUB)" -noout -enddate | cut -d= -f2); \
		expiry_ts=$$(date -d "$$expiry" +%s); now_ts=$$(date +%s); \
		days_left=$$(( (expiry_ts - now_ts) / 86400 )); \
		years=$$(( days_left / 365 )); \
		months=$$(( (days_left % 365) / 30 )); \
		$(VLOG) "ℹ️ CA expires in approximately $$years years and $$months months ($$days_left days)"; \
	else \
	  echo "❌ CA public cert missing: $(CA_PUB)"; exit 2; \
	fi

# ============================================================
# ACME / service certificate workflow
# ============================================================
.PHONY: prepare \
		deploy-caddy deploy-headscale deploy-dnsdist deploy-diskstation deploy-qnap deploy-dsm \
		validate-caddy validate-headscale validate-diskstation validate-qnap validate-ac86u \
		all-caddy all-headscale all-router all-diskstation all-qnap all-ac86u \
		all-remote \
		setup-cert-watch-% setup-cert-watch-all \
		deploy-cert-watch-% deploy-cert-watch-all \
		bootstrap-caddy bootstrap-headscale bootstrap-diskstation bootstrap-qnap \
		bootstrap-all deploy-ac86u


install-helpers: $(INSTALL_PATH)/common.sh \
	$(INSTALL_FILE_IF_CHANGED) \
	$(CERTS_DEPLOY) \
	$(INSTALL_PATH)/deploy_dsm.sh \
	$(INSTALL_PATH)/dsm-cert-probe.sh \
	$(INSTALL_PATH)/deploy_qnap.sh
	echo "🛠️ Helpers verified and synced"; \

# ============================================================
# prepare: run CERTS_DEPLOY prepare + compute canonical hash
# ============================================================

$(STAMP_PREPARE): \
	$(CERTS_DEPLOY) \
	$(STAMP_SOPS) \
	$(INSTALL_FILES_IF_CHANGED)
	@$(call WITH_SECRETS, $(run_as_root) sh -c '\
		set -euo pipefail; \
		mkdir -p "$(dir $(STAMP_PREPARE))" "$(dir $(STAMP_CERTS_CANONICAL))"; \
		env DOMAIN="$(DOMAIN)" \
			LAN_DOMAIN="$(LAN_DOMAIN)" \
			SSL_CANONICAL_DIR="$(SSL_CANONICAL_DIR)" \
			SSL_CERT_ECC="$(SSL_CERT_ECC)" \
			SSL_CHAIN_ECC="$(SSL_CHAIN_ECC)" \
			SSL_KEY_ECC="$(SSL_KEY_ECC)" \
			SSL_CERT_RSA="$(SSL_CERT_RSA)" \
			SSL_CHAIN_RSA="$(SSL_CHAIN_RSA)" \
			SSL_KEY_RSA="$(SSL_KEY_RSA)" \
			ACME_HOME="$(ACME_HOME)" \
		"$(CERTS_DEPLOY)" prepare; \
		\
		chmod 600 "$(SSL_CANONICAL_DIR)/privkey_ecc.pem"; \
		chmod 644 "$(SSL_CANONICAL_DIR)/fullchain_ecc.pem"; \
		\
		install -m 600 "$(SSL_KEY_RSA)" \
			"$(SSL_CANONICAL_DIR)/privkey_rsa.pem"; \
		install -m 644 "$(SSL_CHAIN_RSA)" \
			"$(SSL_CANONICAL_DIR)/fullchain_rsa.pem"; \
		\
		cat \
			"$(SSL_CANONICAL_DIR)/fullchain_ecc.pem" \
			"$(SSL_CANONICAL_DIR)/privkey_ecc.pem" \
			"$(SSL_CANONICAL_DIR)/fullchain_rsa.pem" \
			"$(SSL_CANONICAL_DIR)/privkey_rsa.pem" \
			| sha256sum | awk '\''{print $$1}'\'' \
			> "$(STAMP_CERTS_CANONICAL)"; \
		\
		touch "$(STAMP_PREPARE)"; \
	') || { echo "❌ prepare failed"; exit 1; }

prepare: $(STAMP_PREPARE)

# STAMP_CERTS_CANONICAL is produced by the prepare rule
$(STAMP_CERTS_CANONICAL): $(STAMP_PREPARE)
	@true

# ============================================================
# All deploy targets depend on canonical stamp
# ============================================================
deploy-caddy: \
	$(STAMP_CERTS_CANONICAL) \
	router-install-scripts \
	deploy-nas-caddyfile \
	$(STAMP_SOPS)
	@$(VLOG) "🔧 Deploying Caddy certificates"; \
	if command -v caddy >/dev/null 2>&1; then \
		$(VLOG) "🔄 Reloading Caddy"; \
		if output=$$($(run_as_root) sh -c 'caddy reload --config /etc/caddy/Caddyfile --force' 2>&1); then \
			$(VLOG) "$$output"; \
			echo "✅ Caddy reloaded"; \
		else \
			if [ -n "$$output" ]; then printf '%s\n' "$$output"; fi; \
			echo "⚠️ Caddy CLI reload failed; trying systemd reload"; \
			if output=$$($(run_as_root) systemctl reload caddy 2>&1); then \
				$(VLOG) "$$output"; \
				echo "✅ Caddy reloaded via systemd"; \
			else \
				if [ -n "$$output" ]; then printf '%s\n' "$$output"; fi; \
				echo "⚠️ Systemd reload failed; restarting Caddy"; \
				if output=$$($(run_as_root) systemctl restart caddy 2>&1); then \
					$(VLOG) "$$output"; \
					echo "✅ Caddy restarted"; \
				else \
					status=$$?; \
					if [ -n "$$output" ]; then printf '%s\n' "$$output"; fi; \
					echo "❌ Caddy reload and restart failed"; \
					exit "$$status"; \
				fi; \
			fi; \
		fi; \
	else \
		echo "⚠️ Caddy not installed — skipping reload"; \
	fi

deploy-headscale: headscale-user headscale-dirs $(STAMP_CERTS_CANONICAL) $(STAMP_SOPS)
	@$(VLOG) "🔧 Deploying Headscale certificates"; \
	if systemctl is-active --quiet headscale; then \
		$(VLOG) "🔄 Reloading Headscale"; \
		$(run_as_root) systemctl restart headscale; \
	else \
		echo "⚠️ Headscale not running — skipping reload"; \
	fi

deploy-dnsdist: $(STAMP_CERTS_CANONICAL) $(STAMP_SOPS) | $(run_as_root)
	@$(VLOG) "🔧 Deploying dnsdist certificates"; \
	if systemctl is-active --quiet dnsdist; then \
		$(VLOG) "🔄 Restarting dnsdist (reload unsupported)"; \
		$(run_as_root) systemctl restart dnsdist; \
	else \
		echo "⚠️ dnsdist not running — skipping restart"; \
	fi

deploy-qnap: $(STAMP_CERTS_CANONICAL) $(STAMP_SOPS) $(INSTALL_PATH)/deploy_qnap.sh
	@$(VLOG) "🔧 Deploying QNAP certificates"; \
	$(call WITH_SECRETS, \
		$(INSTALL_PATH)/deploy_qnap.sh \
		"$(LAN_QNAP)" \
		"$(SSL_CANONICAL_DIR)"); \
	$(VLOG) "🔐 QNAP certificates deployed"; \

deploy-dsm: $(STAMP_CERTS_CANONICAL) $(STAMP_SOPS) $(INSTALL_PATH)/deploy_dsm.sh
	@$(call WITH_SECRETS, $(INSTALL_PATH)/deploy_dsm.sh "$(LAN_SYNOLOGY)" "$$DSM_USER" "" "$(SSL_CANONICAL_DIR)"); \
	$(VLOG) "🔐 DSM certificates deployed"; \

deploy-diskstation: deploy-dsm
	@true

# Read-only DSM certificate inventory probe (issue #28 evidence gathering).
# Logs in and calls SYNO.Core.Certificate.Cert method=list only — no
# mutating API calls. Prints every field DSM returns per certificate so
# a content-matching fix can be designed from observed output.
dsm-cert-probe: $(STAMP_SOPS) $(INSTALL_PATH)/dsm-cert-probe.sh
	@$(call WITH_SECRETS, $(INSTALL_PATH)/dsm-cert-probe.sh "$(LAN_SYNOLOGY)" "$$DSM_USER" "" "$(SSL_CANONICAL_DIR)")

# implemented in mk/56_ac86u-certs.mk

# ============================================================
# Validation targets
# ============================================================
validate-caddy:
	@$(call validate_with_status,caddy)

validate-headscale:
	@$(call validate_with_status,headscale)

validate-qnap:
	@# QNAP TS-210 HTTPS handshake is slow (~6.6s measured post-restart,
	@# ~3.3s warm). timeout 5 expired before the cert was presented on
	@# every retry (2026-12-16), causing a deterministic false negative.
	@# timeout 10 covers the slow RSA handshake on this ARM box.
	@expected_fp=$$(openssl x509 \
		-in $(SSL_CANONICAL_DIR)/fullchain_rsa.pem \
		-noout -fingerprint -sha256); \
	observed_fp=""; \
	for i in 1 2 3 4 5; do \
		observed_fp=$$( \
			echo | \
			timeout 10 openssl s_client \
			-connect $(LAN_QNAP):443 \
			-servername qnap.$(LAN_DOMAIN) \
			2>/dev/null | \
			openssl x509 -noout -fingerprint -sha256 \
			2>/dev/null || true \
		); \
		[ -n "$$observed_fp" ] && break; \
		sleep 2; \
	done; \
	if [ -z "$$observed_fp" ]; then \
		echo "❌ [validate][qnap] HTTPS service unavailable"; \
		exit 1; \
	fi; \
	if [ "$$expected_fp" = "$$observed_fp" ]; then \
		echo "✅ [validate][qnap] Validation complete"; \
	else \
		$(VLOG) "ℹ️ Expected: $$expected_fp"; \
		$(VLOG) "ℹ️ Observed: $$observed_fp"; \
		echo "❌ [validate][qnap] Fingerprint mismatch"; \
		exit 1; \
	fi

# DSM uses RSA certificates because Synology's upload API
# does not support ECC certificate uploads.
validate-diskstation:
	@$(VLOG) "🔍 [validate][dsm] Checking certificate on $(LAN_SYNOLOGY):5001..."; \
	expected_fp=$$(openssl x509 \
		-in $(SSL_CANONICAL_DIR)/fullchain_rsa.pem \
		-noout -fingerprint -sha256); \
	observed_fp=$$(echo | \
		timeout 5 openssl s_client \
			-connect $(LAN_SYNOLOGY):5001 \
			-servername $(DOMAIN) \
			2>/dev/null | \
		openssl x509 -noout -fingerprint -sha256 2>/dev/null || true); \
	if [ -z "$$observed_fp" ]; then \
		echo "⚠️ [validate][dsm] DSM unavailable, validation skipped"; \
		exit 0; \
	fi; \
	if [ "$$expected_fp" = "$$observed_fp" ]; then \
		echo "✅ [validate][dsm] Validation complete"; \
	else \
		$(VLOG) "ℹ️ Expected: $$expected_fp"; \
		$(VLOG) "ℹ️ Observed: $$observed_fp"; \
		echo "❌ [validate][dsm] Fingerprint mismatch"; \
		exit 1; \
	fi

.PHONY: validate-proxmox all-proxmox

validate-proxmox: | $(run_as_root)
	@$(run_as_root) $(CERTS_DEPLOY) validate proxmox

all-proxmox: $(STAMP_PREPARE) | $(run_as_root)
	@$(run_as_root) $(CERTS_DEPLOY) deploy proxmox
	@$(run_as_root) $(CERTS_DEPLOY) validate proxmox

# ============================================================
# All-in-one targets
# ============================================================
all-caddy:       $(STAMP_PREPARE) deploy-caddy       validate-caddy
all-headscale:   $(STAMP_PREPARE) deploy-headscale   validate-headscale
all-router:      $(STAMP_PREPARE) deploy-router
all-diskstation: $(STAMP_PREPARE) deploy-diskstation validate-diskstation
all-qnap:        $(STAMP_PREPARE) deploy-qnap        validate-qnap
all-ac86u:       $(STAMP_PREPARE) deploy-ac86u       validate-ac86u

all-remote: \
	all-router \
	all-proxmox \
	all-diskstation \
	all-qnap \
	all-ac86u

# ============================================================
# Cert watchers
# ============================================================
setup-cert-watch-%: scripts/systemd/cert-reload@.service scripts/systemd/$*-cert.path | $(run_as_root)
	@$(run_as_root) sh -c '\
		install -m 0644 scripts/systemd/cert-reload@.service /etc/systemd/system/cert-reload@.service && \
		install -m 0644 scripts/systemd/$*-cert.path /etc/systemd/system/$*-cert.path && \
		systemctl daemon-reload && \
		systemctl enable $*-cert.path \
	'

setup-cert-watch-all: setup-cert-watch-caddy setup-cert-watch-dnsdist setup-cert-watch-headscale

bootstrap-caddy: setup-cert-watch-caddy all-caddy
	@$(VLOG) "🚀 caddy bootstrapped"; \

bootstrap-headscale: setup-cert-watch-headscale all-headscale
	@$(VLOG) "🚀 headscale bootstrapped"; \

bootstrap-diskstation: setup-cert-watch-diskstation all-diskstation
	@$(VLOG) "🚀 diskstation bootstrapped"; \

bootstrap-qnap: setup-cert-watch-qnap all-qnap
	@$(VLOG) "🚀 qnap bootstrapped"; \

bootstrap-all: setup-cert-watch-caddy all-caddy setup-cert-watch-headscale all-headscale
