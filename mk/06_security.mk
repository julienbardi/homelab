# mk/06_security.mk
.PHONY: gitleaks

gitleaks: $(STAMP_GITLEAKS)
	@set -euo pipefail; \
	if [ "$(VERBOSE)" -ge 1 ]; then \
		$(GITLEAKS_BIN) detect \
			--source . \
			--verbose; \
	else \
		$(GITLEAKS_BIN) detect \
			--source .; \
	fi