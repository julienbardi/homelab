# mk/06_security.mk

GITLEAKS_CONFIG := $(REPO_ROOT)/.gitleaks.toml

.PHONY: gitleaks gitleaks-history

gitleaks: $(STAMP_GITLEAKS) $(GITLEAKS_CONFIG)
	@set -euo pipefail; \
	if [ "$(VERBOSE)" -ge 1 ]; then \
		$(GITLEAKS_BIN) detect --no-git --source . --verbose; \
	else \
		$(GITLEAKS_BIN) detect --no-git --source .; \
	fi

gitleaks-history: $(STAMP_GITLEAKS) $(GITLEAKS_CONFIG)
	@set -euo pipefail; \
	if [ "$(VERBOSE)" -ge 1 ]; then \
		$(GITLEAKS_BIN) detect --source . --verbose; \
	else \
		$(GITLEAKS_BIN) detect --source .; \
	fi
