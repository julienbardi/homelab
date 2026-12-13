#!/usr/bin/env bash
set -euo pipefail

# GitHub PR post-merge cleanup.
# Installed by make install-all; never execute repository source directly.
# Usage: pr-cleanup.sh <PR-number>
# DRY_RUN=1 previews cleanup without changing Git state.

die() {
	echo "❌ $*" >&2
	exit 1
}

pr="${1:-}"

if [[ -n "$pr" ]]; then
	[[ "$pr" =~ ^[1-9][0-9]*$ ]] ||
		die "Invalid PR number: $pr"
fi

dry_run="${DRY_RUN:-0}"
[[ "$dry_run" == 0 || "$dry_run" == 1 ]] ||
	die "DRY_RUN must be 0 or 1"

command -v git >/dev/null || die "git is missing"
command -v gh >/dev/null || die "gh is missing"

git rev-parse --is-inside-work-tree | grep -qx true ||
	die "Not inside a Git repository"

if [[ "$dry_run" == 0 ]]; then
	[[ -z "$(git status --porcelain)" ]] ||
		die "Working tree is not clean"
fi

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

# Resolve an omitted PR number from the current feature branch.
if [[ -z "$pr" ]]; then
	current=$(git branch --show-current)

	[[ -n "$current" ]] ||
		die "Detached HEAD: specify PR=<number>"

	[[ "$current" != main && "$current" != master ]] ||
		die "On $current: specify PR=<number>"

	pr=$(gh pr list \
		-R "$repo" \
		--state merged \
		--head "$current" \
		--limit 100 \
		--json number \
		--jq '.[].number') ||
		die "Cannot retrieve merged PRs"

	[[ "$pr" =~ ^[1-9][0-9]*$ ]] ||
		die "No unique merged PR found for $current; specify PR=<number>"

	echo "🔍 Automatically selected PR #$pr"
fi

state=$(gh pr view "$pr" -R "$repo" --json state --jq '.state') ||
	die "Cannot retrieve PR"

[[ "$state" == MERGED ]] ||
	die "PR #$pr is not merged"

base=$(gh pr view "$pr" -R "$repo" --json baseRefName --jq '.baseRefName')
head=$(gh pr view "$pr" -R "$repo" --json headRefName --jq '.headRefName')
merge=$(gh pr view "$pr" -R "$repo" --json mergeCommit --jq '.mergeCommit.oid')
expected=$(gh pr view "$pr" -R "$repo" --json headRefOid --jq '.headRefOid')
cross_repo=$(gh pr view "$pr" -R "$repo" --json isCrossRepository --jq '.isCrossRepository')

[[ "$cross_repo" == false ]] ||
	die "Refusing cleanup of a cross-repository PR"

for value in "$base" "$head" "$merge" "$expected"; do
	[[ -n "$value" && "$value" != null ]] ||
		die "Incomplete PR metadata"
done

[[ "$head" != "$base" ]] ||
	die "Refusing to delete base branch"

[[ "$head" != main && "$head" != master ]] ||
	die "Refusing to delete protected branch"

if git show-ref --verify --quiet "refs/heads/$base"; then
	git merge-base --is-ancestor "$base" "origin/$base" ||
		die "Local base branch has commits not present on origin/$base"
fi

current=$(git branch --show-current)

if [[ "$current" == "$head" && "$dry_run" == 1 ]]; then
	echo "🧪 Currently on feature branch; would switch to $base"
fi

echo "🔍 PR #$pr in $repo"
echo "   Base: $base"
echo "   Feature: $head"

# Dry-run verifies the remote base without modifying local Git refs.
# Normal execution fetches and verifies commit ancestry locally.
if [[ "$dry_run" == 1 ]]; then
	remote_base=$(git ls-remote --exit-code origin "refs/heads/$base" | cut -f1) ||
		die "Cannot resolve remote base branch"

	[[ -n "$remote_base" ]] ||
		die "Remote base branch is missing"

	# GitHub must report the PR as merged into this repository.
	# The merge commit need not equal the current base tip.
	echo "🧪 Remote base verified: $base"
else
	git fetch --prune origin

	git merge-base --is-ancestor "$merge" "origin/$base" ||
		die "Merge commit not present on origin/$base"
fi

local_tip=$(git rev-parse --verify "refs/heads/$head" 2>/dev/null || true)
remote_tip=$(git ls-remote --heads origin "refs/heads/$head" | cut -f1)

if [[ -n "$local_tip" && "$local_tip" != "$expected" ]]; then
	die "Local feature branch differs from merged PR head"
fi

if [[ -n "$remote_tip" && "$remote_tip" != "$expected" ]]; then
	die "Remote feature branch differs from merged PR head"
fi

if [[ "$dry_run" == 1 ]]; then
	echo "🧪 DRY RUN: Would synchronize $base"
	[[ -z "$local_tip" ]] || echo "🧪 Would delete local branch $head"
	[[ -z "$remote_tip" ]] || echo "🧪 Would delete remote branch $head"
	exit 0
fi

git switch "$base"
git pull --ff-only origin "$base"

git merge-base --is-ancestor "$merge" HEAD ||
	die "Merge commit not present on synchronized base"

if [[ -n "$local_tip" ]]; then
	git branch -D "$head"
fi

if [[ -n "$remote_tip" ]]; then
	git push \
		--force-with-lease="refs/heads/$head:$expected" \
		origin \
		":refs/heads/$head"
fi

git fetch --prune origin

[[ -z "$(git status --porcelain)" ]] ||
	die "Working tree changed unexpectedly"

echo "✅ PR #$pr cleanup complete"