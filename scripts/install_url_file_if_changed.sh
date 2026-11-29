#!/bin/sh
# install_url_file_if_changed.sh
set -eu
: "${INSTALL_FILE_IF_CHANGED:?INSTALL_FILE_IF_CHANGED not set}"
export LC_ALL=C

die() {
    echo "ERROR: $*" >&2; exit 1
}

require_cmd() {
    command -v "$1" >/dev/null 2>&1 || die "$1 not found"
}

require_executable() {
    [ -x "$1" ] || die "required executable missing or not executable: $1"
}

usage() {
	if [ "$#" -gt 0 ]; then
		printf 'ERROR: %s\n' "$1" >&2
	fi

	printf 'Usage: %s [-q] URL DST OWNER GROUP MODE [EXPECTED_SHA256] [VALIDATOR]\n' "$0" >&2
	exit 2
}

QUIET=0

# Parse optional flags
while [ $# -gt 0 ]; do
    case "$1" in
    -q|--quiet)
        QUIET=1
        shift
        ;;
    --)
        shift
        break
        ;;
    -*)
        usage "unknown option: $1"
        ;;
    *)
        break
        ;;
    esac
done

case "$#" in
    5|6|7)
        ;;
    *)
        usage
        ;;
esac

URL="$1"
DST="$2"
OWNER="$3"
GROUP="$4"
MODE="$5"
EXPECTED_SHA256="${6:-}"
VALIDATOR="${7:-none}"

require_cmd curl
require_cmd sha256sum
require_cmd mktemp
require_cmd awk

require_executable "$INSTALL_FILE_IF_CHANGED"

: "${URL:?URL not set}"
: "${DST:?DST not set}"
: "${OWNER:?OWNER not set}"
: "${GROUP:?GROUP not set}"
: "${MODE:?MODE not set}"

case "$URL" in
    http://*|https://*) ;;
    *) die "URL must be http or https" ;;
esac

TMPDIR="${TMPDIR:-/run}"
WORKDIR="$(mktemp -d "${TMPDIR}/ifc.XXXXXX")"
trap 'rm -rf "$WORKDIR"' EXIT

TMPFILE="$WORKDIR/asset"

# Download fresh copy
if ! curl --fail --location --silent --show-error --output "$TMPFILE" "$URL"; then
  die "download failed for $URL"
fi

case "$VALIDATOR" in
	none)
		;;
	root-hints)
		grep -q 'NS.*A\.ROOT-SERVERS\.NET\.' "$TMPFILE" || \
			die "validator failed"
		;;
	*)
		die "unsupported validator: $VALIDATOR"
		;;
esac

# Compute downloaded file sha256 once
DL_SUM="$(sha256sum "$TMPFILE" | awk '{print $1}')"

# Optional pinned checksum verification
if [ -n "$EXPECTED_SHA256" ]; then
  if [ "$DL_SUM" != "$EXPECTED_SHA256" ]; then
    echo "ERROR: downloaded asset sha256 mismatch" >&2
    echo "  expected: $EXPECTED_SHA256" >&2
    echo "  actual:   $DL_SUM" >&2
    exit 1
  fi
fi


if [ "$QUIET" -eq 1 ]; then
    exec "$INSTALL_FILE_IF_CHANGED" \
        -q \
        "" "" "$TMPFILE" \
        "" "" "$DST" \
        "$OWNER" "$GROUP" "$MODE"
else
    exec "$INSTALL_FILE_IF_CHANGED" \
        "" "" "$TMPFILE" \
        "" "" "$DST" \
        "$OWNER" "$GROUP" "$MODE"
fi
