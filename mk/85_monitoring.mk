# --------------------------------------------------------------------
# mk/85_monitoring.mk
# --------------------------------------------------------------------
# CONTRACT:
# - Monitoring is opt-in and explicit.
# - Prometheus is installed and configured only when requested.
# - No services are enabled implicitly.
# - Configuration is owned by the repo and installed idempotently.
# - Service recycles MUST be conditional on configuration state updates.
# - Unit-file drift MUST be tracked independently from config drift.
# - Configuration validation MUST guard tool utility presence in PATH.
# --------------------------------------------------------------------

PROMETHEUS_CONFIG_SRC := $(REPO_ROOT)/config/prometheus/prometheus.yml
PROMETHEUS_CONFIG_DST := /etc/prometheus/prometheus.yml

PROMETHEUS_UNIT_SRC := $(REPO_ROOT)/config/systemd/prometheus.service.in
PROMETHEUS_UNIT_DST := /etc/systemd/system/prometheus.service

PROMETHEUS_ADDR := $(NAS_LAN_IP):9090
PROMETHEUS_SERVICE := prometheus.service

# Tracking flags
PROMETHEUS_CHANGED_STAMP := $(call STAMP_PATH_FROM_KEY,prometheus-config-changed)
PROMETHEUS_UNIT_CHANGED_STAMP := $(call STAMP_PATH_FROM_KEY,prometheus-unit-changed)

# Absolute Fast-Path Shadow Targets
PROMETHEUS_CONFIG_SHADOW := $(STAMP_DIR_USER)/prometheus_config.shadow
PROMETHEUS_UNIT_SHADOW := $(STAMP_DIR_USER)/prometheus_unit.shadow

PROMETHEUS_USER := prometheus
PROMETHEUS_GROUP := prometheus

# Prometheus TSDB must not live on the root filesystem, e.g. not /var/lib/prometheus
PROMETHEUS_DATA_DIR := /tank/prometheus

.PHONY: prometheus-dirs

prometheus-dirs: | $(run_as_root)
	@$(run_as_root) sh -eu -c '\
	install -d \
		-o "$(PROMETHEUS_USER)" \
		-g "$(PROMETHEUS_GROUP)" \
		-m 0755 \
		"$(PROMETHEUS_DATA_DIR)"'

.PHONY: \
	monitoring \
	prometheus \
	prometheus-install \
	prometheus-enable \
	prometheus-restart \
	prometheus-status

# --------------------------------------------------------------------
# Entrypoints
# --------------------------------------------------------------------
monitoring: prometheus
	@$(VLOG) "📊 Monitoring stack ready"

prometheus: \
	prometheus-install \
	prometheus-dirs \
	$(PROMETHEUS_UNIT_SHADOW) \
	$(PROMETHEUS_CONFIG_SHADOW) \
	prometheus-enable \
	prometheus-restart | $(run_as_root)
	@if $(run_as_root) systemctl is-active --quiet $(PROMETHEUS_SERVICE); then \
		$(VLOG) "📊 Prometheus UI reachable at: http://$(PROMETHEUS_ADDR)"; \
		$(VLOG) "🚀 Prometheus observability ready"; \
	else \
		echo "❌ Prometheus failed to start"; \
		exit 1; \
	fi

# --------------------------------------------------------------------
# Installation (Gated by binary existence to bypass apt completely)
# --------------------------------------------------------------------
prometheus-install: | ensure-host-default-route $(run_as_root)
	@if ! command -v prometheus >/dev/null 2>&1; then \
		$(VLOG) "📦 Installing Prometheus via package toolchain..."; \
		$(call apt_update_if_needed); \
		$(run_as_root) env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends prometheus; \
	  fi

# --------------------------------------------------------------------
# Systemd Unit Deployment via Shadow Invariant Check
# --------------------------------------------------------------------
$(PROMETHEUS_UNIT_SHADOW): \
	$(PROMETHEUS_UNIT_SRC) \
	install-all \
	| prometheus-install

	@$(run_as_root) mkdir -p "$(dir $(PROMETHEUS_UNIT_CHANGED_STAMP))"
	@mkdir -p $(dir $@)

	@tmp="$$(mktemp --suffix=.service)"; \
	PROMETHEUS_DATA_DIR="$(PROMETHEUS_DATA_DIR)" \
	envsubst < "$(PROMETHEUS_UNIT_SRC)" > "$$tmp"; \
	OLD_HASH=$$(sha256sum "$(PROMETHEUS_UNIT_DST)" 2>/dev/null | awk '{print $$1}') || OLD_HASH=""; \
	NEW_HASH=$$(sha256sum "$$tmp" | awk '{print $$1}'); \
	if [ "$$OLD_HASH" != "$$NEW_HASH" ]; then \
		$(VLOG) "🔍 Validating Prometheus systemd unit structure"; \
		if command -v systemd-analyze >/dev/null 2>&1; then \
			systemd-analyze verify "$$tmp" 2>&1 | grep -v "index_serv.service" || true; \
		fi; \
		$(VLOG) "🔧 Syncing Prometheus systemd unit asset"; \
		$(call install_file,$$tmp,$(PROMETHEUS_UNIT_DST),$(ROOT_UID),$(ROOT_GID),0644); \
		$(run_as_root) touch "$(PROMETHEUS_UNIT_CHANGED_STAMP)"; \
	fi; \
	rm -f "$$tmp"

	@touch "$@"

# --------------------------------------------------------------------
# Configuration Deployment via Shadow Invariant Check
# --------------------------------------------------------------------
$(PROMETHEUS_CONFIG_SHADOW): $(PROMETHEUS_CONFIG_SRC) install-all | prometheus-install
	@$(run_as_root) mkdir -p "$(dir $(PROMETHEUS_CHANGED_STAMP))"
	@mkdir -p $(dir $@)
	@OLD_HASH=$$(sha256sum "$(PROMETHEUS_CONFIG_DST)" 2>/dev/null | awk '{print $$1}') || OLD_HASH=""; \
	NEW_HASH=$$(sha256sum "$(PROMETHEUS_CONFIG_SRC)" 2>/dev/null | awk '{print $$1}') || NEW_HASH=""; \
	if [ "$$OLD_HASH" != "$$NEW_HASH" ]; then \
		$(VLOG) "🔍 Validating Prometheus configuration"; \
		if ! command -v promtool >/dev/null 2>&1; then \
			echo "ERROR: promtool not found in PATH. Ensure prometheus-install has executed successfully." >&2; \
			exit 1; \
		fi; \
		promtool check config $(PROMETHEUS_CONFIG_SRC); \
		$(VLOG) "📦 Syncing Prometheus configuration"; \
		$(call install_file,$(PROMETHEUS_CONFIG_SRC),$(PROMETHEUS_CONFIG_DST),$(ROOT_UID),$(ROOT_GID),0644); \
		$(run_as_root) touch "$(PROMETHEUS_CHANGED_STAMP)"; \
	fi
	@touch "$@"

# --------------------------------------------------------------------
# Enable and State Management
# --------------------------------------------------------------------
prometheus-enable: $(PROMETHEUS_UNIT_SHADOW) prometheus-dirs | $(run_as_root)
	@if ! $(run_as_root) systemctl is-enabled --quiet $(PROMETHEUS_SERVICE) 2>/dev/null; then \
		$(VLOG) "⚙️ Enabling Prometheus service"; \
		$(run_as_root) systemctl enable $(PROMETHEUS_SERVICE); \
	  fi

# --------------------------------------------------------------------
# Service Recycles (Strictly Conditional on Flags)
# --------------------------------------------------------------------
prometheus-restart: prometheus-dirs | $(run_as_root)
	@NEED_RELOAD=0; NEED_RESTART=0; \
	UNIT_STAMP=""; CONFIG_STAMP=""; \
	if mv "$(PROMETHEUS_UNIT_CHANGED_STAMP)" \
	      "$(PROMETHEUS_UNIT_CHANGED_STAMP).$$" 2>/dev/null; then \
		UNIT_STAMP="$(PROMETHEUS_UNIT_CHANGED_STAMP).$$"; \
		NEED_RELOAD=1; \
		NEED_RESTART=1; \
	fi; \
	if mv "$(PROMETHEUS_CHANGED_STAMP)" \
	      "$(PROMETHEUS_CHANGED_STAMP).$$" 2>/dev/null; then \
		CONFIG_STAMP="$(PROMETHEUS_CHANGED_STAMP).$$"; \
		NEED_RESTART=1; \
	fi; \
	trap 'rc=$$?; \
		if [ $$rc -ne 0 ]; then \
			[ -n "$$UNIT_STAMP" ] && mv -f "$$UNIT_STAMP" "$(PROMETHEUS_UNIT_CHANGED_STAMP)"; \
			[ -n "$$CONFIG_STAMP" ] && mv -f "$$CONFIG_STAMP" "$(PROMETHEUS_CHANGED_STAMP)"; \
		fi; \
		exit $$rc' EXIT; \
	if [ "$$NEED_RELOAD" -eq 1 ]; then \
		$(VLOG) "🔄 Prometheus unit changed — executing daemon-reload"; \
		$(run_as_root) systemctl daemon-reload; \
	fi; \
	if [ "$$NEED_RESTART" -eq 1 ]; then \
		$(VLOG) "🔄 Prometheus state modification verified — restarting service"; \
		$(run_as_root) systemctl restart $(PROMETHEUS_SERVICE); \
	fi; \
	rm -f "$$UNIT_STAMP" "$$CONFIG_STAMP"; \
	trap - EXIT

# --------------------------------------------------------------------
# Status Helper
# --------------------------------------------------------------------
prometheus-status: | $(run_as_root)
	@$(run_as_root) systemctl status $(PROMETHEUS_SERVICE) --no-pager
