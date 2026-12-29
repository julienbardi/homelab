# mk/92_git-pr.mk
# ------------------------------------------------------------
# GitHub PR post-merge cleanup
#
# CONTRACT:
# - Execute only the installed script.
# - Source scripts are never executed directly.
# - PR number is optional; the script resolves it when omitted.
# - Ambiguous PR selection must fail closed.
# - No recursive Make.
# - Cleanup must be idempotent and fail closed.
# ------------------------------------------------------------

.PHONY: pr-cleanup
pr-cleanup: $(INSTALL_PATH)/pr-cleanup.sh
	@DRY_RUN="$(DRY_RUN)" $(INSTALL_PATH)/pr-cleanup.sh "$(PR)"
