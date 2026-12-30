#!/bin/sh
# install_github_asset.sh URL DEST SHA256 STAMP
# -----------------------------------------------------------------------------
# Safe, idempotent, and deterministic GitHub asset downloader and installer.
# BusyBox-compatible, preserves strict permission and argument contracts.
# -----------------------------------------------------------------------------
set -eu
# Progress/detail output: suppressed unless VERBOSE=1 (shell-side $(VLOG)).
vlog() {
	if [ "${VERBOSE:-0}" -ge 1 ]; then
		printf '%s\n' "$*"
	fi
}

URL="$1"
DEST="$2"
SHA256_EXPECTED="$3"
SHA256_EXPECTED="${SHA256_EXPECTED#sha256:}"
STAMP="$4"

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

# shellcheck disable=SC2317,SC2329
cleanup() {
	set +e

	if [ -n "$TMP_ASSET" ] && [ -f "$TMP_ASSET" ]; then
		rm -f "$TMP_ASSET"
	fi

	if [ -n "$LIST_FILE" ] && [ -f "$LIST_FILE" ]; then
		rm -f "$LIST_FILE"
	fi

	if [ -n "$WORK" ] && [ -d "$WORK" ]; then
		rm -rf "$WORK"
	fi
}
trap cleanup EXIT

# ------------------------------------------------------------
# Download asset securely to transient file (WAN execution)
# ------------------------------------------------------------
TMP_ASSET="$(mktemp 2>/dev/null || mktemp -t 'asset')"
if ! curl -fsSL \
    --connect-timeout 5 \
    --max-time 30 \
    --retry 3 \
    --retry-delay 1 \
    "$URL" -o "$TMP_ASSET"; then
    # Tolerate a download failure only when the installed binary is
    # already exactly the expected artifact. Convergence (owner,
    # group, mode) is still handled by install_file_if_changed_v3.sh
    # on the next successful run; this keeps a transient DNS/WAN
    # outage from failing the whole converge.
    if [ -f "$DEST" ] && \
        [ "$(sha256sum "$DEST" 2>/dev/null | awk '{print $1}')" = "$SHA256_EXPECTED" ]; then
        echo "⚠️ Download failed for $URL; existing $DEST already matches expected SHA256, keeping it" >&2
        exit "${INSTALL_IF_CHANGED_EXIT_UNCHANGED:-0}"
    fi
    echo "❌ Download failed for $URL" >&2
    exit 1
fi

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
			mkdir -p "$(dirname "$STAMP")"
			touch "$STAMP"
			vlog "🚀 Installed raw binary: $DEST"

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
	"${INSTALL_IF_CHANGED_EXIT_CHANGED}") mkdir -p "$(dirname "$STAMP")"; touch "$STAMP";
		vlog "🚀 Installed/updated $DEST";exit "$RC";;
	*) exit "$RC";;
esac