#!/usr/bin/env bash

set -euo pipefail

# ============================================================
# gitignore-check.sh — Validate .gitignore invariants
#
# DEPENDS:
#   - stamps.sh
#
# CONTRACT:
#   - Runtime-safe.
#   - Uses REPO_ROOT provided by caller.
#   - Must not mutate repository state.
#   - Fails if forbidden ignore patterns are present.
#   - Supports VERBOSE=1 diagnostic output.
# ============================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERBOSE="${VERBOSE:-0}"

# ------------------------------------------------------------
# Load shared primitives
# ------------------------------------------------------------

COMMON="$SCRIPT_DIR/stamps.sh"

if [ ! -f "$COMMON" ]; then
	echo "❌ Error: $COMMON not found" >&2
	exit 1
fi

# shellcheck disable=SC1090
source "$COMMON"
# Progress/detail output: suppressed unless VERBOSE=1 (shell-side $(VLOG)).
vlog() {
    if [ "${VERBOSE:-0}" -ge 1 ]; then
        printf '%s\n' "$*"
    fi
}

# ------------------------------------------------------------
# Validate environment
# ------------------------------------------------------------

if [ -z "${REPO_ROOT:-}" ]; then
	echo "❌ REPO_ROOT not set — cannot validate .gitignore"
	exit 1
fi

GITIGNORE="$REPO_ROOT/.gitignore"

if [ ! -f "$GITIGNORE" ]; then
	echo "❌ .gitignore not found at $GITIGNORE"
	exit 1
fi

vlog "🔍 Validating .gitignore invariants..."

# ------------------------------------------------------------
# Forbidden patterns
#
# These patterns must never be ignored because doing so can
# hide secrets, credentials, or environment-specific mistakes.
# ------------------------------------------------------------

forbidden_patterns="
192.168.
10.0.
password
passwd
"

violations=0

for pattern in $forbidden_patterns; do
	if grep -Fq "$pattern" "$GITIGNORE"; then
		echo "❌ Forbidden pattern in .gitignore: $pattern"
		violations=1
	fi
done

# ------------------------------------------------------------
# Final result
# ------------------------------------------------------------

if [ "$violations" -ne 0 ]; then
	echo "❌ .gitignore validation FAILED"
	exit 1
fi

if [ "$VERBOSE" -ge 1 ]; then
	echo "✅ .gitignore validation OK"
fi
exit 0