#!/bin/sh
# install_github_asset.sh URL DEST SHA256 STAMP TOOL_LABEL
# -----------------------------------------------------------------------------
# Safe, idempotent, and deterministic GitHub asset downloader and installer.
# BusyBox-compatible, preserves strict permission and argument contracts.
# -----------------------------------------------------------------------------
set -eu

URL="$1"
DEST="$2"
SHA256_EXPECTED="$3"
SHA256_EXPECTED="${SHA256_EXPECTED#sha256:}"
STAMP="$4"
TOOL_LABEL="${5:-$(basename "$DEST")}"

INSTALL_FILE_IF_CHANGED="${INSTALL_FILE_IF_CHANGED:-}"
[ -n "$INSTALL_FILE_IF_CHANGED" ] || {
	echo "❌ INSTALL_FILE_IF_CHANGED not set" >&2
	exit "${INSTALL_IF_CHANGED_EXIT_ERROR}"
}

BASENAME="$(basename "$DEST")"

# ------------------------------------------------------------
# Detect asset container type
# ------------------------------------------------------------
case "$URL" in
    *.tar.gz|*.tgz) TYPE="tar" ;;
    *.zip)          TYPE="zip" ;;
    *.deb)          TYPE="deb" ;;
    *)              TYPE="raw" ;;
esac

# ------------------------------------------------------------
# Convergence decisions belong exclusively to
# install_file_if_changed_v3.sh.
#
# Do NOT short-circuit based on content hash here.
#
# IFCv3 validates:
#
#   - content
#   - owner
#   - group
#   - mode
#
# before declaring convergence.
#
# This allows ownership and permission drift to be repaired
# even when binary contents are already correct.
#
# Example:
#
#   chown nobody:nogroup /usr/local/bin/headscale
#
# must be repaired during the next converge run even when the
# SHA256 of the binary matches the expected release artifact.
# ------------------------------------------------------------

# Ensure target system directories exist cleanly
mkdir -p "$(dirname "$DEST")"

TMP_ASSET=""
WORK=""
LIST_FILE=""

cleanup() {
    set +e
    [ -n "$TMP_ASSET" ] && [ -f "$TMP_ASSET" ] && rm -f "$TMP_ASSET" || true
    [ -n "$LIST_FILE" ] && [ -f "$LIST_FILE" ] && rm -f "$LIST_FILE" || true
    [ -n "$WORK" ] && [ -d "$WORK" ] && rm -rf "$WORK" || true
}
trap cleanup EXIT

# ------------------------------------------------------------
# Download asset securely to transient file (WAN execution)
# ------------------------------------------------------------
TMP_ASSET="$(mktemp 2>/dev/null || mktemp -t 'asset')"
curl -fsSL \
    --connect-timeout 5 \
    --max-time 30 \
    --retry 3 \
    --retry-delay 1 \
    "$URL" -o "$TMP_ASSET"

# ------------------------------------------------------------
# Verify SHA256 integrity of the downloaded payload
# ------------------------------------------------------------
ACTUAL="$(sha256sum "$TMP_ASSET" | awk '{print $1}')"
if [ "$ACTUAL" != "$SHA256_EXPECTED" ]; then
    echo "ERROR: sha256 mismatch" >&2
    echo "  expected: $SHA256_EXPECTED" >&2
    echo "  actual:   $ACTUAL" >&2
    exit 1
fi

# ------------------------------------------------------------
# Handle raw binary installation directly via atomic transaction
# ------------------------------------------------------------
if [ "$TYPE" = "raw" ]; then
	RC=0
	"$INSTALL_FILE_IF_CHANGED" -q \
	"" "" "$TMP_ASSET" \
	"" "" "$DEST" \
	root root 0755 || RC=$?

	case "$RC" in
		"${INSTALL_IF_CHANGED_EXIT_UNCHANGED}") exit "$RC";;
		"${INSTALL_IF_CHANGED_EXIT_CHANGED}")
			touch "$STAMP"
			[ "${VERBOSE:-0}" -ge 1 ] && \
				echo "🚀 Installed raw binary: $DEST"

			exit "${INSTALL_IF_CHANGED_EXIT_UNCHANGED:-0}";;

		*) exit "$RC"
	;;
	esac
fi

# ------------------------------------------------------------
# Extract archive into isolated temporary workspace
# ------------------------------------------------------------
WORK="$(mktemp -d 2>/dev/null || mktemp -d -t 'work')"

if [ "$TYPE" = "tar" ]; then
    tar -xzf "$TMP_ASSET" -C "$WORK"
elif [ "$TYPE" = "zip" ]; then
    unzip -q "$TMP_ASSET" -d "$WORK"
elif [ "$TYPE" = "deb" ]; then
    dpkg-deb -x "$TMP_ASSET" "$WORK" >/dev/null
fi

# ------------------------------------------------------------
# Strict binary discovery
# ------------------------------------------------------------
MATCHES=""
COUNT=0
LIST_FILE="$(mktemp 2>/dev/null || mktemp -t 'list')"

find "$WORK" -type f -name "$BASENAME" 2>/dev/null > "$LIST_FILE"

while IFS= read -r FILE; do
    [ -z "$FILE" ] && continue
    case "$FILE" in
        *__MACOSX*|*/.*) continue ;;
    esac
    MATCHES="$FILE"
    COUNT=$((COUNT + 1))
done < "$LIST_FILE"

if [ "$COUNT" -eq 0 ]; then
    echo "ERROR: no file named '$BASENAME' found in asset" >&2
    exit 1
fi

if [ "$COUNT" -gt 1 ]; then
    echo "ERROR: multiple entries named '$BASENAME' found in asset" >&2
    exit 1
fi

# ------------------------------------------------------------
# Install discovered binary safely via transactional move
# ------------------------------------------------------------
RC=0

"$INSTALL_FILE_IF_CHANGED" -q "" "" "$MATCHES" "" "" "$DEST" root root 0755 || RC=$?

case "$RC" in
	"${INSTALL_IF_CHANGED_EXIT_UNCHANGED}") exit "$RC";;
	"${INSTALL_IF_CHANGED_EXIT_CHANGED}") touch "$STAMP";
		[ "${VERBOSE:-0}" -ge 1 ] && echo "🚀 Installed/updated $DEST";exit "$RC";;
	*) exit "$RC";;
esac