#!/usr/bin/env bash
set -euo pipefail

# Full branch -> commit -> PR -> merge -> cleanup pipeline.
# Installed by make install-all; never execute repository source directly.
# Usage: pr-submit.sh <branch> <commit-message> [PR body]
#   PR_MERGE_WAIT=0  fail unless checks are already green at merge
#                    (default: watch until checks settle)
#   DRY_RUN=1        run preflight and report the plan; change nothing
# Guards (fail closed, mirroring the workflow doc):
# - Must start on main with tracked modifications to commit
#   (staged or unstaged). Untracked files are reported but
#   never staged (`git add -u`), so a stray secret file cannot
#   ride along.
# - Refuses if a PR already exists for the branch.
# - Merge/cleanup delegates to the installed pr-merge.sh, which
#   gates on green checks + CLEAN and re-verifies MERGED.

die() {
	echo "❌ $*" >&2
	exit 1
}

branch="${1:-}"
msg="${2:-}"
# BODY via argv when invoked directly; via $BODY (exported by the
# make target) when invoked through make pr-submit, where expanding
# $(BODY) into a recipe would split it into multiple shell lines.
body="${3:-${BODY:-}}"

[[ -n "$branch" && -n "$msg" ]] ||
	die "usage: pr-submit.sh <branch> <commit-message> [PR body]"

case "$branch" in
	main|master|""|*[[:space:]]*)
		die "Refusing to use '$branch' as a feature branch"
		;;
	/*|*..*|*//*)
		die "Invalid branch name: $branch"
		;;
esac

dry_run="${DRY_RUN:-0}"
[[ "$dry_run" == 0 || "$dry_run" == 1 ]] || die "DRY_RUN must be 0 or 1"

wait="${PR_MERGE_WAIT:-1}"
[[ "$wait" == 0 || "$wait" == 1 ]] || die "PR_MERGE_WAIT must be 0 or 1"

command -v git >/dev/null || die "git is missing"
command -v gh >/dev/null || die "gh is missing"

git rev-parse --is-inside-work-tree | grep -qx true ||
	die "Not inside a Git repository"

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

current=$(git branch --show-current)
[[ -n "$current" ]] || die "Detached HEAD: switch to main first"

[[ "$current" == main ]] ||
	die "Must start from main (currently on $current)"

# There must be tracked modifications to commit — a clean tree
# would produce an empty commit. Untracked files alone are not
# enough (they are never staged).
[[ -n "$(git status --porcelain --untracked-files=no)" ]] ||
	die "No tracked changes to commit"

# No existing PR for this branch.
existing=$(gh pr list -R "$repo" --state all --head "$branch" --limit 1 --json number --jq '.[].number' 2>/dev/null || true)
[[ -z "$existing" ]] || die "PR #$existing already exists for branch $branch"

if [[ "$dry_run" == 1 ]]; then
	echo "🧪 DRY RUN: Would branch $branch from main, commit tracked changes, push, create PR, merge, and clean up"
	echo "🧪 Commit message: $msg"
	exit 0
fi

git switch main >/dev/null
# Fetch + merge --ff-only, not `git pull`: pull honors pull.rebase
# and refuses with unstaged changes — exactly the state this
# script exists to commit.
git fetch --prune origin
git merge --ff-only origin/main

# Branch, stage tracked modifications only, commit.
git switch -c "$branch"
untracked=$(git ls-files --others --exclude-standard)
if [[ -n "$untracked" ]]; then
	echo "⚠️  Untracked files present (not staged):"
	while IFS= read -r f; do
		printf '   %s\n' "$f"
	done <<< "$untracked"
fi

git add -u
git diff --cached --quiet && die "No tracked changes to commit"

git commit -m "$msg"
git push -u origin "$branch"

# Create the PR (title = commit subject; body defaults to the message).
pr_url=$(gh pr create -R "$repo" --base main --head "$branch" \
	--title "$msg" --body "${body:-$msg}") ||
	die "Failed to create PR"
pr=$(printf '%s' "$pr_url" | grep -oE '[0-9]+$')
[[ "$pr" =~ ^[1-9][0-9]*$ ]] || die "Cannot parse PR number from: $pr_url"

echo "🔍 PR #$pr created: $pr_url"

# Merge (checks-gated) and clean up via the installed pr-merge.sh.
merge_script="/usr/local/bin/pr-merge.sh"
[[ -x "$merge_script" ]] ||
	die "Installed pr-merge.sh not found — run 'make install-all' first"

PR_MERGE_WAIT="$wait" "$merge_script" "$pr"
