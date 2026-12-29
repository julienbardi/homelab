# mk/60_unbound.mk — Unbound orchestration (config-only, pure DAG)

UNBOUND_RESTART_STAMP := $(call STAMP_PATH_FROM_KEY,unbound-restart)
STAMP_UNBOUND_ANCHOR  := $(STAMP_DIR_ROOT)/unbound_anchor.sha256

SYSCTL_UNBOUND_SRC := $(REPO_ROOT)/config/sysctl/99-unbound-buffers.conf
SYSCTL_UNBOUND_DST := /etc/sysctl.d/99-unbound-buffers.conf

UNBOUND_CONF_SRC := $(REPO_ROOT)/config/unbound/unbound.conf
UNBOUND_CONF_DST := /etc/unbound/unbound.conf

UNBOUND_LOCAL_INTERNAL_SRC := $(REPO_ROOT)/config/unbound/unbound.conf.d/local-internal.conf
UNBOUND_LOCAL_INTERNAL_DST := /etc/unbound/unbound.conf.d/local-internal.conf

.PHONY: \
	deploy-unbound \
	deploy-unbound-sysctl \
	fetch-root-hints \
	update-root-hints \
	ensure-dnssec-trust-anchor \
	deploy-unbound-config \
	deploy-unbound-local-internal \
	deploy-unbound-recursion \
	unbound-health

# ------------------------------------------------------------
# Sysctl (safe: kernel tuning only)
# ------------------------------------------------------------
deploy-unbound-sysctl: | $(run_as_root) $(INSTALL_FILE_IF_CHANGED)
	@changed=0; rc=0; \
	$(call install_file,$(SYSCTL_UNBOUND_SRC),$(SYSCTL_UNBOUND_DST),root,root,0644) || rc=$$?; \
	case "$${rc:-0}" in \
		0) ;; \
		$(INSTALL_IF_CHANGED_EXIT_CHANGED)) changed=1 ;; \
		*) exit "$$rc" ;; \
	esac; \
	if [ $$changed -eq 1 ]; then \
		$(VLOG) "🔄 sysctl config updated — reloading"; \
		$(run_as_root) $(SYSCTL_BIN) --system >/dev/null; \
		$(call STAMP_WRITE,$(UNBOUND_RESTART_STAMP),drift,unbound-restart); \
	fi

# ------------------------------------------------------------
# Root hints (pure data)
# ------------------------------------------------------------
fetch-root-hints: $(INSTALL_URL_FILE_IF_CHANGED) | $(run_as_root)
	@rc=0; \
	$(run_as_root) timeout -k 2 15 $(INSTALL_URL_FILE_IF_CHANGED) \
		-q \
		https://www.internic.net/domain/named.root \
		$(REPO_ROOT)/config/unbound/root.hints \
		$(USER_UID) \
		$(USER_GID) \
		0664 \
		"" \
		"root-hints" \
	|| rc=$$?; \
	case "$$rc" in \
	$(INSTALL_IF_CHANGED_EXIT_UNCHANGED)) \
		[ "$(VERBOSE)" -lt 1 ] || $(VLOG) "ℹ️ root.hints is already up to date in repository source"; \
		;; \
	$(INSTALL_IF_CHANGED_EXIT_CHANGED)) \
		echo "✅ root.hints successfully verified and updated in repository source"; \
		;; \
	*) echo "⚠️ Unable to refresh root.hints from Internic; using existing repository copy"; \
		;; \
	esac

update-root-hints: fetch-root-hints | $(run_as_root) $(INSTALL_FILE_IF_CHANGED)
	@if [ "$(VERBOSE)" -ge "1" ]; then $(VLOG) "🌐 Installing static root hints"; fi; \
	$(run_as_root) install -d -m 0750 -o root -g unbound /var/lib/unbound; \
	rc=0; \
	$(call install_file,$(REPO_ROOT)/config/unbound/root.hints,/var/lib/unbound/root.hints,root,unbound,0664) || rc=$$?; \
	case "$${rc:-0}" in \
		0) ;; \
		$(INSTALL_IF_CHANGED_EXIT_CHANGED)) \
			$(VLOG) "🔄 root.hints updated — scheduling restart. ➡️ Run 'make deploy-unbound' to apply changes"; \
			$(call STAMP_WRITE,$(UNBOUND_RESTART_STAMP),drift,unbound-restart); \
			;; \
		*) exit "$$rc" ;; \
	esac

# ------------------------------------------------------------
# Trust anchor (stamp-driven, no service control)
# ------------------------------------------------------------
ensure-dnssec-trust-anchor: $(STAMP_UNBOUND_ANCHOR)
	@echo "✅ root key present"

$(STAMP_UNBOUND_ANCHOR):
	@$(VLOG) "🔑 Ensuring DNSSEC trust anchor -> /var/lib/unbound/root.key"
	@$(run_as_root) sh -c '\
		set -euo pipefail; \
		install -d -m 0750 -o root -g unbound /var/lib/unbound; \
		unbound-anchor -a /var/lib/unbound/root.key; \
		chown unbound:unbound /var/lib/unbound/root.key; \
		chmod 0644 /var/lib/unbound/root.key; \
		sha256sum /var/lib/unbound/root.key | awk "{print \$$1}" > "$(STAMP_UNBOUND_ANCHOR)"; \
		$(VLOG) "🔐 DNSSEC trust anchor updated"; \
	'

# ------------------------------------------------------------
# Config deployment
# ------------------------------------------------------------
deploy-unbound-config: update-root-hints deploy-unbound-local-internal | $(run_as_root) $(INSTALL_FILE_IF_CHANGED)
	@$(run_as_root) install -d -m 0755 /etc/unbound /etc/unbound/unbound.conf.d
	@changed=0; rc=0; \
	$(call install_file,$(UNBOUND_CONF_SRC),$(UNBOUND_CONF_DST),root,root,0644) || rc=$$?; \
	case "$${rc:-0}" in \
		0) ;; \
		$(INSTALL_IF_CHANGED_EXIT_CHANGED)) changed=1 ;; \
		*) exit "$$rc" ;; \
	esac; \
	if [ $$changed -eq 1 ]; then \
		$(VLOG) "🔄 unbound.conf updated — scheduling restart"; \
		$(call STAMP_WRITE,$(UNBOUND_RESTART_STAMP),drift,unbound-restart); \
	fi

deploy-unbound-local-internal: | $(run_as_root) $(INSTALL_FILE_IF_CHANGED)
	@changed=0; rc=0; \
	$(call install_file,$(UNBOUND_LOCAL_INTERNAL_SRC),$(UNBOUND_LOCAL_INTERNAL_DST),root,root,0644) || rc=$$?; \
	case "$${rc:-0}" in \
		0) ;; \
		$(INSTALL_IF_CHANGED_EXIT_CHANGED)) changed=1 ;; \
		*) exit "$$rc" ;; \
	esac; \
	if [ $$changed -eq 1 ]; then \
		$(VLOG) "🔄 local-internal.conf updated — scheduling restart"; \
		$(call STAMP_WRITE,$(UNBOUND_RESTART_STAMP),drift,unbound-restart); \
	fi

# ------------------------------------------------------------
# Unbound health (read-only, no lifecycle control)
# ------------------------------------------------------------
unbound-health: | $(run_as_root)
	@if [ "$(VERBOSE)" -ge "1" ]; then $(VLOG) "🔍 Unbound health check"; fi; \
	\
	# 1. Process check \
	if pgrep -x unbound >/dev/null 2>&1; then \
		if [ "$(VERBOSE)" -ge "1" ]; then echo "✅ process: unbound running"; fi; \
	else \
		echo "❌ process: unbound NOT running"; \
		exit 1; \
	fi; \
	\
	# 2. Control socket check \
	if $(run_as_root) unbound-control -c /etc/unbound/unbound.conf status >/dev/null 2>&1; then \
		if [ "$(VERBOSE)" -ge "1" ]; then echo "✅ control socket: responding"; fi; \
	else \
		echo "❌ control socket: not responding"; \
		exit 1; \
	fi; \
	\
	# 3.DNS functional check (internal) \
	if [ "$$(dig +short @127.0.0.1 -p $(UNBOUND_PORT) $(DOMAIN) CNAME)" = "" ]; then \
		if [ "$(VERBOSE)" -ge "1" ]; then echo "✅ internal DNS OK"; fi; \
	else \
		echo "❌ internal DNS FAILED"; \
		exit 1; \
	fi; \
	\
	# 4. DNS functional check (external) \
	if dig +short @127.0.0.1 cloudflare.com A >/dev/null 2>&1; then \
		if [ "$(VERBOSE)" -ge "1" ]; then echo "✅ external DNS OK"; fi; \
	else \
		echo "❌ external DNS FAILED"; \
		exit 1; \
	fi; \
	\
	if [ "$(VERBOSE)" -ge "1" ]; then echo "🎉 Unbound health: ALL CHECKS PASSED"; fi

.PHONY: enable-homelab-unbound
enable-homelab-unbound: deploy-homelab-unbound-service
	@if [ "$(VERBOSE)" -ge "1" ]; then $(VLOG) "🚀 Enabling homelab-unbound.service"; fi; \
	message=""; \
	if ! systemctl is-enabled --quiet homelab-unbound.service 2>/dev/null; then \
		$(run_as_root) systemctl enable homelab-unbound.service; \
		message="enabled"; \
	else \
		message="already enabled"; \
	fi; \
	if ! systemctl is-active --quiet homelab-unbound.service; then \
		$(run_as_root) sh -c '[ -f /etc/unbound/unbound_server.pem ] || unbound-control-setup -d /etc/unbound'; \
		$(run_as_root) systemctl start homelab-unbound.service; \
		message="$$message and started"; \
	else \
		message="$$message and already active"; \
	fi; \
	if [ "$$message" != "already enabled and already active" -o "$(VERBOSE)" -ge "1" ]; then $(VLOG) "🟢 homelab-unbound $$message"; fi \

deploy-homelab-unbound-service: | $(run_as_root) $(INSTALL_FILE_IF_CHANGED)
	@rc=0; \
	$(call install_file,$(REPO_ROOT)/config/systemd/homelab-unbound.service,/etc/systemd/system/homelab-unbound.service,root,root,0644) || rc=$$?; \
	case "$${rc:-0}" in \
		0) ;; \
		$(INSTALL_IF_CHANGED_EXIT_CHANGED)) \
			$(VLOG) "🔄 homelab-unbound.service unit updated — reloading systemd context"; \
			$(run_as_root) systemctl daemon-reload; \
			$(call STAMP_WRITE,$(UNBOUND_RESTART_STAMP),drift,unbound-restart); \
			;; \
		*) exit "$$rc" ;; \
	esac

# ------------------------------------------------------------
# Boot-to-recursion transition (runtime control, no restart)
# ------------------------------------------------------------
# Installs the transition script + oneshot unit. The script disables
# the boot-time forwarders only after verifying local recursive
# resolution and DNSSEC enforcement, restoring them on failure.
# Runs after every drift restart (forwarding is restored by the
# restart itself), once at boot via the enabled unit, and on every
# deploy-unbound-recursion run (enabling alone does not start a
# WantedBy=multi-user.target unit after boot).
deploy-unbound-recursion: $(INSTALL_PATH)/unbound-recursion-transition.sh | $(run_as_root) $(INSTALL_FILE_IF_CHANGED)
	@rc=0; \
	$(call install_file,$(REPO_ROOT)/config/systemd/homelab-unbound-recursion.service,/etc/systemd/system/homelab-unbound-recursion.service,root,root,0644) || rc=$$?; \
	case "$${rc:-0}" in \
		0) ;; \
		$(INSTALL_IF_CHANGED_EXIT_CHANGED)) \
			$(VLOG) "🔄 homelab-unbound-recursion.service unit updated — reloading systemd context"; \
			$(run_as_root) systemctl daemon-reload; \
			;; \
		*) exit "$$rc" ;; \
	esac; \
	if ! systemctl is-enabled --quiet homelab-unbound-recursion.service 2>/dev/null; then \
		$(run_as_root) systemctl enable homelab-unbound-recursion.service; \
		$(VLOG) "🟢 homelab-unbound-recursion.service enabled"; \
	fi; \
	$(run_as_root) systemctl start homelab-unbound-recursion.service || echo "⚠️ recursion transition failed; boot forwarders restored"

deploy-unbound: deploy-unbound-config deploy-homelab-unbound-service deploy-unbound-recursion
	@if [ -f "$(UNBOUND_RESTART_STAMP)" ]; then \
		$(VLOG) "🔄 Executing deferred restart for homelab-unbound.service due to configuration drift"; \
		$(run_as_root) sh -c '[ -f /etc/unbound/unbound_server.pem ] || unbound-control-setup -d /etc/unbound'; \
		$(run_as_root) sh -c 'systemctl restart homelab-unbound.service && rm -f "$(UNBOUND_RESTART_STAMP)"'; \
		$(VLOG) "🔄 Re-running boot-to-recursion transition after restart"; \
		$(run_as_root) /usr/local/bin/unbound-recursion-transition.sh || echo "⚠️ recursion transition failed; boot forwarders restored"; \
	else \
		if [ "$(VERBOSE)" -ge "1" ]; then $(VLOG) "🟢 Unbound configuration layout holds no drift"; fi;\
	fi

.PHONY: enable-unbound
enable-unbound: enable-homelab-unbound

.PHONY: verify-internal-dns
# Read-only: no enable-unbound prerequisite. service-phase enables
# unbound before invoking this target; standalone runs only query it.
verify-internal-dns:
	@if [ "$(VERBOSE)" -ge "1" ]; then $(VLOG) "🔍 Verifying internal DNS"; fi; \
	if [ "$$(dig +short @127.0.0.1 -p $(UNBOUND_PORT) $(DOMAIN) CNAME)" = "" ]; then \
		if [ "$(VERBOSE)" -ge "1" ]; then echo "✅ internal DNS OK"; fi; \
	else \
		echo "❌ internal DNS FAILED"; \
		exit 1; \
	fi
