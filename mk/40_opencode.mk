# mk/40_opencode.mk
# OpenCode CLI (PVE)
# Installation is user-local; no root privileges required.

.PHONY: opencode-install opencode-update opencode-check

OPENCODE_BIN := $(HOME)/.local/bin/opencode

opencode-check:
	@test -x "$(OPENCODE_BIN)" || { \
		echo "❌ OpenCode is not installed"; \
		exit 1; \
	}
	@"$(OPENCODE_BIN)" --version

opencode-install:
	@if test -x "$(OPENCODE_BIN)"; then \
		echo "✅ OpenCode already installed:"; \
		"$(OPENCODE_BIN)" --version; \
	else \
		echo "Installing OpenCode..."; \
		bash -o pipefail -c 'curl -fsSL https://opencode.ai/v2/install | bash'; \
		test -x "$(OPENCODE_BIN)" || exit 1; \
		"$(OPENCODE_BIN)" --version; \
	fi

opencode-update:
	@set -eu; \
	command -v curl >/dev/null || { echo "ERROR: curl missing"; exit 1; }; \
	command -v jq >/dev/null || { echo "ERROR: jq missing"; exit 1; }; \
	LATEST="$$(curl -fsSL --retry 2 \
		https://opencode.ai/update/api/latest/cli/opencode \
		| jq -er '.version')"; \
	case "$$LATEST" in \
		''|*[!0-9.]* ) echo "ERROR: invalid latest version: $$LATEST"; exit 1 ;; \
	esac; \
	if test -x "$(OPENCODE_BIN)"; then \
		CURRENT="$$("$(OPENCODE_BIN)" --version)"; \
		CURRENT="$${CURRENT#opencode v}"; \
	else \
		CURRENT="missing"; \
	fi; \
	echo "OpenCode installed: $$CURRENT"; \
	echo "OpenCode available: $$LATEST"; \
	if test "$$CURRENT" = "$$LATEST"; then \
		echo "OpenCode already up to date"; \
		exit 0; \
	fi; \
	if test "$$CURRENT" != "missing" && \
		! dpkg --compare-versions "$$LATEST" gt "$$CURRENT"; then \
		echo "No newer release available"; \
		exit 0; \
	fi; \
	echo "Updating OpenCode to $$LATEST..."; \
	bash -o pipefail -c 'curl -fsSL https://opencode.ai/v2/install | bash'; \
	"$(OPENCODE_BIN)" --version

# Launch OpenCode with Muse Glimmer 1.5 through LM Studio.
# Credentials remain in the recipe environment.
# Standalone mode avoids the existing shared OpenCode server.

.PHONY: opencode-glimmer

opencode-glimmer: opencode-check
	@$(call WITH_SECRETS, \
		set -eu; \
		test -n "$${LM_STUDIO_API_TOKEN:-}" || { \
			echo "ERROR: LM_STUDIO_API_TOKEN missing"; \
			exit 1; \
		}; \
		test -f "$(REPO_ROOT)/opencode.json" || { \
			echo "ERROR: opencode.json missing"; \
			exit 1; \
		}; \
		jq -e '.model == "lmstudio/meta/muse-glimmer-1.5"' \
			"$(REPO_ROOT)/opencode.json" >/dev/null || { \
			echo "ERROR: Muse Glimmer is not the configured model"; \
			exit 1; \
		}; \
		cd "$(REPO_ROOT)"; \
		echo "Starting OpenCode with Muse Glimmer 1.5"; \
		"$(OPENCODE_BIN)" --standalone \
	)
