# --------------------------------------------------------------------
# mk/81_headscale.mk
# --------------------------------------------------------------------
# CONTRACT:
# - Uses $(run_as_root) from mk/01_common.mk.
# - Calls with argv tokens, not quoted strings.
# - Operators escaped so they survive Make parsing.
# - Zero-overhead fast-path: Services ONLY recycle on concrete drift.
# --------------------------------------------------------------------

HEADSCALE_BIN := $(INSTALL_PATH)/headscale

HEADSCALE_VERSION := 0.29.9

HEADSCALE_URL := https://github.com/juanfont/headscale/releases/download/v$(HEADSCALE_VERSION)/headscale_$(HEADSCALE_VERSION)_linux_amd64

HEADSCALE_SHA256 := b40becb5d94675a05fa7ec11a5ccd0c5c92ecaf03aee80afd3b0c05ef1cfe746

HEADSCALE_STAMP := $(call STAMP_PATH_FROM_KEY,headscale)
# Headscale stamp directory order-only dependencies (root scope)
$(HEADSCALE_STAMP): ensure-state-dirs

HEADSCALE_CONFIG_SRC := config/headscale/config.yaml
HEADSCALE_CONFIG_DST := /etc/headscale/config.yaml

HEADSCALE_DERP_CONFIG_SRC := config/headscale/derp.yaml
HEADSCALE_DERP_CONFIG_DST := /etc/headscale/derp.yaml

HEADSCALE_ACL_SRC := config/headscale/acl.json
HEADSCALE_ACL_DST := /etc/headscale/acl.json

HEADSCALE_METRICS_URL := http://$(LAN_NAS):9091/metrics
HEADSCALE_HEALTH_URL := http://127.0.0.1:8910/health

# Fast-Path Shadow Targets & Change Flags
HEADSCALE_CHANGED_STAMP := $(STAMP_DIR_USER)/headscale_state_changed.stamp
HEADSCALE_CONFIG_SHADOW  := $(STAMP_DIR_USER)/headscale_config.shadow
HEADSCALE_DERP_SHADOW    := $(STAMP_DIR_USER)/headscale_derp.shadow
HEADSCALE_UNIT_SHADOW    := $(STAMP_DIR_USER)/headscale_unit.shadow
HEADSCALE_OVERRIDE_SHADOW:= $(STAMP_DIR_USER)/headscale_override.shadow
# Headscale stamp directory order-only dependencies (root scope)
$(HEADSCALE_CHANGED_STAMP):      | $(STAMP_DIR_USER)
$(HEADSCALE_CONFIG_SHADOW):      | $(STAMP_DIR_USER)
$(HEADSCALE_DERP_SHADOW):        | $(STAMP_DIR_USER)
$(HEADSCALE_UNIT_SHADOW):        | $(STAMP_DIR_USER)
$(HEADSCALE_OVERRIDE_SHADOW):    | $(STAMP_DIR_USER)

# Strictly serialize step execution order under high -j jobs
.NOTPARALLEL: headscale headscale-restart headscale-acls headscale-verify

.PHONY: \
	headscale \
	headscale-bin \
	headscale-bootstrap \
	headscale-restart \
	headscale-acls \
	headscale-verify \
	headscale-verify-run \
	headscale-wait-ready \
	headscale-metrics \
	headscale-logs \
	test-headscale-core \
	test-headscale-unit \
	test-headscale-override \
	rotate-noise-key-dangerous \
	rotate-noise-key \
	headscale-user \
	headscale-dirs \
	headscale-debug

# --------------------------------------------------------------------
# Ensure /etc/headscale directory and files have correct ownership
# --------------------------------------------------------------------
.PHONY: headscale-key-perms
headscale-key-perms: headscale-dirs
	@$(run_as_root) /bin/sh -c '\
	if [ -f /etc/headscale/noise_private.key ]; then \
		chown $(HEADSCALE_USER):$(HEADSCALE_GROUP) /etc/headscale/noise_private.key && \
		chmod 0640 /etc/headscale/noise_private.key; \
	fi'

# --------------------------------------------------------------------
# Main Orchestration Target (Gated Fast-Path Entrypoint)
# --------------------------------------------------------------------
headscale: \
	headscale-user \
	headscale-dirs \
	headscale-bin \
	$(HEADSCALE_UNIT_SHADOW) \
	$(HEADSCALE_OVERRIDE_SHADOW) \
	$(HEADSCALE_CONFIG_SHADOW) \
	$(HEADSCALE_DERP_SHADOW) \
	headscale-key-perms \
	headscale-acls \
	headscale-restart \
	headscale-verify
	@$(run_as_root) systemctl is-active --quiet headscale \
		&& echo "✅  Headscale running"
	@$(VLOG) "ℹ️  For detailed Headscale status:"
	@$(VLOG) "      sudo systemctl status headscale"
	@$(VLOG) "      sudo journalctl -u headscale -n 200"
	@$(VLOG) "📊 Metrics available at: $(HEADSCALE_METRICS_URL)"
	@$(VLOG) "🚀 Headscale control plane ready"

# --------------------------------------------------------------------
# Headscale binary (via centralized GitHub installer)
# --------------------------------------------------------------------
headscale-bin: \
	headscale-user \
	headscale-dirs \
	$(INSTALL_FILE_IF_CHANGED) \
	$(INSTALL_PATH)/install_github_asset.sh \
	| $(HEADSCALE_STAMP)
	@$(VLOG) "📦 Ensuring Headscale binary"
	@$(run_as_root) $(INSTALL_PATH)/install_github_asset.sh \
			$(HEADSCALE_URL) \
			$(HEADSCALE_BIN) \
			$(HEADSCALE_SHA256) \
			$(HEADSCALE_STAMP)

# --------------------------------------------------------------------
# Shadow Target Rules (Detects absolute drift securely)
# --------------------------------------------------------------------
$(HEADSCALE_UNIT_SHADOW): config/systemd/headscale.service | headscale-bin
	@OLD_HASH=$$(sha256sum "/etc/systemd/system/headscale.service" 2>/dev/null | awk '{print $$1}') || OLD_HASH=""; \
	NEW_HASH=$$(sha256sum "config/systemd/headscale.service" 2>/dev/null | awk '{print $$1}') || NEW_HASH=""; \
	if [ "$$OLD_HASH" != "$$NEW_HASH" ]; then \
		$(VLOG) "⚙️ Syncing Headscale systemd unit"; \
		$(run_as_root) sh -c '\
			install -m 0644 config/systemd/headscale.service /etc/systemd/system/headscale.service && \
			systemctl daemon-reload && systemctl enable headscale \
		' && \
		touch "$(HEADSCALE_CHANGED_STAMP)"; \
	  fi
	@touch "$@"

$(HEADSCALE_OVERRIDE_SHADOW): config/systemd/headscale.service.d/override.conf | headscale-bin
	@OLD_HASH=$$(sha256sum "/etc/systemd/system/headscale.service.d/override.conf" 2>/dev/null | awk '{print $$1}') || OLD_HASH=""; \
	NEW_HASH=$$(sha256sum "config/systemd/headscale.service.d/override.conf" 2>/dev/null | awk '{print $$1}') || NEW_HASH=""; \
	if [ "$$OLD_HASH" != "$$NEW_HASH" ]; then \
		$(VLOG) "⚙️ Syncing Headscale systemd drop-in override"; \
		$(run_as_root) sh -c '\
			install -d -m 0755 /etc/systemd/system/headscale.service.d && \
			install -m 0644 config/systemd/headscale.service.d/override.conf /etc/systemd/system/headscale.service.d/override.conf && \
			systemctl daemon-reload \
		' && \
		touch "$(HEADSCALE_CHANGED_STAMP)"; \
	  fi
	@touch "$@"

$(HEADSCALE_CONFIG_SHADOW): $(HEADSCALE_CONFIG_SRC) | headscale-bin
	@OLD_HASH=$$(sha256sum "$(HEADSCALE_CONFIG_DST)" 2>/dev/null | awk '{print $$1}') || OLD_HASH=""; \
	NEW_HASH=$$(sha256sum "$(HEADSCALE_CONFIG_SRC)" 2>/dev/null | awk '{print $$1}') || NEW_HASH=""; \
	if [ "$$OLD_HASH" != "$$NEW_HASH" ]; then \
		$(VLOG) "🔧 Syncing Headscale system configuration"; \
		$(call install_file,$(HEADSCALE_CONFIG_SRC),$(HEADSCALE_CONFIG_DST),$(HEADSCALE_USER),$(HEADSCALE_GROUP),0640) && \
		touch "$(HEADSCALE_CHANGED_STAMP)"; \
	  fi
	@touch "$@"

$(HEADSCALE_DERP_SHADOW): $(HEADSCALE_DERP_CONFIG_SRC) | headscale-bin
	@OLD_HASH=$$(sha256sum "$(HEADSCALE_DERP_CONFIG_DST)" 2>/dev/null | awk '{print $$1}') || OLD_HASH=""; \
	NEW_HASH=$$(sha256sum "$(HEADSCALE_DERP_CONFIG_SRC)" 2>/dev/null | awk '{print $$1}') || NEW_HASH=""; \
	if [ "$$OLD_HASH" != "$$NEW_HASH" ]; then \
		$(VLOG) "🔧 Syncing Headscale DERP configuration"; \
		$(call install_file,$(HEADSCALE_DERP_CONFIG_SRC),$(HEADSCALE_DERP_CONFIG_DST),$(HEADSCALE_USER),$(HEADSCALE_GROUP),0640) && \
		touch "$(HEADSCALE_CHANGED_STAMP)"; \
	  fi
	@touch "$@"

# --------------------------------------------------------------------
# Service Lifecycle Control (Strictly Conditional)
# --------------------------------------------------------------------
# Binary drift: install_github_asset.sh updates $(HEADSCALE_BIN) but
# does not touch HEADSCALE_CHANGED_STAMP. If the binary is newer
# than the running process, the daemon is still on the old build.
# (Comments must stay above the recipe: tab-prefixed '#' lines are
# stripped by make and break the backslash continuation chain.)
headscale-restart: headscale-user headscale-dirs headscale-bin
	@NEED_RESTART=0; \
	if [ -f "$(HEADSCALE_CHANGED_STAMP)" ]; then \
		NEED_RESTART=1; \
	fi; \
	if ! $(run_as_root) systemctl is-active --quiet headscale 2>/dev/null; then NEED_RESTART=1; fi; \
	bin_mtime="$$( $(run_as_root) stat -c %Y "$(HEADSCALE_BIN)" 2>/dev/null || echo 0 )"; \
	entered="$$( $(run_as_root) systemctl show -p ActiveEnterTimestamp --value headscale 2>/dev/null || true )"; \
	proc_start=0; \
	if [ -n "$$entered" ]; then proc_start=$$(date -d "$$entered" +%s 2>/dev/null || echo 0); fi; \
	if [ "$$bin_mtime" -gt 0 ] && [ "$$bin_mtime" -gt "$$proc_start" ]; then NEED_RESTART=1; fi; \
	if [ "$$NEED_RESTART" -eq 1 ]; then \
		$(VLOG) "🔄 Invariant modification verified — restarting Headscale control plane"; \
		$(run_as_root) systemctl restart headscale; \
		rm -f "$(HEADSCALE_CHANGED_STAMP)"; \
	else \
		$(VLOG) "⏩ Headscale already converged"; \
	fi

# --------------------------------------------------------------------
# Verification Suite (Gated by Drift Signature)
# --------------------------------------------------------------------
# Define a function instead of a target
define HEADSCALE_VERIFY_FN
	/bin/sh -c '\
	$(VLOG) "[verify] 🔍 Verifying Headscale"; \
	\
	$(run_as_root) systemctl is-active --quiet headscale || exit 1; \
	$(VLOG) "[verify] ✅ Headscale service running"; \
	'
endef

headscale-debug: | $(run_as_root)
	@$(run_as_root) systemctl status headscale --no-pager
	@$(run_as_root) journalctl -u headscale -n 200 --no-pager

headscale-verify: headscale-user headscale-dirs
	@$(call HEADSCALE_VERIFY_FN)

# Deterministic sequential validation wrapper target
headscale-verify-run: headscale-user headscale-dirs headscale-wait-ready test-headscale-core test-headscale-unit test-headscale-override

headscale-wait-ready: headscale-user headscale-dirs
	@$(VLOG) "ℹ️ Waiting for Headscale API"
	@$(run_as_root) sh -c '\
		i=1; \
		while [ $$i -le 10 ]; do \
			if curl -fsS "$(HEADSCALE_HEALTH_URL)" >/dev/null 2>&1; then \
				echo "✅ Headscale API ready"; \
				exit 0; \
			fi; \
			sleep 1; \
			i=$$((i + 1)); \
		done; \
		echo "❌ Headscale API did not become ready"; \
		exit 1; \
	'

test-headscale-core: headscale-user headscale-dirs
	@if ! $(run_as_root) systemctl is-active --quiet headscale; then \
		echo "[verify] ❌ Service NOT active"; \
		exit 1; \
	else \
		echo "[verify] ✅ Service active"; \
	fi
	@if $(run_as_root) systemctl is-enabled --quiet headscale; then \
		echo "[verify] ✅ Service unit enabled"; \
	else \
		echo "[verify] ❌ Service unit NOT enabled; re-enabling..."; \
		$(run_as_root) systemctl enable headscale; \
		exit 1; \
	fi
	@if ! $(run_as_root) $(HEADSCALE_BIN) configtest --config /etc/headscale/config.yaml >/dev/null; then \
		echo "[verify] ❌ Configtest FAILED"; \
		exit 1; \
	else \
		echo "[verify] ✅ Configtest passed"; \
	fi
	@if [ -s "$(HEADSCALE_ACL_DST)" ] && [ "$$(tr -d '[:space:]' < $(HEADSCALE_ACL_DST))" != "{}" ]; then \
		if ! $(run_as_root) $(HEADSCALE_BIN) policy show >/dev/null 2>&1; then \
			echo "[verify] ❌ ACL policy loaded but evaluation FAILED"; \
			exit 1; \
		fi; \
	fi
	@echo "[verify] ✅ ACL policy state verified"
	@if ! $(run_as_root) $(HEADSCALE_BIN) nodes list >/dev/null; then \
		echo "[verify] ❌ Node list FAILED"; \
		exit 1; \
	else \
		echo "[verify] ✅ Nodes reachable"; \
	fi

test-headscale-unit: headscale-user headscale-dirs
	@cmp -s config/systemd/headscale.service /etc/systemd/system/headscale.service \
		&& echo "[verify] ✅ systemd unit matches repo" \
		|| (echo "[verify] ❌ systemd unit differs from repo"; exit 1)

test-headscale-override: headscale-user headscale-dirs
	@cmp -s config/systemd/headscale.service.d/override.conf /etc/systemd/system/headscale.service.d/override.conf \
		&& echo "[verify] ✅ override matches repo" \
		|| (echo "[verify] ❌ override differs from repo"; exit 1)

# --------------------------------------------------------------------
# Diagnostics and Administrative Helpers
# --------------------------------------------------------------------
headscale-logs: | $(run_as_root)
	@echo "📜 Tailing Headscale logs (Ctrl-C to exit)"
	@$(run_as_root) journalctl -u headscale -f -n 100

headscale-metrics:
	@$(VLOG) "📊 Headscale metrics:"
	@curl -fsS $(HEADSCALE_METRICS_URL) | sed -n '1,40p'

rotate-noise-key-dangerous: rotate-noise-key

rotate-noise-key: headscale-user headscale-dirs headscale-bin
	@echo "⚠️ ROTATE HEADSCALE NOISE KEY — this will disconnect all clients"
	@read -p "Type YES to ROTATE THE NOISE KEY: " confirm && [ "$$confirm" = "YES" ] || (echo "aborting"; exit 1)
	@echo "⚠️ Proceeding with Noise key rotation — clients must re-authenticate"
	@$(run_as_root) systemctl stop headscale
	@$(run_as_root) rm -f /etc/headscale/noise_private.key
	@$(run_as_root) bash -c "umask 077; $(HEADSCALE_BIN) generate private-key > /etc/headscale/noise_private.key && chown headscale:headscale /etc/headscale/noise_private.key && chmod 600 /etc/headscale/noise_private.key"
	@touch "$(HEADSCALE_CHANGED_STAMP)"
	@$(run_as_root) systemctl start headscale
	@$(VLOG) "🔄 Noise private key rotated and Headscale restarted"
	@$(VLOG) "🔍 Validating Headscale service"
	@$(run_as_root) bash -c "systemctl is-active --quiet headscale && echo '✅ Headscale service is running' || (echo '✘ Headscale service not active'; exit 1)"
	@$(run_as_root) bash -c "$(HEADSCALE_BIN) version >/dev/null && echo '✅ Headscale CLI responsive' || (echo '✘ Headscale CLI failed to connect'; exit 1)"

# Deprecated backward compatibility targets
headscale-bootstrap: headscale-bin

headscale-user:
	@if ! id -u $(HEADSCALE_USER) >/dev/null 2>&1; then \
		$(VLOG) "🔧 Creating headscale user/group"; \
		groupadd --system $(HEADSCALE_GROUP) || true; \
		useradd --system --no-create-home \
			--shell /usr/sbin/nologin \
			--gid $(HEADSCALE_GROUP) \
			$(HEADSCALE_USER) || true; \
	fi

headscale-dirs: headscale-user | $(run_as_root) $(ENSURE_DIRS)
	@rc=0; \
	$(run_as_root) $(ENSURE_DIRS) \
		/var/lib/headscale headscale headscale 0750 \
		/var/run/headscale headscale headscale 0770 \
		/etc/headscale headscale headscale 0770 \
		|| rc=$$?; \
	case "$$rc" in \
		$(INSTALL_IF_CHANGED_EXIT_UNCHANGED)|$(INSTALL_IF_CHANGED_EXIT_CHANGED)) ;; \
		*) exit "$$rc" ;; \
	esac
