#!/usr/bin/env bash
set -euo pipefail

# GitHub PR squash-merge + post-merge cleanup.
# Installed by make install-all; never execute repository source directly.
# Usage: pr-merge.sh <PR-number>
#   PR_MERGE_WAIT=0  fail unless all checks are already green
#                    (default: watch until checks settle)
#   DRY_RUN=1        preview the merge gate without merging
# Merges with `gh pr merge --squash --delete-branch`, then delegates
# cleanup to the installed pr-cleanup.sh (which re-verifies MERGED,
# syncs the base branch, and deletes local/remote feature branches).
# This script intentionally re-implements none of that safety logic.

die() {
	echo "❌ $*" >&2
	exit 1
}

pr="${1:-}"
[[ "$pr" =~ ^[1-9][0-9]*$ ]] || die "Invalid PR number: $pr"

dry_run="${DRY_RUN:-0}"
[[ "$dry_run" == 0 || "$dry_run" == 1 ]] || die "DRY_RUN must be 0 or 1"

wait="${PR_MERGE_WAIT:-1}"
[[ "$wait" == 0 || "$wait" == 1 ]] || die "PR_MERGE_WAIT must be 0 or 1"

command -v git >/dev/null || die "git is missing"
command -v gh >/dev/null || die "gh is missing"

git rev-parse --is-inside-work-tree | grep -qx true ||
	die "Not inside a Git repository"

[[ -z "$(git status --porcelain)" ]] ||
	die "Working tree is not clean"

gh auth status >/dev/null 2>&1 ||
	die "GitHub CLI is not authenticated"

repo=$(gh repo view --json nameWithOwner --jq '.nameWithOwner') ||
	die "Cannot identify GitHub repository"

origin=$(git remote get-url origin) ||
	die "Cannot identify Git origin"

case "$origin" in
	"git@github.com:$repo.git"|"https://github.com/$repo.git"|"https://github.com/$repo")
		;;
	*)
		die "Git origin does not match GitHub repository"
		;;
esac

state=$(gh pr view "$pr" -R "$repo" --json state --jq '.state') ||
	die "Cannot retrieve PR"

if [[ "$state" == MERGED ]]; then
	echo "ℹ️ PR #$pr is already merged — skipping merge"
else
	[[ "$state" == OPEN ]] || die "PR #$pr is not open (state: $state)"

	# Mergeability must be clean before merging; gh pr merge would
	# fail anyway, but checking first gives a clearer refusal.
	merge_state=$(gh pr view "$pr" -R "$repo" --json mergeStateStatus --jq '.mergeStateStatus') ||
		die "Cannot retrieve merge state"
	[[ "$merge_state" == CLEAN ]] ||
		die "PR #$pr is not mergeable (mergeStateStatus: $merge_state)"

	# Require all checks green. `gh pr checks --watch` exits
	# immediately ("no checks reported") before CI registers runs,
	# so poll until checks exist, then watch until they settle.
	# gh pr checks exits non-zero on failure or pending checks.
	if [[ "$wait" == 1 ]]; then
		for attempt in $(seq 1 24); do
			if gh pr checks "$pr" -R "$repo" >/dev/null 2>&1; then
				break
			fi
			if [[ "$attempt" == 24 ]]; then
				die "PR #$pr checks did not register after 4 minutes"
			fi
			sleep 10
		done
		gh pr checks "$pr" -R "$repo" --watch ||
			die "PR #$pr checks are not all successful"
		# Re-verify mergeability: a push during the wait could
		# have changed it.
		merge_state=$(gh pr view "$pr" -R "$repo" --json mergeStateStatus --jq '.mergeStateStatus') ||
			die "Cannot retrieve merge state"
		[[ "$merge_state" == CLEAN ]] ||
			die "PR #$pr is not mergeable (mergeStateStatus: $merge_state)"
	else
		gh pr checks "$pr" -R "$repo" ||
			die "PR #$pr checks are not all successful (PR_MERGE_WAIT=1 to wait)"
	fi

	if [[ "$dry_run" == 1 ]]; then
		echo "🧪 DRY RUN: Would squash-merge PR #$pr and run cleanup"
		exit 0
	fi

	gh pr merge "$pr" -R "$repo" --squash --delete-branch ||
		die "Failed to merge PR #$pr"
fi

# Delegate to the installed cleanup script — never run the repo source,
# and never recurse into Make (same contract as pr-cleanup).
cleanup_script="/usr/local/bin/pr-cleanup.sh"
[[ -x "$cleanup_script" ]] ||
	die "Installed pr-cleanup.sh not found — run 'make install-all' first"

DRY_RUN="$dry_run" "$cleanup_script" "$pr"
