###############################################################################
# Open WebUI — chat UI for the LM Studio instance on the Windows host
# (10.89.12.50:1234). Served at https://llm.bardi.ch via Caddy forward-auth.
###############################################################################

export OPEN_WEBUI_CT := 226
export OPEN_WEBUI_TEMPLATE := debian-13-standard_13.6-1_amd64.tar.zst
export OPEN_WEBUI_TEMPLATE_DIR := /tank/templates/template/cache

export OPEN_WEBUI_HOSTNAME := open-webui

export OPEN_WEBUI_IPV4 := 10.89.12.26/24
export OPEN_WEBUI_GATEWAY4 := 10.89.12.1

export OPEN_WEBUI_IPV6 := fd89:7a3b:42c0::26/64
# No static gw6: the router's LAN GUA follows the ISP-delegated prefix
# (dhcp6c-state sets ${ipv6_prefix}::1 on br0); use RA instead.

export OPEN_WEBUI_CORES := 2
export OPEN_WEBUI_MEMORY_MB := 4096
export OPEN_WEBUI_SWAP_MB := 4096

export OPEN_WEBUI_STORAGE := vmdata
export OPEN_WEBUI_ONBOOT := 1

export OPEN_WEBUI_ROOTFS_GB := 16
export OPEN_WEBUI_UNPRIVILEGED := 1
export OPEN_WEBUI_FEATURES := nesting=1,keyctl=1
export OPEN_WEBUI_TAGS := web,open-webui

export OPEN_WEBUI_CONTAINER := open-webui
export OPEN_WEBUI_IMAGE := ghcr.io/open-webui/open-webui

export OPEN_WEBUI_REMOTE_DIR := /opt/open-webui
export OPEN_WEBUI_COMPOSE_FILE := $(OPEN_WEBUI_REMOTE_DIR)/docker-compose.yml
export OPEN_WEBUI_ENV_FILE := $(OPEN_WEBUI_REMOTE_DIR)/.env
export OPEN_WEBUI_DATA_DIR := /srv/open-webui/data

export OPEN_WEBUI_HTTP_PORT := 8080
# Open WebUI takes a while to start accepting connections after container
# start; service-verify retries against this URL before failing.
export OPEN_WEBUI_PROBE_URL := http://$(OPEN_WEBUI_IPV4:%/24=%):$(OPEN_WEBUI_HTTP_PORT)

export OPEN_WEBUI_DIR := open-webui

export OPEN_WEBUI_COMPOSE_TEMPLATE := $(OPEN_WEBUI_DIR)/docker-compose.yml.in
export OPEN_WEBUI_ENV_TEMPLATE := $(OPEN_WEBUI_DIR)/.env.in

export OPEN_WEBUI_COMPOSE_SHADOW := $(STAMP_DIR_USER)/open_webui_compose.shadow
export OPEN_WEBUI_ENV_SHADOW := $(STAMP_DIR_USER)/open_webui_env.shadow

export OPEN_WEBUI_RESTART_STAMP := $(STAMP_DIR_USER)/open_webui_restart.stamp

# Boot guard: docker restart=unless-stopped can start the container before
# the ULA address is assigned, failing the published ULA port bind (exit
# 128). The guard waits for the ULA on eth0, then starts via compose.
export OPEN_WEBUI_GUARD_TEMPLATE := $(REPO_ROOT)/scripts/ct-docker-ula-guard.sh.in
export OPEN_WEBUI_GUARD_UNIT := $(REPO_ROOT)/config/systemd/ct-docker-ula-guard.service
export OPEN_WEBUI_GUARD_SHADOW := $(STAMP_DIR_USER)/open_webui_ula_guard.shadow

.PHONY: open-webui-template-verify
open-webui-template-verify:
	@test -f "$(OPEN_WEBUI_TEMPLATE_DIR)/$(OPEN_WEBUI_TEMPLATE)" || { \
		echo "❌ Missing template $(OPEN_WEBUI_TEMPLATE)"; \
		exit 1; \
	}
	@[ "$(VERBOSE)" -lt "1" ] || echo "✅ Template available"

.PHONY: open-webui-ct-create
open-webui-ct-create: open-webui-template-verify | $(run_as_root)
	@[ "$(VERBOSE)" -lt "1" ] || $(VLOG) "📦 Creating Open WebUI CT $(OPEN_WEBUI_CT)..."
	@if $(run_as_root) pct config $(OPEN_WEBUI_CT) >/dev/null 2>&1; then \
		[ "$(VERBOSE)" -lt "1" ] || \
			$(VLOG) "ℹ️ CT $(OPEN_WEBUI_CT) already exists"; \
	else \
		$(run_as_root) pct create $(OPEN_WEBUI_CT) \
			$(OPEN_WEBUI_TEMPLATE_DIR)/$(OPEN_WEBUI_TEMPLATE) \
			--hostname $(OPEN_WEBUI_HOSTNAME) \
			--ostype debian \
			--unprivileged $(OPEN_WEBUI_UNPRIVILEGED) \
			--features $(OPEN_WEBUI_FEATURES) \
			--cores $(OPEN_WEBUI_CORES) \
			--memory $(OPEN_WEBUI_MEMORY_MB) \
			--swap $(OPEN_WEBUI_SWAP_MB) \
			--rootfs $(OPEN_WEBUI_STORAGE):$(OPEN_WEBUI_ROOTFS_GB) \
			--onboot $(OPEN_WEBUI_ONBOOT) \
			--tags $(OPEN_WEBUI_TAGS) \
			--net0 name=eth0,bridge=vmbr0,ip=$(OPEN_WEBUI_IPV4),gw=$(OPEN_WEBUI_GATEWAY4),ip6=$(OPEN_WEBUI_IPV6); \
		echo "✅ CT $(OPEN_WEBUI_CT) created"; \
	fi
	@[ "$(VERBOSE)" -lt "1" ] || echo "✅ CT $(OPEN_WEBUI_CT) ready"

.PHONY: open-webui-ct-verify
open-webui-ct-verify: | $(run_as_root)
	@$(VLOG) "🔍 Verifying Open WebUI CT..."
	@$(run_as_root) pct config $(OPEN_WEBUI_CT) >/dev/null 2>&1 || { \
		echo "❌ CT $(OPEN_WEBUI_CT) does not exist"; \
		$(VLOG) "💡 Fix: make open-webui-ct-create"; \
		exit 1; \
	}
	@echo "✅ CT $(OPEN_WEBUI_CT) exists"

.PHONY: open-webui-docker-install
open-webui-docker-install: open-webui-ct-verify | $(run_as_root)
	@[ "$(VERBOSE)" -lt "1" ] || echo "🐳 Installing Docker in Open WebUI CT..."
	@$(run_as_root) pct start $(OPEN_WEBUI_CT) >/dev/null 2>&1 || true
	@$(run_as_root) pct exec $(OPEN_WEBUI_CT) -- sh -eu -c '\
			if ! command -v docker >/dev/null 2>&1 || \
				! command -v docker-compose >/dev/null 2>&1 || \
				! command -v curl >/dev/null 2>&1; then \
			apt-get update; \
			apt-get install -y docker.io docker-compose curl; \
			systemctl enable docker; \
			systemctl start docker; \
		fi'
	@$(run_as_root) pct exec $(OPEN_WEBUI_CT) -- sh -eu -c '\
			install -d -m 0755 "$(OPEN_WEBUI_REMOTE_DIR)" "$(OPEN_WEBUI_DATA_DIR)"'
	@[ "$(VERBOSE)" -lt "1" ] || echo "✅ Docker available"

.PHONY: deploy-open-webui-config
deploy-open-webui-config: open-webui-docker-install ensure-state-dirs secrets-ready | $(run_as_root)
	@$(call require_file,$(OPEN_WEBUI_COMPOSE_TEMPLATE))
	@$(call require_file,$(OPEN_WEBUI_ENV_TEMPLATE))

	@tmp_compose="$$(mktemp)"; \
	tmp_env="$$(mktemp)"; \
	trap 'rm -f "$$tmp_compose" "$$tmp_env"' EXIT; \
	\
	LM_STUDIO_API_TOKEN_PLAIN="$$($(call SECRET,LM_STUDIO_API_TOKEN))"; \
	[ -n "$$LM_STUDIO_API_TOKEN_PLAIN" ] || { \
		echo "❌ LM_STUDIO_API_TOKEN missing or empty in SOPS"; \
		exit 1; \
	}; \
	\
	OPEN_WEBUI_SECRET_KEY_PLAIN="$$($(call SECRET,open_webui_secret_key))"; \
	[ -n "$$OPEN_WEBUI_SECRET_KEY_PLAIN" ] || { \
		echo "❌ open_webui_secret_key missing or empty in SOPS"; \
		$(VLOG) "💡 Fix: make secrets-edit (e.g. openssl rand -hex 32)"; \
		exit 1; \
	}; \
	\
	cp "$(OPEN_WEBUI_COMPOSE_TEMPLATE)" "$$tmp_compose"; \
	\
	sed "s|@LM_STUDIO_API_TOKEN@|$$LM_STUDIO_API_TOKEN_PLAIN|g; s|@OPEN_WEBUI_SECRET_KEY@|$$OPEN_WEBUI_SECRET_KEY_PLAIN|g" \
		< "$(OPEN_WEBUI_ENV_TEMPLATE)" \
		> "$$tmp_env"; \
	\
	changed=0; \
	\
	if ! cmp -s "$$tmp_compose" "$(OPEN_WEBUI_COMPOSE_SHADOW)" 2>/dev/null; then \
		[ "$(VERBOSE)" -lt "1" ] || $(VLOG) "🔄 docker-compose.yml changed"; \
		changed=1; \
	fi; \
	\
	if ! cmp -s "$$tmp_env" "$(OPEN_WEBUI_ENV_SHADOW)" 2>/dev/null; then \
		[ "$(VERBOSE)" -lt "1" ] || $(VLOG) "🔄 .env changed"; \
		changed=1; \
	fi; \
	\
	if [ $$changed -eq 1 ]; then \
		[ "$(VERBOSE)" -lt "1" ] || $(VLOG) "🔄 Open WebUI configuration changed"; \
		\
		$(run_as_root) pct push $(OPEN_WEBUI_CT) \
			"$$tmp_compose" \
			"$(OPEN_WEBUI_REMOTE_DIR)/.docker-compose.yml.new"; \
		\
		$(run_as_root) pct push $(OPEN_WEBUI_CT) \
			"$$tmp_env" \
			"$(OPEN_WEBUI_REMOTE_DIR)/.env.new"; \
		\
		$(run_as_root) pct exec $(OPEN_WEBUI_CT) -- sh -eu -c '\
			cd "$(OPEN_WEBUI_REMOTE_DIR)" && \
			mv .docker-compose.yml.new docker-compose.yml && \
			mv .env.new .env'; \
		\
		cp "$$tmp_compose" "$(OPEN_WEBUI_COMPOSE_SHADOW).new"; \
		cp "$$tmp_env" "$(OPEN_WEBUI_ENV_SHADOW).new"; \
		mv "$(OPEN_WEBUI_COMPOSE_SHADOW).new" "$(OPEN_WEBUI_COMPOSE_SHADOW)"; \
		mv "$(OPEN_WEBUI_ENV_SHADOW).new" "$(OPEN_WEBUI_ENV_SHADOW)"; \
		\
		touch "$(OPEN_WEBUI_RESTART_STAMP)"; \
	fi

.PHONY: configure-open-webui-ct
configure-open-webui-ct: | $(run_as_root)
	@if ! $(run_as_root) pct config $(OPEN_WEBUI_CT) | grep -q '^onboot: 1$$'; then \
		[ "$(VERBOSE)" -lt "1" ] || \
			$(VLOG) "🔧 Enabling Open WebUI LXC auto-start..."; \
		$(run_as_root) pct set $(OPEN_WEBUI_CT) --onboot 1; \
	fi

# Install the ULA boot guard (script + oneshot unit) into the CT. The
# rendered script is compared against a host-side shadow; the unit is
# installed only when the rendered script changed, then enabled.
.PHONY: open-webui-ula-guard-install
open-webui-ula-guard-install: ensure-state-dirs | $(run_as_root)
	@$(call require_file,$(OPEN_WEBUI_GUARD_TEMPLATE))
	@$(call require_file,$(OPEN_WEBUI_GUARD_UNIT))
	@tmp_guard="$$(mktemp)"; \
	trap 'rm -f "$$tmp_guard"' EXIT; \
	sed -e 's|@CT_ULA_ADDR@|$(OPEN_WEBUI_IPV6:%/64=%)|' \
	    -e 's|@CT_CONTAINER@|$(OPEN_WEBUI_CONTAINER)|' \
	    -e 's|@CT_COMPOSE_DIR@|$(OPEN_WEBUI_REMOTE_DIR)|' \
	    -e 's|@CT_COMPOSE_CMD@|docker compose|' \
	    "$(OPEN_WEBUI_GUARD_TEMPLATE)" > "$$tmp_guard"; \
	if cmp -s "$$tmp_guard" "$(OPEN_WEBUI_GUARD_SHADOW)" 2>/dev/null; then \
		[ "$(VERBOSE)" -lt "1" ] || $(VLOG) "🟢 Open WebUI ULA guard already up-to-date"; \
	else \
		$(VLOG) "🔄 Installing Open WebUI ULA guard into CT $(OPEN_WEBUI_CT)"; \
		$(run_as_root) pct push $(OPEN_WEBUI_CT) "$$tmp_guard" /usr/local/bin/ct-docker-ula-guard.sh.new; \
		$(run_as_root) pct push $(OPEN_WEBUI_CT) "$(OPEN_WEBUI_GUARD_UNIT)" /etc/systemd/system/ct-docker-ula-guard.service.new; \
		$(run_as_root) pct exec $(OPEN_WEBUI_CT) -- sh -eu -c '\
			mv /usr/local/bin/ct-docker-ula-guard.sh.new /usr/local/bin/ct-docker-ula-guard.sh && \
			chmod 0755 /usr/local/bin/ct-docker-ula-guard.sh && \
			mv /etc/systemd/system/ct-docker-ula-guard.service.new /etc/systemd/system/ct-docker-ula-guard.service && \
			systemctl daemon-reload && \
			systemctl enable ct-docker-ula-guard.service'; \
		cp "$$tmp_guard" "$(OPEN_WEBUI_GUARD_SHADOW).new"; \
		mv "$(OPEN_WEBUI_GUARD_SHADOW).new" "$(OPEN_WEBUI_GUARD_SHADOW)"; \
	fi

.PHONY: open-webui-deploy
open-webui-deploy: configure-open-webui-ct deploy-open-webui-config open-webui-ula-guard-install | $(run_as_root)
	@if [ -f "$(OPEN_WEBUI_RESTART_STAMP)" ]; then \
		$(VLOG) "🚀 Applying Open WebUI stack..."; \
		if $(run_as_root) pct exec $(OPEN_WEBUI_CT) -- sh -eu -c '\
			cd "$(OPEN_WEBUI_REMOTE_DIR)" && \
			docker compose up -d'; then \
			rm -f "$(OPEN_WEBUI_RESTART_STAMP)"; \
		else \
			echo "❌ Open WebUI stack apply failed; keeping restart stamp"; \
			exit 1; \
		fi; \
	else \
		[ "$(VERBOSE)" -lt "1" ] || $(VLOG) "🟢 Open WebUI already up-to-date"; \
	fi

.PHONY: open-webui-service-verify
open-webui-service-verify: open-webui-deploy | $(run_as_root)
	@[ "$(VERBOSE)" -lt "1" ] || \
		$(VLOG) "🔍 Verifying Open WebUI service..."

	@$(run_as_root) pct exec $(OPEN_WEBUI_CT) -- sh -eu -c '\
		command -v docker >/dev/null 2>&1 || { \
			echo "❌ Docker not installed"; \
			exit 1; \
		}; \
		command -v docker-compose >/dev/null 2>&1 || { \
			echo "❌ docker-compose not installed"; \
			exit 1; \
		}; \
		systemctl is-active --quiet docker || { \
			echo "❌ Docker daemon not running"; \
			exit 1; \
		}; \
		test -f "$(OPEN_WEBUI_COMPOSE_FILE)" || { \
			echo "❌ Missing $(OPEN_WEBUI_COMPOSE_FILE)"; \
			exit 1; \
		}; \
		docker inspect \
			--format "{{.State.Running}}" \
			$(OPEN_WEBUI_CONTAINER) | \
		grep -qx true || { \
			echo "❌ Open WebUI container not running"; \
			exit 1; \
		}'

	@probe="$(OPEN_WEBUI_PROBE_URL)"; \
	ok=0; \
	for i in 1 2 3 4 5 6; do \
		if curl -fsSI "$$probe" >/dev/null 2>&1; then \
			ok=1; \
			break; \
		fi; \
		[ "$$i" -eq 6 ] || sleep 10; \
	done; \
	[ "$$ok" -eq 1 ] || { \
		echo "❌ Open WebUI HTTP endpoint unavailable after retries: $$probe"; \
		exit 1; \
	}

	@[ "$(VERBOSE)" -lt "1" ] || \
		echo "✅ Open WebUI service verified"

.PHONY: open-webui-verify
open-webui-verify: open-webui-service-verify | $(run_as_root)
	@if $(run_as_root) pct config $(OPEN_WEBUI_CT) | grep -q '^onboot: 1$$'; then \
		echo "✅ Open WebUI auto-start enabled"; \
	else \
		echo "❌ Open WebUI auto-start disabled"; \
		$(VLOG) "💡 Fix: make open-webui-deploy"; \
		exit 1; \
	fi

.PHONY: open-webui-status
open-webui-status: | $(run_as_root)
	@$(run_as_root) pct exec $(OPEN_WEBUI_CT) -- docker ps

.PHONY: open-webui-upgrade
open-webui-upgrade: | $(run_as_root)
	@$(VLOG) "📦 Upgrading Open WebUI..."
	@$(run_as_root) pct exec $(OPEN_WEBUI_CT) -- sh -c '\
		cd "$(OPEN_WEBUI_REMOTE_DIR)" && \
		docker compose pull && \
		docker compose up -d \
	'

.PHONY: open-webui-logs
open-webui-logs: | $(run_as_root)
	@$(run_as_root) pct exec $(OPEN_WEBUI_CT) -- sh -c '\
		cd "$(OPEN_WEBUI_REMOTE_DIR)" && \
		docker compose logs --tail=50 $(OPEN_WEBUI_CONTAINER) \
	'

.PHONY: open-webui-follow
open-webui-follow: | $(run_as_root)
	@$(run_as_root) pct exec $(OPEN_WEBUI_CT) -- sh -c '\
		cd "$(OPEN_WEBUI_REMOTE_DIR)" && \
		docker compose logs -f $(OPEN_WEBUI_CONTAINER) \
	'
