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
	@echo "Updating OpenCode..."
	@bash -o pipefail -c 'curl -fsSL https://opencode.ai/v2/install | bash'
	@"$(OPENCODE_BIN)" --version