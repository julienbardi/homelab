#!/bin/sh
# Deterministic unified-format stamp fastpath check.
# Usage: stamp-fastpath.sh STAMP_PATH VERSION ARTIFACT_OR_KEY
# Exit 0 iff every stamped field (version, sha256, owner, group, perm,
# type) matches the artifact on disk. Read-only.
set -eu

STAMP="$1"
VERSION="$2"
ARTIFACT="$3"

[ -f "$STAMP" ] || exit 1

if [ -e "$ARTIFACT" ] || [ -L "$ARTIFACT" ]; then
    _EX_SHA=$(sha256sum "$ARTIFACT" 2>/dev/null | awk '{print $1}')
    if [ -L "$ARTIFACT" ]; then
        _EX_TYPE=symlink
    else
        _EX_TYPE=regular
    fi
    _EX_OWNER=$(stat -c '%U' "$ARTIFACT" 2>/dev/null || echo root)
    _EX_GROUP=$(stat -c '%G' "$ARTIFACT" 2>/dev/null || echo root)
    _EX_PERM=$(printf '%04d' "$(stat -c '%a' "$ARTIFACT" 2>/dev/null || echo 644)")
else
    _EX_SHA=$(printf '%s' "$ARTIFACT" | sha256sum | awk '{print $1}')
    _EX_TYPE=logical
    _EX_OWNER=root
    _EX_GROUP=root
    _EX_PERM=0644
fi

get_field() {
    grep "^$1=" "$STAMP" 2>/dev/null | head -n1 | cut -d= -f2-
}

[ "$(get_field version)" = "$VERSION" ] || exit 1
[ "$(get_field sha256)" = "$_EX_SHA" ] || exit 1
[ "$(get_field owner)" = "$_EX_OWNER" ] || exit 1
[ "$(get_field group)" = "$_EX_GROUP" ] || exit 1
[ "$(get_field perm)" = "$_EX_PERM" ] || exit 1
[ "$(get_field type)" = "$_EX_TYPE" ] || exit 1
exit 0
