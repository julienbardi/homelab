# ============================================================================
# mk/85_immich.mk
# ============================================================================

export IMMICH_CT := 225
export IMMICH_TEMPLATE := debian-13-standard_13.6-1_amd64.tar.zst
export IMMICH_TEMPLATE_DIR := /tank/templates/template/cache

export IMMICH_HOSTNAME := immich

export IMMICH_IPV4 := 10.89.12.25/24
export IMMICH_GATEWAY4 := 10.89.12.1

export IMMICH_IPV6 := fd89:7a3b:42c0::25/64
# No static gw6: the router's LAN GUA follows the ISP-delegated prefix
# (dhcp6c-state sets ${ipv6_prefix}::1 on br0); use RA instead.

export IMMICH_HWADDR := BC:24:11:FD:19:47

export IMMICH_NAMESERVER := 10.89.12.1 fd89:7a3b:42c0::1
export IMMICH_SEARCHDOMAIN := lan.bardi.ch

export IMMICH_CORES := 5
export IMMICH_MEMORY_MB := 8192
export IMMICH_SWAP_MB := 8192

export IMMICH_STORAGE := vmdata
export IMMICH_ONBOOT := 1

export IMMICH_ROOTFS_GB := 2048
export IMMICH_UNPRIVILEGED := 1
# Live CT 225 uses nesting only (no keyctl); mirror the live config.
export IMMICH_FEATURES := nesting=1
export IMMICH_TAGS := media,immich

export IMMICH_MP_JAM := /tank/share/Backup/JAM
export IMMICH_MP0 := $(IMMICH_MP_JAM),mp=/mnt/JAM,ro=1

export IMMICH_RENDER_DEVICE := /dev/dri/renderD128
export IMMICH_DRI_DIR := /dev/dri

export IMMICH_LXC_CONF := /etc/pve/lxc/$(IMMICH_CT).conf

IMMICH_DIR := $(REPO_ROOT)/immich

IMMICH_COMPOSE_TEMPLATE := $(IMMICH_DIR)/docker-compose.yml.in
IMMICH_ENV_TEMPLATE := $(IMMICH_DIR)/.env.in

IMMICH_REMOTE_DIR := /opt/immich

IMMICH_COMPOSE_FILE := $(IMMICH_REMOTE_DIR)/docker-compose.yml
IMMICH_ENV_FILE := $(IMMICH_REMOTE_DIR)/.env

IMMICH_COMPOSE_SHADOW := $(STAMP_DIR_USER)/immich_compose.shadow
IMMICH_ENV_SHADOW := $(STAMP_DIR_USER)/immich_env.shadow

IMMICH_RESTART_STAMP := $(STAMP_DIR_USER)/immich_restart.stamp

.PHONY: immich-template-verify
immich-template-verify:
	@test -f "$(IMMICH_TEMPLATE_DIR)/$(IMMICH_TEMPLATE)" || { \
		echo "❌ Missing template $(IMMICH_TEMPLATE)"; \
		exit 1; \
	}
	@$(VLOG) "✅ Template available"

.PHONY: immich-ct-create
immich-ct-create: immich-template-verify | $(run_as_root)
	@$(VLOG) "📦 Creating Immich CT $(IMMICH_CT)..."
	@if $(run_as_root) pct config $(IMMICH_CT) >/dev/null 2>&1; then \
		$(VLOG) "ℹ️ CT $(IMMICH_CT) already exists"; \
	else \
		$(run_as_root) pct create $(IMMICH_CT) \
			$(IMMICH_TEMPLATE_DIR)/$(IMMICH_TEMPLATE) \
			--hostname $(IMMICH_HOSTNAME) \
			--ostype debian \
			--unprivileged $(IMMICH_UNPRIVILEGED) \
			--features $(IMMICH_FEATURES) \
			--cores $(IMMICH_CORES) \
			--memory $(IMMICH_MEMORY_MB) \
			--swap $(IMMICH_SWAP_MB) \
			--rootfs $(IMMICH_STORAGE):$(IMMICH_ROOTFS_GB) \
			--onboot $(IMMICH_ONBOOT) \
			--tags $(IMMICH_TAGS) \
			--net0 name=eth0,bridge=vmbr0,hwaddr=$(IMMICH_HWADDR),ip=$(IMMICH_IPV4),gw=$(IMMICH_GATEWAY4),ip6=$(IMMICH_IPV6); \
		echo "✅ CT $(IMMICH_CT) created"; \
	fi
	@if ! $(run_as_root) pct config $(IMMICH_CT) | grep -q '^nameserver: $(IMMICH_NAMESERVER)$$'; then \
		$(run_as_root) pct set $(IMMICH_CT) --nameserver "$(IMMICH_NAMESERVER)"; \
	fi
	@if ! $(run_as_root) pct config $(IMMICH_CT) | grep -q '^searchdomain: $(IMMICH_SEARCHDOMAIN)$$'; then \
		$(run_as_root) pct set $(IMMICH_CT) --searchdomain "$(IMMICH_SEARCHDOMAIN)"; \
	fi
	@$(VLOG) "✅ CT $(IMMICH_CT) ready"

.PHONY: immich-ct-verify
immich-ct-verify: | $(run_as_root)
	@$(VLOG) "🔍 Verifying Immich CT..."
	@$(run_as_root) pct config $(IMMICH_CT) >/dev/null 2>&1 || { \
		echo "❌ CT $(IMMICH_CT) does not exist"; \
		$(VLOG) "💡 Fix: make immich-ct-create"; \
		exit 1; \
	}
	@$(VLOG) "✅ CT $(IMMICH_CT) exists"

.PHONY: immich-mounts-configure
immich-mounts-configure: immich-ct-verify | $(run_as_root)
	@$(VLOG) "📎 Configuring Immich mounts..."
	@cfg="$$($(run_as_root) pct config $(IMMICH_CT))"; \
	echo "$$cfg" | grep -Fqx "mp0: $(IMMICH_MP0)" || \
		$(run_as_root) pct set $(IMMICH_CT) -mp0 "$(IMMICH_MP0)"
	@$(VLOG) "✅ Immich mounts configured"

.PHONY: immich-docker-install
immich-docker-install: immich-ct-verify | $(run_as_root)
	@$(VLOG) "🐳 Installing Docker in Immich CT..."
	@$(run_as_root) pct start $(IMMICH_CT) >/dev/null 2>&1 || true
	@$(run_as_root) pct exec $(IMMICH_CT) -- sh -eu -c '\
			if ! command -v docker >/dev/null 2>&1; then \
			apt-get update; \
			apt-get install -y docker.io curl; \
			systemctl enable docker; \
			systemctl start docker; \
		fi; \
		if ! command -v curl >/dev/null 2>&1; then \
			apt-get update; \
			apt-get install -y curl; \
		fi'
	@$(run_as_root) pct exec $(IMMICH_CT) -- sh -eu -c '\
			install -d -m 0755 "$(IMMICH_REMOTE_DIR)"'
	@$(VLOG) "✅ Docker available"

.PHONY: deploy-immich-config

deploy-immich-config: immich-docker-install ensure-state-dirs secrets-ready | $(run_as_root)
	@$(call require_file,$(IMMICH_COMPOSE_TEMPLATE))
	@$(call require_file,$(IMMICH_ENV_TEMPLATE))

	@tmp_compose="$$(mktemp)"; \
	tmp_env="$$(mktemp)"; \
	trap 'rm -f "$$tmp_compose" "$$tmp_env"' EXIT; \
	\
	RENDER_GID="$$(getent group render | cut -d: -f3 || true)"; \
	[ -n "$$RENDER_GID" ] || { \
		echo "❌ Failed to resolve render group GID"; \
		exit 1; \
	}; \
	\
	IMMICH_DB_PASSWORD_PLAIN="$$($(call SECRET,immich_db_password))"; \
	[ -n "$$IMMICH_DB_PASSWORD_PLAIN" ] || { \
		echo "❌ immich_db_password missing or empty in SOPS"; \
		exit 1; \
	}; \
	\
	sed "s|@RENDER_GID@|$$RENDER_GID|g" \
		< "$(IMMICH_COMPOSE_TEMPLATE)" \
		> "$$tmp_compose"; \
	\
	sed "s|@IMMICH_DB_PASSWORD@|$$IMMICH_DB_PASSWORD_PLAIN|g" \
		< "$(IMMICH_ENV_TEMPLATE)" \
		> "$$tmp_env"; \
	\
	changed=0; \
	\
	if ! cmp -s "$$tmp_compose" "$(IMMICH_COMPOSE_SHADOW)" 2>/dev/null; then \
		$(VLOG) "🔄 docker-compose.yml changed"; \
		changed=1; \
	fi; \
	\
	if ! cmp -s "$$tmp_env" "$(IMMICH_ENV_SHADOW)" 2>/dev/null; then \
		$(VLOG) "🔄 .env changed"; \
		changed=1; \
	fi; \
	\
	if [ $$changed -eq 1 ]; then \
		$(VLOG) "🔄 Immich configuration changed"; \
		\
		$(run_as_root) pct exec $(IMMICH_CT) -- \
			install -d -m 0755 "$(IMMICH_REMOTE_DIR)"; \
		\
		$(run_as_root) pct push $(IMMICH_CT) \
			"$$tmp_compose" \
			"$(IMMICH_REMOTE_DIR)/.docker-compose.yml.new"; \
		\
		$(run_as_root) pct push $(IMMICH_CT) \
			"$$tmp_env" \
			"$(IMMICH_REMOTE_DIR)/.env.new"; \
		\
		$(run_as_root) pct exec $(IMMICH_CT) -- sh -eu -c '\
			cd "$(IMMICH_REMOTE_DIR)" && \
			mv .docker-compose.yml.new docker-compose.yml && \
			mv .env.new .env'; \
		\
		cp "$$tmp_compose" "$(IMMICH_COMPOSE_SHADOW).new"; \
		cp "$$tmp_env" "$(IMMICH_ENV_SHADOW).new"; \
		mv "$(IMMICH_COMPOSE_SHADOW).new" "$(IMMICH_COMPOSE_SHADOW)"; \
		mv "$(IMMICH_ENV_SHADOW).new" "$(IMMICH_ENV_SHADOW)"; \
		\
		touch "$(IMMICH_RESTART_STAMP)"; \
	fi

.PHONY: configure-immich-ct

configure-immich-ct: | $(run_as_root)
	@if ! $(run_as_root) pct config $(IMMICH_CT) | grep -q '^onboot: 1$$'; then \
		$(VLOG) "🔧 Enabling Immich LXC auto-start..."; \
		$(run_as_root) pct set $(IMMICH_CT) --onboot 1; \
	fi

.PHONY: immich-deploy

immich-deploy: configure-immich-ct immich-mounts-configure deploy-immich-config | $(run_as_root)
	@if [ -f "$(IMMICH_RESTART_STAMP)" ]; then \
		$(VLOG) "🚀 Applying Immich stack..."; \
		if $(run_as_root) pct exec $(IMMICH_CT) -- sh -eu -c '\
			cd "$(IMMICH_REMOTE_DIR)" && \
			docker compose up -d'; then \
			rm -f "$(IMMICH_RESTART_STAMP)"; \
		else \
			echo "❌ Immich stack apply failed; keeping restart stamp"; \
			exit 1; \
		fi; \
	else \
		$(VLOG) "🟢 Immich already up-to-date"; \
	fi

.PHONY: immich-verify

immich-verify: | $(run_as_root)
	@if $(run_as_root) pct config $(IMMICH_CT) | grep -q '^onboot: 1$$'; then \
		$(VLOG) "✅ Immich auto-start enabled"; \
	else \
		echo "❌ Immich auto-start disabled"; \
		$(VLOG) "💡 Fix: make immich-deploy"; \
		exit 1; \
	fi

.PHONY: immich-status
immich-status: | $(run_as_root)
	@$(run_as_root) pct exec $(IMMICH_CT) -- docker ps

.PHONY: immich-upgrade
immich-upgrade: | $(run_as_root)
	@$(VLOG) "📦 Upgrading Immich..."
	@$(run_as_root) pct exec $(IMMICH_CT) -- sh -c '\
		cd "$(IMMICH_REMOTE_DIR)" && \
		docker compose pull && \
		docker compose up -d \
	'

.PHONY: immich-logs
immich-logs: | $(run_as_root)
	@$(run_as_root) pct exec $(IMMICH_CT) -- sh -c '\
		cd "$(IMMICH_REMOTE_DIR)" && \
		docker compose logs --tail=50 immich-server \
	'

.PHONY: immich-follow
immich-follow: | $(run_as_root)
	@$(run_as_root) pct exec $(IMMICH_CT) -- sh -c '\
		cd "$(IMMICH_REMOTE_DIR)" && \
		docker compose logs -f immich-server \
	'

.PHONY: immich-gpu-verify

.PHONY: immich-rotate-db-password

# Rotate the Immich Postgres password:
# 1. Renders the NEW password from SOPS (authoritative source)
# 2. Reads the CURRENT password from the live CT .env (pre-rotation)
# 3. Verifies current cred still connects, then ALTER USER to the new one
# 4. Convergence is NOT triggered here (recursive make is forbidden):
#    run `make immich-rotate-db-password immich-deploy` so the rotate
#    recipe finishes before immich-deploy re-renders .env from SOPS.
# Old password stops working at step 3 commit; rollback = ALTER back.
immich-rotate-db-password: secrets-ready | $(run_as_root)
	@$(VLOG) "🔄 Rotating Immich DB password from SOPS…"
	@$(run_as_root) pct exec $(IMMICH_CT) -- sh -eu -c '\
		CURRENT=$$(grep "^DB_PASSWORD=" $(IMMICH_REMOTE_DIR)/.env | cut -d= -f2-); \
		[ -n "$$CURRENT" ] || { echo "❌ No current DB_PASSWORD in $(IMMICH_REMOTE_DIR)/.env"; exit 1; }; \
		PGPASSWORD="$$CURRENT" docker exec -e PGPASSWORD="$$CURRENT" \
			immich_postgres psql -U postgres -c "SELECT 1" >/dev/null || \
		{ echo "❌ Current password no longer connects — aborting rotation"; exit 1; }; \
		echo "🔓 Verified current credential connects"; \
	'
	@NEW_PW=$$($(call SECRET,immich_db_password)); \
	[ -n "$$NEW_PW" ] || { echo "❌ immich_db_password missing in SOPS"; exit 1; }; \
	case "$$NEW_PW" in *[!A-Za-z0-9]*) echo "❌ Password must be alphanumeric only"; exit 1;; esac; \
	$(run_as_root) pct exec $(IMMICH_CT) -- docker exec \
		-e PGPASSWORD="$$NEW_PW" immich_postgres \
		psql -U postgres -c "ALTER USER postgres WITH PASSWORD '$$NEW_PW';" \
		&& echo "✅ New credential applied and DB password rotated" || { \
		echo "❌ ALTER USER failed — DB unchanged"; exit 1; }
	@$(VLOG) "🔑 DB password rotated"
	@$(VLOG) "➡️ Converge next: make immich-rotate-db-password immich-deploy"
	@echo "   (or make homelab-all; immich-deploy renders the new .env from SOPS)"
	@echo "✅ Immich DB password rotation complete"

immich-gpu-verify: | $(run_as_root)
	@echo "🎮 Verifying Immich GPU access..."

	@$(run_as_root) pct exec $(IMMICH_CT) -- sh -eu -c '\
	OK=0; \
	TOTAL=2; \
	for c in immich_server immich_machine_learning; do \
		if docker exec "$$c" head -c 0 /dev/dri/renderD128 >/dev/null 2>&1; then \
			echo "✅ $$c: renderD128 accessible"; \
			OK=$$((OK+1)); \
		else \
			echo "❌ $$c: cannot access /dev/dri/renderD128"; \
			$(VLOG) "💡 Check /dev/dri mapping and render group membership"; \
		fi; \
	done; \
	echo "🎮 Immich GPU verification: $$OK/$$TOTAL containers ready"; \
	[ "$$OK" -eq "$$TOTAL" ]'
