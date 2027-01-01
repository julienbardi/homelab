# mk/40_code-server.mk
# --------------------------------------------------------------------

VSCODE_SERVER_USER_DIR := $(HOME)/.vscode-server
VSCODE_SERVER_ROOT_DIR := /root/.vscode-server

.PHONY: \
	code-server-install \
	code-server-enable \
	code-server-ensure-running \
	code-server-verify \
	code-server

# Loopback only: Caddy (config/caddy/Caddyfile, code.bardi.ch) is the
# sole entry point and enforces authentik forward-auth + HTTPS. Binding
# 0.0.0.0 with `auth: none` exposed an unauthenticated editor on the LAN.
CODE_SERVER_BIND_ADDR := 127.0.0.1
CODE_SERVER_PORT := 18080

CODE_SERVER_CONFIG_DST := $(HOME)/.config/code-server/config.yaml

CODE_SERVER_SYSTEMD_DIR = $(SYSTEMD_DIR)/code-server@.service.d
CODE_SERVER_SYSTEMD_OVERRIDE = $(CODE_SERVER_SYSTEMD_DIR)/override.conf

# Detect installed version (semantic only)
CODE_SERVER_INSTALLED_VERSION = $(shell code-server --version 2>/dev/null | head -n1 | awk '{print $$1}')

# Fetch latest version from GitHub API (= for deferred expansion)
CODE_SERVER_LATEST_VERSION = $(shell curl -fsSL https://api.github.com/repos/coder/code-server/releases/latest | grep '"tag_name"' | sed -E 's/.*"v?([^"]+)".*/\1/')

# Helper: compare versions
code-server-version-check:
	@echo "Installed: $(CODE_SERVER_INSTALLED_VERSION)"
	@echo "Latest:    $(CODE_SERVER_LATEST_VERSION)"
	@if [ "$(CODE_SERVER_INSTALLED_VERSION)" = "$(CODE_SERVER_LATEST_VERSION)" ]; then \
		$(VLOG) "📝 code-server is up to date"; \
	else \
		$(VLOG) "⬆️ Update available: $(CODE_SERVER_INSTALLED_VERSION) -> $(CODE_SERVER_LATEST_VERSION)"; \
	fi

$(CODE_SERVER_CONFIG_DST): |  $(run_as_root) $(INSTALL_FILE_IF_CHANGED)
	@$(VLOG) "📋 Rendering code-server config"

	@install -d -m 0700 "$(dir $(CODE_SERVER_CONFIG_DST))"

	# auth: none is safe ONLY because bind-addr is loopback and Caddy
	# forward-auth (authentik) gates code.bardi.ch. Never widen bind-addr.
	@tmp="$$(mktemp)"; \
	printf '%s\n' \
		"bind-addr: $(CODE_SERVER_BIND_ADDR):$(CODE_SERVER_PORT)" \
		"auth: none" \
		"cert: false" \
	> "$$tmp"; \
	$(call install_file,$$tmp,$(CODE_SERVER_CONFIG_DST),$(USER_UID),$(USER_GID),0600); \
	rm -f "$$tmp"

$(CODE_SERVER_SYSTEMD_OVERRIDE): $(CODE_SERVER_CONFIG_DST) | $(run_as_root) $(INSTALL_FILE_IF_CHANGED)
	@$(VLOG) "🛠️ Ensuring systemd override for code-server" || true
	@tmp_override="$$(mktemp)"; \
	printf '%s\n' \
		'[Service]' \
		'ExecStart=' \
		'ExecStart=/usr/bin/code-server --config $(CODE_SERVER_CONFIG_DST)' > "$$tmp_override"; \
	$(run_as_root) install -d -m 0755 "$(CODE_SERVER_SYSTEMD_DIR)" && $(run_as_root) install -m 644 "$$tmp_override" "$(CODE_SERVER_SYSTEMD_OVERRIDE).new"; \
	rm -f "$$tmp_override"

	@$(run_as_root) sh -eu -c '\
	rc=0; \
	$(INSTALL_FILE_IF_CHANGED) \
	"" "" "$(CODE_SERVER_SYSTEMD_OVERRIDE).new" \
	"" "" "$(CODE_SERVER_SYSTEMD_OVERRIDE)" \
	root root 644 \
	|| rc=$$?; \
	rm -f "$(CODE_SERVER_SYSTEMD_OVERRIDE).new"; \
	if [ $$rc -eq $(INSTALL_IF_CHANGED_EXIT_UNCHANGED) ]; then \
		$(VLOG) "📝 systemd override unchanged" || true; \
	elif [ $$rc -eq $(INSTALL_IF_CHANGED_EXIT_CHANGED) ]; then \
		echo "🛠️ Updating systemd override"; \
		systemctl daemon-reload; \
	else \
		echo "❌ IFC error (code $$rc)" >&2; \
		exit $$rc; \
	fi'

code-server-install:
	@if command -v code-server >/dev/null 2>&1; then \
		$(VLOG) "🟢 code-server already installed"; \
	else \
		$(VLOG) "📦 Installing code-server"; \
		curl -fsSL https://code-server.dev/install.sh | sh; \
	fi

code-server-update: | $(run_as_root)
	@if [ "$(CODE_SERVER_INSTALLED_VERSION)" = "$(CODE_SERVER_LATEST_VERSION)" ]; then \
		$(VLOG) "📝 code-server already at latest version ($(CODE_SERVER_INSTALLED_VERSION))"; \
	else \
		$(VLOG) "⬆️ Updating code-server to $(CODE_SERVER_LATEST_VERSION)"; \
		curl -fsSL https://code-server.dev/install.sh | sh; \
		$(VLOG) "🔄 Restarting code-server service"; \
		$(run_as_root) sh -c 'systemctl daemon-reload && systemctl restart code-server@$(USER)'; \
		$(VLOG) "📝 Update complete"; \
	fi

code-server-ensure-running: code-server-enable | $(run_as_root)
	@# Fast-path: an active service already answering on the loopback
	# bind is converged — do NOT restart it. The config/systemd
	# override file targets above re-render only on drift (IFC), so a
	# restart is only owed when the service is down or not answering.
	# (Previously this target restarted unconditionally on every run.)
	@ok=0; \
	if $(run_as_root) systemctl is-active --quiet code-server@$(USER) && \
		curl -fsS -m 5 -o /dev/null "http://$(CODE_SERVER_BIND_ADDR):$(CODE_SERVER_PORT)/" 2>/dev/null; then \
		ok=1; \
	fi; \
	if [ "$$ok" -eq 1 ]; then \
		$(VLOG) "⏩ code-server already active and answering on $(CODE_SERVER_BIND_ADDR):$(CODE_SERVER_PORT)"; \
	else \
		$(VLOG) "🔄 Starting or restarting code-server"; \
		$(run_as_root) systemctl restart code-server@$(USER) || \
			$(run_as_root) systemctl start code-server@$(USER); \
		ok=0; \
		for i in 1 2 3 4 5 6; do \
			if curl -fsS -m 5 -o /dev/null "http://$(CODE_SERVER_BIND_ADDR):$(CODE_SERVER_PORT)/" 2>/dev/null; then \
				ok=1; break; \
			fi; \
			sleep 2; \
		done; \
		[ "$$ok" -eq 1 ] || { \
			echo "❌ code-server failed to answer on $(CODE_SERVER_BIND_ADDR):$(CODE_SERVER_PORT)"; \
			exit 1; \
		}; \
	fi; \
	echo "✅ code-server active"

# Read-only verify of the full code.bardi.ch chain as Caddy sees it:
# loopback upstream answering, authentik (forward-auth) answering, and
# Caddy returning a redirect to auth (or 200) — never 502 — for the
# host. Healing lives in the converge path
# (code-server-ensure-running, run as a prerequisite), never here:
# verification targets must be side-effect free (contracts.md,
# scripts/check-read-only.py). Wired into service-phase in mk/graph.mk.
code-server-verify: code-server authentik-code-server nas-caddy
	@$(VLOG) "🔍 Verifying code.bardi.ch upstream chain"; \
	curl -fsS -m 5 -o /dev/null "http://$(CODE_SERVER_BIND_ADDR):$(CODE_SERVER_PORT)/" 2>/dev/null || { \
		echo "❌ code-server upstream $(CODE_SERVER_BIND_ADDR):$(CODE_SERVER_PORT) not answering (converge path should have healed it)"; exit 1; }; \
	ac=$$(curl -sS -m 5 -o /dev/null -w '%{http_code}' http://127.0.0.1:19000/ 2>/dev/null || true); \
	case "$$ac" in 2*|3*) ;; *) echo "❌ authentik not answering on 127.0.0.1:19000 (HTTP $$ac)"; exit 1;; esac; \
	cc=$$(curl -skS -m 5 -o /dev/null -w '%{http_code}' -H 'Host: code.bardi.ch' https://$(LAN_NAS)/ 2>/dev/null || true); \
	case "$$cc" in 200|302|303|307|308) ;; *) echo "❌ Caddy returned HTTP $$cc for code.bardi.ch (expected auth redirect or 200, not 502)"; exit 1;; esac; \
	echo "✅ code.bardi.ch chain verified (code-server :$(CODE_SERVER_PORT), authentik :19000, Caddy HTTP $$cc)"

code-server-enable: $(CODE_SERVER_CONFIG_DST) $(CODE_SERVER_SYSTEMD_OVERRIDE) | $(run_as_root)
	@if $(run_as_root) systemctl is-enabled --quiet code-server@$(USER) 2>/dev/null; then \
		$(VLOG) "🟢 code-server already enabled"; \
	else \
		$(VLOG) "🔧 Enabling code-server for user $(USER)"; \
		$(run_as_root) systemctl enable --now code-server@$(USER); \
	fi

code-server: \
	code-server-install \
	$(CODE_SERVER_SYSTEMD_OVERRIDE) \
	code-server-enable \
	code-server-ensure-running


.PHONY: vscode-server-usage

vscode-server-usage: | $(run_as_root)
	@echo "👤 User VS Code Server:"
	@du -sh "$(VSCODE_SERVER_USER_DIR)" 2>/dev/null || true
	@echo
	@echo "👑 Root VS Code Server:"
	@if [ -d "$(VSCODE_SERVER_ROOT_DIR)" ]; then \
		$(run_as_root) du -sh "$(VSCODE_SERVER_ROOT_DIR)"; \
	else \
		echo "not present"; \
	fi


.PHONY: vscode-server-list

vscode-server-list: | $(run_as_root)
	@echo "👤 User VS Code Server versions:"
	@ls -1dt "$(VSCODE_SERVER_USER_DIR)"/cli/servers/Stable-* 2>/dev/null || true
	@echo
	@echo "👑 Root VS Code Server versions:"
	@if [ -d "$(VSCODE_SERVER_ROOT_DIR)/cli/servers" ]; then \
		$(run_as_root) ls -1dt "$(VSCODE_SERVER_ROOT_DIR)"/cli/servers/Stable-*; \
	else \
		echo "none"; \
	fi


.PHONY: vscode-server-prune

vscode-server-prune: | $(run_as_root)
	@sh -eu -c '\
	[ -d "$(VSCODE_SERVER_USER_DIR)/cli/servers" ] || exit 0; \
	ls -1dt "$(VSCODE_SERVER_USER_DIR)"/cli/servers/Stable-* 2>/dev/null | \
	tail -n +3 | xargs -r rm -rf'
	@$(run_as_root) sh -eu -c '\
	[ -d "$(VSCODE_SERVER_ROOT_DIR)/cli/servers" ] || exit 0; \
	ls -1dt "$(VSCODE_SERVER_ROOT_DIR)"/cli/servers/Stable-* 2>/dev/null | \
	tail -n +3 | xargs -r rm -rf'
	@if [ "$(VERBOSE)" -ge 1 ]; then \
		echo " Pruning old VS Code Server versions (keep newest 2)"; \
		echo; \
		echo "👤 User VS Code Server:"; \
		du -sh "$(VSCODE_SERVER_USER_DIR)" 2>/dev/null || true; \
		echo; \
		echo "👑 Root VS Code Server:"; \
		if [ -d "$(VSCODE_SERVER_ROOT_DIR)" ]; then \
			$(run_as_root) du -sh "$(VSCODE_SERVER_ROOT_DIR)"; \
		else \
			echo "not present"; \
		fi; \
	fi

# --------------------------------------------------------------------
# code-server language model configuration
# --------------------------------------------------------------------

CODE_SERVER_MODELS_SRC := $(REPO_ROOT)/tools/lmstudio/config.json
CODE_SERVER_MODELS_DST := $(HOME)/.local/share/code-server/User/chatLanguageModels.json
CODE_SERVER_MODELS_SCRIPT := $(REPO_ROOT)/scripts/code-server-models.py

.PHONY: \
	code-server-models-check \
	code-server-models

code-server-models-check:
	@python3 "$(CODE_SERVER_MODELS_SCRIPT)" \
		--source "$(CODE_SERVER_MODELS_SRC)" \
		--destination "$(CODE_SERVER_MODELS_DST)" \
		--check

code-server-models:
	@python3 "$(CODE_SERVER_MODELS_SCRIPT)" \
		--source "$(CODE_SERVER_MODELS_SRC)" \
		--destination "$(CODE_SERVER_MODELS_DST)" \
		--apply
