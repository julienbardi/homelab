# mk/92_git-pr.mk
# ------------------------------------------------------------
# GitHub PR squash-merge + post-merge cleanup
#
# CONTRACT:
# - Execute only the installed script.
# - Source scripts are never executed directly.
# - pr-cleanup: PR number is optional; the script resolves it
#   when omitted. Ambiguous PR selection must fail closed.
# - pr-merge: PR number is required; the script gates on green
#   checks and a CLEAN merge state, squash-merges, then delegates
#   cleanup to the installed pr-cleanup.sh.
# - pr-submit: BRANCH and MSG are required; the script branches
#   from a clean main, stages tracked modifications only, commits,
#   pushes, creates the PR, then delegates to pr-merge.sh.
# - No recursive Make.
# - Cleanup must be idempotent and fail closed.
# ------------------------------------------------------------

.PHONY: pr-cleanup
pr-cleanup: $(INSTALL_PATH)/pr-cleanup.sh | $(BOOTSTRAP_CORE)
	@DRY_RUN="$(DRY_RUN)" $(INSTALL_PATH)/pr-cleanup.sh "$(PR)"

.PHONY: pr-merge
pr-merge: $(INSTALL_PATH)/pr-merge.sh $(INSTALL_PATH)/pr-cleanup.sh | $(BOOTSTRAP_CORE)
	@if [ -z "$(PR)" ]; then \
		echo "usage: make pr-merge PR=<number> [PR_MERGE_WAIT=0] [DRY_RUN=1]" >&2; \
		exit 2; \
	fi
	@PR_MERGE_WAIT="$(PR_MERGE_WAIT)" DRY_RUN="$(DRY_RUN)" $(INSTALL_PATH)/pr-merge.sh "$(PR)"

# Export BODY so the recipe inherits it via the environment (newlines
# survive execve). Never expand $(BODY) into a recipe: a multi-line
# value splits the recipe into shell lines, and commas break $(file).
export BODY

.PHONY: pr-submit
pr-submit: $(INSTALL_PATH)/pr-submit.sh $(INSTALL_PATH)/pr-merge.sh $(INSTALL_PATH)/pr-cleanup.sh | $(BOOTSTRAP_CORE)
	@if [ -z "$(BRANCH)" ] || [ -z "$(MSG)" ]; then \
		echo "usage: make pr-submit BRANCH=<name> MSG='<commit message>' [BODY='<pr body>'] [PR_MERGE_WAIT=0] [DRY_RUN=1]" >&2; \
		exit 2; \
	fi
	@PR_MERGE_WAIT="$(PR_MERGE_WAIT)" DRY_RUN="$(DRY_RUN)" $(INSTALL_PATH)/pr-submit.sh "$(BRANCH)" "$(MSG)"
