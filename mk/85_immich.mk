# ============================================================================
# mk/85_immich.mk
# ============================================================================

export IMMICH_CT := 225

IMMICH_DIR := $(REPO_ROOT)/immich

IMMICH_COMPOSE_TEMPLATE := $(IMMICH_DIR)/docker-compose.yml.in
IMMICH_ENV_TEMPLATE := $(IMMICH_DIR)/.env.in

IMMICH_REMOTE_DIR := /opt/immich

IMMICH_COMPOSE_FILE := $(IMMICH_REMOTE_DIR)/docker-compose.yml
IMMICH_ENV_FILE := $(IMMICH_REMOTE_DIR)/.env

IMMICH_COMPOSE_SHADOW := $(STAMP_DIR_USER)/immich_compose.shadow
IMMICH_ENV_SHADOW := $(STAMP_DIR_USER)/immich_env.shadow

IMMICH_RESTART_STAMP := $(STAMP_DIR_USER)/immich_restart.stamp

.PHONY: deploy-immich-config

deploy-immich-config: ensure-state-dirs secrets-ready | $(run_as_root)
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
		[ "$(VERBOSE)" -lt "1" ] || $(VLOG) "🔄 docker-compose.yml changed"; \
		changed=1; \
	fi; \
	\
	if ! cmp -s "$$tmp_env" "$(IMMICH_ENV_SHADOW)" 2>/dev/null; then \
		[ "$(VERBOSE)" -lt "1" ] || $(VLOG) "🔄 .env changed"; \
		changed=1; \
	fi; \
	\
	if [ $$changed -eq 1 ]; then \
		[ "$(VERBOSE)" -lt "1" ] || $(VLOG) "🔄 Immich configuration changed"; \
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
		[ "$(VERBOSE)" -lt "1" ] || \
			$(VLOG) "🔧 Enabling Immich LXC auto-start..."; \
		$(run_as_root) pct set $(IMMICH_CT) --onboot 1; \
	fi

.PHONY: immich-deploy

immich-deploy: configure-immich-ct deploy-immich-config | $(run_as_root)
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
		[ "$(VERBOSE)" -lt "1" ] || $(VLOG) "🟢 Immich already up-to-date"; \
	fi

.PHONY: immich-verify

immich-verify: | $(run_as_root)
	@if $(run_as_root) pct config $(IMMICH_CT) | grep -q '^onboot: 1$$'; then \
		echo "✅ Immich auto-start enabled"; \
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
