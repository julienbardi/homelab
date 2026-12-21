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

.PHONY: authentik-deploy authentik-up authentik-down authentik-restart authentik-logs authentik-code-server authentik-open-webui

authentik-deploy: secrets-ready
	@$(call verbose_echo,🚀 Deploying Authentik...)
	@$(call WITH_SECRETS, \
		export AUTHENTIK_SECRET_KEY="$$AUTHENTIK_SECRET_KEY"; \
		export AUTHENTIK_POSTGRES_PASSWORD="$$AUTHENTIK_POSTGRES_PASSWORD"; \
		$(COMPOSE_AUTHENTIK) up -d; \
	)

authentik-up: authentik-deploy

authentik-down:
	$(COMPOSE_AUTHENTIK) down

authentik-restart:
	$(COMPOSE_AUTHENTIK) restart

authentik-logs:
	$(COMPOSE_AUTHENTIK) logs -f

# Provision authentik proxy provider + embedded outpost gating
# https://code.bardi.ch (Caddy forward_auth -> 127.0.0.1:19000).
# Requires `authentik_api_token` in secrets.enc.yaml (admin API token)
# and a group named `code-server` (required: provisioning aborts before
# any mutation if the group is absent).
# Idempotent. Run after authentik-deploy and before/after deploy-nas-caddyfile.
authentik-code-server: secrets-ready
	@$(call WITH_SECRETS, \
		export AUTHENTIK_API_TOKEN="$$authentik_api_token"; \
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

.PHONY: authentik-version-check
authentik-version-check:
	@echo "Configured:"
	@grep -oE 'ghcr.io/goauthentik/server:[^ ]+' $(AUTHENTIK_COMPOSE_FILE)
	@echo
	@echo "Latest:"
	@curl -fsSL https://api.github.com/repos/goauthentik/authentik/releases/latest \
	| jq -r .tag_name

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