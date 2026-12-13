# GitHub pull request workflow for homelab

A repeatable operator runbook for creating, validating, merging, and cleaning up pull requests in `julienbardi/homelab`.

> **Safety contract:** Check the current branch, working tree, existing PRs, and merge state before changing anything. Never delete `main`. Do not assume a squash-merged branch is an ancestor of `main`.

## 1. Preflight and create a feature branch

From the repository checkout:

```bash
cd ~/src/homelab
git status -sb
git branch --show-current
git fetch --prune origin
git status --porcelain
```

If there are unrelated modifications, resolve or preserve them before proceeding. For a new task starting from a clean `main`:

```bash
git switch main
git pull --ff-only origin main
git switch -c feat/example-change
```

If changes are already staged on `main`, `git switch -c feat/example-change` preserves them; do not reset or discard them.

## 2. Validate, stage, and commit

Run the checks appropriate to the change. For the security-audit PR:

```bash
make -j4 -Otarget lint-ci
make audit-historical-credentials
make wireguard-exposed-fingerprints-verify
git diff --check
git status --short
```

Stage **explicit paths**, not an indiscriminate `git add -A` when sensitive or generated files might exist:

```bash
git add mk/15_local-python-env.mk mk/20_local-python.mk mk/99_lint.mk \
  mk/graph.mk mk/prereqs-system.mk mk/91_security-audit.mk \
  scripts/secrets-check.sh scripts/security/audit-historical-credentials.py \
  config/security/exposed-wireguard-fingerprints.txt
git diff --cached --check
git diff --cached --stat
git status -sb
git commit -m "security: add historical credential auditing and exposed key inventory"
git status -sb
```

For future changes, replace the staged paths and message with those actually relevant. Review untracked files using `git ls-files --others --exclude-standard`.

## 3. Push and create the pull request

Check whether a PR already exists for the branch:

```bash
branch=$(git branch --show-current)
gh pr list --state all --head "$branch" --json number,state,title
```

If there is no existing PR, push and create one:

```bash
git push -u origin "$branch"
gh pr create \
  --base main \
  --head "$branch" \
  --title "security: add historical credential auditing and exposed key inventory" \
  --body "$(cat <<'EOF'
## Summary
- Add historical credential auditing with redacted reports.
- Record 29 historically exposed WireGuard identities as public-key fingerprints.
- Validate fingerprint inventory in CI.
- Improve Python tooling and dependency caching.
- Reduce false positives in secret scanning.

## Validation
- `make -j4 -Otarget lint-ci`
- `make audit-historical-credentials`
- `make wireguard-exposed-fingerprints-verify`
- Bash syntax and ShellCheck passed.

## Follow-up
- Enforce exposed-key rejection during WireGuard generation and deployment.
- Perform targeted Git history cleanup after credential review.
EOF
)"
```

The PR description must distinguish **implemented checks** from **future work**. Never claim that the fingerprint inventory is enforced during deployment until that integration exists.

## 4. Wait for CI and inspect merge readiness

Replace `64` with the actual PR number returned by `gh pr create`:

```bash
gh pr checks 64 --watch
gh pr view 64 --json state,mergeable,mergeStateStatus,reviewDecision
```

Proceed only if required checks pass and GitHub allows the merge. `reviewDecision` may be empty when no review decision is recorded; check repository protection rules rather than interpreting an empty field as approval.

### Worked example: PR #64

- Branch: `feat/security-audit-python-tooling`
- Commit before squash: `c53b4eb`
- PR: [homelab #64](https://github.com/julienbardi/homelab/pull/64)
- Checks: six successful, zero failing or pending (per captured terminal output)
- State before merge: `OPEN`, `MERGEABLE`
- Merge command used: `gh pr merge 64 --squash`
- Result reported: **squashed and merged**

These are historical example values, not commands to reuse blindly for another PR.

## 5. Squash merge

```bash
gh pr merge 64 --squash
gh pr view 64 --json state,mergedAt,mergeCommit
```

Do not issue another merge if the PR is already `MERGED`. Preserve the returned merge commit for verification.

## 6. Post-merge cleanup (PR #64 example)

First ensure there are no local uncommitted changes:

```bash
git status --porcelain
```

If clean, synchronize `main`:

```bash
git switch main
git pull --ff-only origin main
git fetch --prune origin
gh pr view 64 --json state,mergeCommit
```

Verify the PR state is `MERGED` and the merged changes are present on `main` before deleting the feature branch. Because squash merges create a new commit, `git branch -d` may reject the original feature branch even though its changes were incorporated.

For this specific branch, **after verification**:

```bash
git branch -d feat/security-audit-python-tooling
```

If Git refuses due to squash ancestry, inspect patch equivalence and the PR merge state first:

```bash
git cherry -v main feat/security-audit-python-tooling
gh pr view 64 --json state,mergeCommit
```

Only when the PR is confirmed merged and no unique work must be retained:

```bash
git branch -D feat/security-audit-python-tooling
```

Check whether GitHub retained the remote branch:

```bash
git ls-remote --exit-code --heads origin feat/security-audit-python-tooling
```

Exit status `2` means the named remote ref was not found. If it still exists, delete it explicitly:

```bash
git push origin --delete feat/security-audit-python-tooling
git fetch --prune origin
```

**Do not** run remote deletion if the branch is already gone. Never delete a branch solely because it appears old.

## 7. Final verification

```bash
git status -sb
git branch -vv
git branch -r
git log -3 --oneline
gh pr view 64 --json state,mergeCommit
```

Expected: current branch `main`, clean working tree, synchronized `origin/main`, PR `MERGED`, and the obsolete feature branch absent locally and remotely.

## Common pitfalls

- **Wrong branch:** Always check `git branch --show-current` before pushing or committing.
- **Duplicate PR:** Query existing PRs before `gh pr create`.
- **Squash merge:** A clean `-d` deletion is not guaranteed; `-D` requires explicit verification.
- **Remote branch already deleted:** `git push origin --delete` will fail; check first.
- **Generated or sensitive files:** Stage exact paths and inspect untracked files.
- **CI passing is not security completion:** PR #64 validates fingerprint inventory structure, not live WireGuard key revocation.

## Official references

- [GitHub CLI pull request commands](https://cli.github.com/manual/gh_pr)
- [GitHub CLI quickstart](https://docs.github.com/github-cli/github-cli/quickstart)
- [Git branch documentation](https://git-scm.com/docs/git-branch.html)
