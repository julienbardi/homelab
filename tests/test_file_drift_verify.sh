#!/usr/bin/env bash
# Stubbed tests for scripts/file-drift-verify.sh.
# Uses the real current user's uid/gid (no root needed): fixtures are
# created with install -m and chown only when running as root; owner
# drift is simulated by expecting a different numeric uid.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERIFY="$SCRIPT_DIR/scripts/file-drift-verify.sh"

PASS=0; FAIL=0
check() {
    local desc="$1"; shift
    if "$@" >/dev/null 2>&1; then
        echo "✅ $desc"; PASS=$((PASS + 1))
    else
        echo "❌ $desc"; FAIL=$((FAIL + 1))
    fi
}
check_rc() { # desc expected_rc command...
    local desc="$1" want="$2"; shift 2
    local rc=0; "$@" >/dev/null 2>&1 || rc=$?
    if [ "$rc" -eq "$want" ]; then echo "✅ $desc"; PASS=$((PASS + 1));
    else echo "❌ $desc (want rc=$want, got rc=$rc)"; FAIL=$((FAIL + 1)); fi
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

UID_N="$(id -u)"; GID_N="$(id -g)"
OTHER_UID=$((UID_N + 1000))

# Fixture files with known metadata.
printf 'hello\n' > "$TMP/good.src"
install -m 0640 "$TMP/good.src" "$TMP/good.txt"
printf 'secret\n' > "$TMP/secret.src"
install -m 0600 "$TMP/secret.src" "$TMP/secret.txt"
printf 'badmode\n' > "$TMP/badmode.src"
install -m 0644 "$TMP/badmode.src" "$TMP/badmode.txt"
printf 'content\n' > "$TMP/content.src"
install -m 0644 "$TMP/content.src" "$TMP/content.txt"
ln -s "$TMP/good.txt" "$TMP/link.txt"

GOOD_SHA="$(sha256sum "$TMP/good.txt" | awk '{print $1}')"
WRONG_SHA="0000000000000000000000000000000000000000000000000000000000000000"

# Manifest: good (content+metadata), metadata-only, mode drift,
# content drift, missing, symlink.
{
    printf '%s\t%s\t%s\t0640\t%s\n' "$TMP/good.txt" "$UID_N" "$GID_N" "$GOOD_SHA"
    printf '%s\t%s\t%s\t0600\t-\n' "$TMP/secret.txt" "$UID_N" "$GID_N"
    printf '%s\t%s\t%s\t0600\t-\n' "$TMP/badmode.txt" "$UID_N" "$GID_N"
    printf '%s\t%s\t%s\t0644\t%s\n' "$TMP/content.txt" "$UID_N" "$GID_N" "$WRONG_SHA"
    printf '%s\t%s\t%s\t0644\t-\n' "$TMP/missing.txt" "$UID_N" "$GID_N"
    printf '%s\t%s\t%s\t0644\t-\n' "$TMP/link.txt" "$UID_N" "$GID_N"
} > "$TMP/manifest.tsv"

# Clean manifest: only the two conforming entries.
{
    printf '%s\t%s\t%s\t0640\t%s\n' "$TMP/good.txt" "$UID_N" "$GID_N" "$GOOD_SHA"
    printf '%s\t%s\t%s\t0600\t-\n' "$TMP/secret.txt" "$UID_N" "$GID_N"
} > "$TMP/clean.tsv"

# Owner-drift manifest: expect a uid the file does not have.
printf '%s\t%s\t%s\t0640\t-\n' "$TMP/good.txt" "$OTHER_UID" "$GID_N" > "$TMP/owner.tsv"

# Group-drift manifest: expect a gid the file does not have.
printf '%s\t%s\t%s\t0640\t-\n' "$TMP/good.txt" "$UID_N" "$((GID_N + 1000))" > "$TMP/group.tsv"

# Malformed manifest: only 3 fields.
printf '%s\t%s\t%s\n' "$TMP/good.txt" "$UID_N" "$GID_N" > "$TMP/malformed.tsv"

# Unresolvable owner.
printf '%s\tno-such-user-xyz\t%s\t0640\t-\n' "$TMP/good.txt" "$GID_N" > "$TMP/badowner.tsv"

# Empty manifest (comments only).
printf '# nothing here\n\n' > "$TMP/empty.tsv"

check_rc "clean manifest exits 0" 0 "$VERIFY" "$TMP/clean.tsv"
check_rc "drift manifest exits 1" 1 "$VERIFY" "$TMP/manifest.tsv"
# shellcheck disable=SC2016
check "mode drift reported" bash -c '"$1" "$2" 2>&1 | grep -q "mode-drift.*badmode.txt"' _ "$VERIFY" "$TMP/manifest.tsv"
# shellcheck disable=SC2016
check "content drift reported" bash -c '"$1" "$2" 2>&1 | grep -q "content-drift.*content.txt"' _ "$VERIFY" "$TMP/manifest.tsv"
# shellcheck disable=SC2016
check "missing reported" bash -c '"$1" "$2" 2>&1 | grep -q "missing.*missing.txt"' _ "$VERIFY" "$TMP/manifest.tsv"
# shellcheck disable=SC2016
check "symlink reported" bash -c '"$1" "$2" 2>&1 | grep -q "symlink.*link.txt"' _ "$VERIFY" "$TMP/manifest.tsv"
# shellcheck disable=SC2016
check "conforming files not flagged" bash -c '! "$1" "$2" 2>&1 | grep -qE "good.txt|secret.txt"' _ "$VERIFY" "$TMP/manifest.tsv"
check_rc "owner drift exits 1" 1 "$VERIFY" "$TMP/owner.tsv"
# shellcheck disable=SC2016
check "owner drift reported" bash -c '"$1" "$2" 2>&1 | grep -q "owner-drift.*good.txt"' _ "$VERIFY" "$TMP/owner.tsv"
check_rc "group drift exits 1" 1 "$VERIFY" "$TMP/group.tsv"
# shellcheck disable=SC2016
check "group drift reported" bash -c '"$1" "$2" 2>&1 | grep -q "group-drift.*good.txt"' _ "$VERIFY" "$TMP/group.tsv"
check_rc "missing manifest exits 2" 2 "$VERIFY" "$TMP/does-not-exist.tsv"
check_rc "no argument exits 2" 2 "$VERIFY"
check_rc "malformed row exits 2" 2 "$VERIFY" "$TMP/malformed.tsv"
check_rc "unresolvable owner exits 2" 2 "$VERIFY" "$TMP/badowner.tsv"
check_rc "empty manifest exits 0" 0 "$VERIFY" "$TMP/empty.tsv"

# Read-only: fixture metadata and content unchanged after a drift run.
BEFORE="$(stat -c '%u %g %a' "$TMP/badmode.txt") $(sha256sum "$TMP/badmode.txt" | awk '{print $1}')"
"$VERIFY" "$TMP/manifest.tsv" >/dev/null 2>&1 || true
AFTER="$(stat -c '%u %g %a' "$TMP/badmode.txt") $(sha256sum "$TMP/badmode.txt" | awk '{print $1}')"
check "verification is read-only" test "$BEFORE" = "$AFTER"

echo "---"
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
