# ============================================================
# mk/20_gitignore.mk — externalized invariants
# ============================================================

STAMPS_SCRIPT          := $(INSTALL_PATH)/stamps.sh
GITIGNORE_CHECK_SCRIPT := $(INSTALL_PATH)/gitignore-check.sh
GITIGNORE_STAMP_SCRIPT := $(INSTALL_PATH)/gitignore-stamp.sh
SECRETS_STAMP_SCRIPT   := $(INSTALL_PATH)/secrets-stamp.sh
LAN_IP_CHECK_SCRIPT    := $(INSTALL_PATH)/detect-unauthorized-lan-ips.sh
SECRETS_CHECK_SCRIPT   := $(INSTALL_PATH)/secrets-check.sh

RUNTIME_SCRIPTS := \
	$(STAMPS_SCRIPT) \
	$(GITIGNORE_CHECK_SCRIPT) \
	$(GITIGNORE_STAMP_SCRIPT) \
	$(SECRETS_STAMP_SCRIPT) \
	$(LAN_IP_CHECK_SCRIPT) \
	$(SECRETS_CHECK_SCRIPT)

# ------------------------------------------------------------
# Lint target
# ------------------------------------------------------------
.PHONY: lint-gitignore
lint-gitignore: $(GITIGNORE_CHECK_SCRIPT)
	@REPO_ROOT="$(REPO_ROOT)" bash $(GITIGNORE_CHECK_SCRIPT)

# ------------------------------------------------------------
# Repo-preflight (Optimized with conditional heavy scan & parallel checks)
# ------------------------------------------------------------
.PHONY: repo-preflight
repo-preflight: $(RUNTIME_SCRIPTS) mcp-preflight
	@$(VLOG) "🚨 Running repo-preflight..."; \
	rc_secrets=0; rc_git=0; rc_lan=0; \
	\
	( REPO_ROOT="$(REPO_ROOT)" VERBOSE="$(VERBOSE)" bash $(SECRETS_STAMP_SCRIPT) --check || REPO_ROOT="$(REPO_ROOT)" VERBOSE="$(VERBOSE)" bash $(SECRETS_CHECK_SCRIPT) ) & p1=$$!; \
	( REPO_ROOT="$(REPO_ROOT)" VERBOSE="$(VERBOSE)" bash $(GITIGNORE_STAMP_SCRIPT) --check ) & p2=$$!; \
	( REPO_ROOT="$(REPO_ROOT)" VERBOSE="$(VERBOSE)" bash $(LAN_IP_CHECK_SCRIPT) --check ) & p4=$$!; \
	\
	wait $$p1 || rc_secrets=$$?; \
	wait $$p2 || rc_git=$$?; \
	wait $$p4 || rc_lan=$$?; \
	\
	total=$$((rc_secrets + rc_git + rc_lan)); \
	if [ $$total -ne 0 ]; then \
		echo "❌ repo-preflight FAILED"; \
		exit 1; \
	fi; \
	$(VLOG) "✅ repo-preflight OK"

.PHONY: gitcheck repo-update update
gitcheck:
	@git -C "$(REPO_ROOT)" rev-parse --is-inside-work-tree >/dev/null || { \
		echo "❌ Not a Git working tree: $(REPO_ROOT)" >&2; \
		exit 1; \
	}

repo-update: gitcheck
	@set -eu; \
	branch=$$(git -C "$(REPO_ROOT)" branch --show-current); \
	if [ "$$branch" != "main" ]; then \
		echo "❌ repo-update requires branch main (currently: $$branch)" >&2; \
		exit 1; \
	fi; \
	if [ -n "$$(git -C "$(REPO_ROOT)" status --porcelain)" ]; then \
		echo "❌ repo-update requires a clean working tree; commit or stash changes first" >&2; \
		exit 1; \
	fi; \
	git -C "$(REPO_ROOT)" fetch --prune origin; \
	git -C "$(REPO_ROOT)" merge --ff-only origin/main

update:
	@echo "❌ 'make update' is ambiguous and disabled. Use 'make upgrade' for supported system/service updates or 'make repo-update' to fast-forward this repository." >&2; \
	exit 2
