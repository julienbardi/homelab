#!/usr/bin/env bash
set -euo pipefail
# ============================================================
# secrets-check.sh — Scan git-tracked files for secret material
#
# DEPENDS:
#   - stamps.sh
#
# CONTRACT:
# - This script is installed into /usr/local/bin by `make install-all`.
# - It MUST NOT reference repo paths (./scripts/... or $REPO_ROOT/...).
# - It MUST reference sibling installed scripts via $SCRIPT_DIR.
# - Repo-preflight executes this script directly.
# - Repo scripts are source-only and must never be executed.
# - BusyBox-safe: no arrays, no bashisms, no xargs -0.
# ============================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERBOSE="${VERBOSE:-0}"

# Load shared stamp primitives
COMMON="$SCRIPT_DIR/stamps.sh"
[[ -f "$COMMON" ]] || { echo "❌ Error: $COMMON not found" >&2; exit 1; }
# shellcheck disable=SC1090
source "$COMMON"
# Progress/detail output: suppressed unless VERBOSE=1 (shell-side $(VLOG)).
vlog() {
    if [ "${VERBOSE:-0}" -ge 1 ]; then
        printf '%s\n' "$*"
    fi
}

vlog "🔍 Scanning git-tracked files for secret material..."

errors=0

# ------------------------------------------------------------
# 1. Fixed-string signatures (private keys, PGP, AGE)
# ------------------------------------------------------------
tmp_sig="$(mktemp)"
trap 'rm -f "$tmp_sig"' EXIT
{
	for type in RSA OPENSSH EC DSA; do
		printf '%s\n' "-----BEGIN ${type} PRIVATE KEY-----"
	done
	printf '%s\n' "-----BEGIN PGP PRIVATE KEY BLOCK-----"
	printf '%s%s\n' 'age-secret-' 'key-'
} > "$tmp_sig"

# ------------------------------------------------------------
# 2. Iterate over git-tracked files WITHOUT pipes (BusyBox-safe)
# ------------------------------------------------------------
while IFS= read -r file; do

	# Skip files that no longer exist locally
	[ -f "$file" ] || continue

    # Skip this installed script itself, the skip rule must match the repo path, not the installed path
	case "$file" in
		scripts/*)
			continue
			;;
	esac

    # Skip binary files
    if git check-attr --stdin binary <<EOF | grep -q 'binary: set'
$file
EOF
    then
        continue
    fi

    # --------------------------------------------------------
    # 2A. Fixed-string signature scan
    # --------------------------------------------------------
    if grep -F -f "$tmp_sig" -q -- "$file" 2>/dev/null; then
        echo "❌ Secret signature found in: $file"
        errors=1
    fi

    # --------------------------------------------------------
    # 2B. Regex-based secret scans
    # --------------------------------------------------------

    # WireGuard keys
    if grep -Eq "^PrivateKey=[A-Za-z0-9+/=]{32,}" -- "$file"; then
        echo "❌ WireGuard PrivateKey found in: $file"
        errors=1
    fi

    if grep -Eq "^PresharedKey=[A-Za-z0-9+/=]{32,}" -- "$file"; then
        echo "❌ WireGuard PresharedKey found in: $file"
        errors=1
    fi

    # GitHub PATs
    if grep -Eq "ghp_[A-Za-z0-9]{30,}" -- "$file"; then
        echo "❌ GitHub PAT found in: $file"
        errors=1
    fi

    if grep -Eq "github_pat_[A-Za-z0-9_]{30,}" -- "$file"; then
        echo "❌ GitHub PAT found in: $file"
        errors=1
    fi

    # Cloudflare tokens
    if grep -Eq "CF_API_[A-Z_]*=[A-Za-z0-9+/=]{24,}" -- "$file"; then
        echo "❌ Cloudflare token found in: $file"
        errors=1
    fi

    # Infomaniak tokens
    if grep -Eq "INFOMANIAK_[A-Z_]*=[A-Za-z0-9+/=]{24,}" -- "$file"; then
        echo "❌ Infomaniak token found in: $file"
        errors=1
    fi

    # password=
    if grep -Eq "^password=[^ ]" -- "$file"; then
        echo "❌ password= found in: $file"
        errors=1
    fi

    # passwd=
    if grep -q "passwd=" -- "$file"; then
        if ! grep -q "passwd=\$(" -- "$file" \
        && ! grep -q "passwd=\${" -- "$file" \
        && ! grep -q "passwd=\$[A-Za-z0-9_]" -- "$file"
        then
            echo "❌ passwd= found in: $file"
            errors=1
        fi
    fi

    # PPPoE credentials
    if grep -Eq "PPPoE.*(user|pass)" -- "$file"; then
        echo "❌ PPPoE credential found in: $file"
        errors=1
    fi

    # SOPS unencrypted blocks
    if grep -Eq "SOPS.*unencrypted" -- "$file"; then
        echo "❌ SOPS unencrypted block found in: $file"
        errors=1
    fi

    # ACME account.key references
    if grep -Eq "account\.key" -- "$file"; then
        if ! grep -Eq "/account\.key|account\.key\)" -- "$file"; then
            echo "❌ ACME account.key reference found in: $file"
            errors=1
        fi
    fi

    # Backup / temp files tracked in git
    case "$file" in
        *.bak|*.old|*.orig|*.swp|*.swo)
            echo "❌ Backup/temp file tracked in git: $file"
            errors=1
            ;;
    esac

    # dotenv secrets
    if [ "$(basename "$file")" = ".env" ]; then
        if grep -Eq "^[A-Z0-9_]+=" -- "$file"; then
            echo "❌ .env file with secrets found in: $file"
            errors=1
        fi
    fi

done <<EOF
$(git ls-files)
EOF


# ------------------------------------------------------------
# Final result
# ------------------------------------------------------------
if [ "$errors" -ne 0 ]; then
    echo "❌ Plaintext secret material detected"
    exit 1
fi

if [ "$VERBOSE" -ge 1 ]; then
	echo "✅ No secret material found"
fi
exit 0
