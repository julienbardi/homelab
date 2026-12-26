#!/usr/bin/env bash
# file-drift-verify.sh — read-only owner/group/mode/content drift check.
#
# Contract: Drift-aware verification & remediation (contracts.md) —
# verification targets MUST be side-effect free, check existence AND
# content drift vs repository source, fail loudly (non-zero) with an
# explicit actionable remediation command, and never auto-remediate.
#
# Input: a manifest (TSV, one entry per line):
#   path<TAB>owner<TAB>group<TAB>mode<TAB>sha256
#   - owner/group: numeric UID/GID, or a name resolvable via id/getent
#     (same resolution as install_file_if_changed_v3.sh).
#   - mode: octal, e.g. 0640 (leading zeros optional).
#   - sha256: expected content hash, or "-" to skip the content check
#     (metadata-only entry, e.g. generated artifacts whose content is
#     produced by wg-generate-configs.sh, not stored in the repo).
# Lines starting with '#' and blank lines are ignored.
#
# Each dimension is reported independently: a file can be content-clean
# but mode-drifted, or owner-drifted but otherwise fine. Findings are
# sorted for deterministic output.
#
# Exit codes:
#   0  every manifest entry matches (or manifest is empty)
#   1  drift found (findings printed, remediation suggested)
#   2  verification unavailable (manifest missing/unreadable, malformed
#      row, unresolvable owner/group, stat/sha256sum unavailable)
#
# Read-only: never writes, never chowns/chmods, never installs.
set -euo pipefail

MANIFEST="${1:-}"
if [ -z "$MANIFEST" ]; then
    echo "Usage: file-drift-verify.sh MANIFEST" >&2
    exit 2
fi
if [ ! -r "$MANIFEST" ]; then
    echo "❌ verification unavailable: manifest not readable: $MANIFEST" >&2
    exit 2
fi
command -v stat >/dev/null 2>&1 || { echo "❌ verification unavailable: stat not found" >&2; exit 2; }
command -v sha256sum >/dev/null 2>&1 || { echo "❌ verification unavailable: sha256sum not found" >&2; exit 2; }

# Resolve an owner/group spec to a numeric id, mirroring IFC v3:
# numeric specs pass through; names resolve via id -u / getent group.
resolve_owner() {
    case "$1" in
        ''|*[!0-9]*) id -u "$1" 2>/dev/null || true ;;
        *) printf '%s' "$1" ;;
    esac
}
resolve_group() {
    case "$1" in
        ''|*[!0-9]*) getent group "$1" 2>/dev/null | awk -F: '{print $3}' ;;
        *) printf '%s' "$1" ;;
    esac
}

# Normalize octal modes for comparison (strip leading zeros; empty -> 0).
norm_mode() {
    local m
    m="$(printf '%s' "$1" | tr -d '[:space:]' | sed 's/^0*//')"
    printf '%s' "${m:-0}"
}

FINDINGS=()
checked=0

while IFS=$'\t' read -r path owner group mode expected_sha || [ -n "$path" ]; do
    # Skip blank lines and comments.
    case "$path" in
        ''|'#'*) continue ;;
    esac
    if [ -z "$owner" ] || [ -z "$group" ] || [ -z "$mode" ] || [ -z "$expected_sha" ]; then
        echo "❌ verification unavailable: malformed manifest row (need 5 tab-separated fields): $path" >&2
        exit 2
    fi

    req_owner="$(resolve_owner "$owner")"
    req_group="$(resolve_group "$group")"
    if [ -z "$req_owner" ] || [ -z "$req_group" ]; then
        echo "❌ verification unavailable: cannot resolve owner/group '$owner'/'$group' for $path" >&2
        exit 2
    fi
    req_mode="$(norm_mode "$mode")"

    checked=$((checked + 1))

    if [ ! -e "$path" ]; then
        FINDINGS+=("missing path=$path")
        continue
    fi
    if [ -L "$path" ]; then
        FINDINGS+=("symlink path=$path (expected regular file)")
        continue
    fi

    actual_owner="$(stat -c %u "$path" 2>/dev/null || true)"
    actual_group="$(stat -c %g "$path" 2>/dev/null || true)"
    actual_mode="$(stat -c %a "$path" 2>/dev/null || true)"
    if [ -z "$actual_owner" ] || [ -z "$actual_group" ] || [ -z "$actual_mode" ]; then
        echo "❌ verification unavailable: stat failed for $path" >&2
        exit 2
    fi

    [ "$actual_owner" != "$req_owner" ] && FINDINGS+=("owner-drift path=$path expected=$req_owner actual=$actual_owner")
    [ "$actual_group" != "$req_group" ] && FINDINGS+=("group-drift path=$path expected=$req_group actual=$actual_group")
    [ "$(norm_mode "$actual_mode")" != "$req_mode" ] && FINDINGS+=("mode-drift path=$path expected=$mode actual=$actual_mode")

    if [ "$expected_sha" != "-" ]; then
        actual_sha="$(sha256sum "$path" 2>/dev/null | awk '{print $1}')"
        if [ -z "$actual_sha" ]; then
            echo "❌ verification unavailable: sha256sum failed for $path" >&2
            exit 2
        fi
        [ "$actual_sha" != "$expected_sha" ] && FINDINGS+=("content-drift path=$path expected=$expected_sha actual=$actual_sha")
    fi
done < "$MANIFEST"

if [ "${#FINDINGS[@]}" -eq 0 ]; then
    echo "♻️ File metadata matches manifest ($checked entr$( [ "$checked" -eq 1 ] && printf 'y' || printf 'ies' ))"
    exit 0
fi

printf '%s\n' "${FINDINGS[@]}" | sort | sed 's/^/❌ /'
echo "➡️ Fix with: sudo make <deploy target for the drifted path> (or re-run the producer that installed it)"
exit 1
