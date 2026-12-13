# mk/92_git-pr.mk
# ------------------------------------------------------------
# GitHub PR post-merge cleanup
#
# CONTRACT:
# - Execute only the installed script.
# - Source scripts are never executed directly.
# - PR number is mandatory.
# - No recursive Make.
# - Cleanup must be idempotent and fail closed.
# ------------------------------------------------------------

.PHONY: pr-cleanup
pr-cleanup: $(INSTALL_PATH)/pr-cleanup.sh
	@test -n "$(PR)" || { \
		echo "❌ Usage: make pr-cleanup PR=<number>"; \
		exit 1; \
	}
	@DRY_RUN="$(DRY_RUN)" $(INSTALL_PATH)/pr-cleanup.sh "$(PR)"