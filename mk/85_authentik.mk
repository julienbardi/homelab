# mk/85_authentik.mk

AUTHENTIK_DIR := $(REPO_ROOT)/authentik
AUTHENTIK_COMPOSE_FILE := $(AUTHENTIK_DIR)/docker-compose.yml

COMPOSE_AUTHENTIK := docker compose -f $(AUTHENTIK_COMPOSE_FILE)

.PHONY: authentik-config-check
authentik-config-check: secrets-ready
	@$(call WITH_SECRETS, \
		test -n "$$AUTHENTIK_SECRET_KEY" || exit 1; \
		test -n "$$AUTHENTIK_POSTGRES_PASSWORD" || exit 1; \
		$(COMPOSE_AUTHENTIK) config --quiet; \
	)

.PHONY: authentik-deploy authentik-up authentik-down authentik-restart authentik-logs authentik-code-server authentik-open-webui authentik-rotate-db-password

authentik-deploy: secrets-ready
	@$(VLOG) "🚀 Deploying Authentik..."
	@$(call WITH_SECRETS, \
		export AUTHENTIK_SECRET_KEY="$$AUTHENTIK_SECRET_KEY"; \
		export AUTHENTIK_POSTGRES_PASSWORD="$$AUTHENTIK_POSTGRES_PASSWORD"; \
		$(COMPOSE_AUTHENTIK) up -d; \
	)

# Rotate the Authentik Postgres password:
# 1. Renders the NEW password from SOPS (authoritative source)
# 2. Reads the CURRENT password from the running authentik-postgresql
#    container environment (pre-rotation)
# 3. Verifies current cred still connects, then ALTER USER to the new one
# 4. Convergence is NOT triggered here (recursive make is forbidden):
#    run `make authentik-rotate-db-password authentik-deploy` so the rotate
#    recipe finishes before authentik-deploy re-renders the stack from SOPS.
# Old password stops working at step 3 commit; rollback = ALTER back.
authentik-rotate-db-password: secrets-ready
	@$(VLOG) "🔄 Rotating Authentik DB password from SOPS…"
	@CURRENT=$$(docker exec authentik-postgresql printenv POSTGRES_PASSWORD); \
	[ -n "$$CURRENT" ] || { echo "❌ No current POSTGRES_PASSWORD in authentik-postgresql"; exit 1; }; \
	PGPASSWORD="$$CURRENT" docker exec -e PGPASSWORD="$$CURRENT" \
		authentik-postgresql psql -U authentik -d authentik -c "SELECT 1" >/dev/null || \
	{ echo "❌ Current password no longer connects — aborting rotation"; exit 1; }; \
	echo "🔓 Verified current credential connects"
	@NEW_PW=$$($(call SECRET,AUTHENTIK_POSTGRES_PASSWORD)); \
	[ -n "$$NEW_PW" ] || { echo "❌ AUTHENTIK_POSTGRES_PASSWORD missing in SOPS"; exit 1; }; \
	case "$$NEW_PW" in *\'*) echo "❌ Password must not contain single quotes"; exit 1;; esac; \
	docker exec -e PGPASSWORD="$$NEW_PW" authentik-postgresql \
		psql -U authentik -d authentik -c "ALTER USER authentik WITH PASSWORD '$$NEW_PW';" \
		&& echo "✅ New credential applied and DB password rotated" || { \
		echo "❌ ALTER USER failed — DB unchanged"; exit 1; }
	@$(VLOG) "🔑 DB password rotated"
	@$(VLOG) "➡️ Converge next: make authentik-rotate-db-password authentik-deploy"
	@echo "✅ Authentik DB password rotation complete"

authentik-up: authentik-deploy

authentik-down:
	@$(COMPOSE_AUTHENTIK) down

authentik-restart:
	@$(COMPOSE_AUTHENTIK) restart

authentik-logs:
	@$(COMPOSE_AUTHENTIK) logs -f

# Provision authentik proxy provider + embedded outpost gating
# https://code.bardi.ch (Caddy forward_auth -> 127.0.0.1:19000).
# Requires `authentik_api_token` in secrets.enc.yaml (admin API token)
# and a group named `code-server` (required: provisioning aborts before
# any mutation if the group is absent).
# Idempotent. Run after authentik-deploy and before/after deploy-nas-caddyfile.
# Converge the stack first: provisioning talks to the embedded outpost
# via 127.0.0.1:19000, so `docker compose up -d` must have run (and the
# server must be up) before the script is invoked. Previously this
# target was standalone and unreachable from homelab-all, so a fresh
# run could leave the provider stale/missing while Caddy kept gating
# code.bardi.ch — authenticated users then hit a 502 from a chain
# whose auth side was never provisioned.
authentik-code-server: authentik-deploy
	@$(call WITH_SECRETS, \
		export AUTHENTIK_API_TOKEN="$$authentik_api_token"; \
		ok=0; \
		for i in 1 2 3 4 5 6 7 8 9 10; do \
			if curl -fsS -m 5 -o /dev/null http://127.0.0.1:19000/ 2>/dev/null; then ok=1; break; fi; \
			sleep 3; \
		done; \
		[ "$$ok" -eq 1 ] || { echo "❌ authentik not answering on 127.0.0.1:19000 after authentik-deploy"; exit 1; }; \
		python3 $(REPO_ROOT)/scripts/authentik-code-server.py; \
	)

# Provision authentik proxy provider + embedded outpost gating
# https://llm.bardi.ch (Caddy forward_auth -> 127.0.0.1:19000).
# Requires `authentik_api_token` in secrets.enc.yaml (admin API token)
# and a group named `llm` (required: provisioning aborts before
# any mutation if the group is absent).
# Idempotent. Run after authentik-deploy and before/after deploy-nas-caddyfile.
authentik-open-webui: secrets-ready
	@$(call WITH_SECRETS, \
		export AUTHENTIK_API_TOKEN="$$authentik_api_token"; \
		python3 $(REPO_ROOT)/scripts/authentik-open-webui.py; \
	)

.PHONY: authentik-version
authentik-version:
	@grep -n 'ghcr.io/goauthentik/server:' $(AUTHENTIK_COMPOSE_FILE)

# authentik-version-check lives in mk/96_deps_updates.mk (deps-updates).

.PHONY: authentik-upgrade-check
authentik-upgrade-check:
	@CURRENT=$$(grep -oE 'ghcr.io/goauthentik/server:[^ ]+' $(AUTHENTIK_COMPOSE_FILE) | head -1 | cut -d: -f2-); \
	LATEST=$$(curl -fsSL https://api.github.com/repos/goauthentik/authentik/releases/latest | jq -r .tag_name | sed 's|^version/||'); \
	echo "Current: $$CURRENT"; \
	echo "Latest : $$LATEST"; \
	if [ "$$CURRENT" = "$$LATEST" ]; then \
		echo "✅ Authentik is up to date"; \
	else \
		echo "⚠️  Upgrade available"; \
		echo "Edit: $(AUTHENTIK_COMPOSE_FILE)"; \
		echo "Replace: $$CURRENT"; \
		echo "With:    $$LATEST"; \
	fi
