#!/bin/sh
# Deterministic unified-format stamp writer.
# Usage: stamp-write.sh STAMP_PATH VERSION ARTIFACT_OR_KEY
# Writes 6-field stamp: version/sha256/owner/group/perm/type
# - ARTIFACT exists on disk -> sha256 + metadata detected from it
# - otherwise -> sha256 of the key string, logical stamp (root/root/0644)
# No timestamps, no mktemp: temp file is a deterministic suffix in the
# same directory, written via /dev/shm staging when available.
set -eu

STAMP="$1"
VERSION="$2"
ARTIFACT="$3"

RUN_AS_ROOT=""
[ -x /usr/local/sbin/run-as-root.sh ] && RUN_AS_ROOT=/usr/local/sbin/run-as-root.sh

as_root() {
    if [ -n "$RUN_AS_ROOT" ]; then "$RUN_AS_ROOT" "$@"; else "$@"; fi
}

if [ -e "$ARTIFACT" ] || [ -L "$ARTIFACT" ]; then
    _SHA=$(sha256sum "$ARTIFACT" 2>/dev/null | awk '{print $1}')
    if [ -L "$ARTIFACT" ]; then
        _TYPE=symlink
    else
        _TYPE=regular
    fi
    _OWNER=$(stat -c '%U' "$ARTIFACT" 2>/dev/null || echo root)
    _GROUP=$(stat -c '%G' "$ARTIFACT" 2>/dev/null || echo root)
    _PERM=$(printf '%04d' "$(stat -c '%a' "$ARTIFACT" 2>/dev/null || echo 644)")
else
    _SHA=$(printf '%s' "$ARTIFACT" | sha256sum | awk '{print $1}')
    _TYPE=logical
    _OWNER=root
    _GROUP=root
    _PERM=0644
fi

as_root mkdir -p "$(dirname "$STAMP")"

_TMP_DIR=${TMPDIR:-/dev/shm}
[ -w "$_TMP_DIR" ] || _TMP_DIR=$(dirname "$STAMP")
_TMP="$_TMP_DIR/stamp-write.$$"

{
    printf 'version=%s\n' "$VERSION"
    printf 'sha256=%s\n' "$_SHA"
    printf 'owner=%s\n' "$_OWNER"
    printf 'group=%s\n' "$_GROUP"
    printf 'perm=%s\n' "$_PERM"
    printf 'type=%s\n' "$_TYPE"
} > "$_TMP"

as_root install -m 0644 -o root -g root "$_TMP" "$STAMP"
rm -f "$_TMP"
