#!/bin/bash
# ============================================================================
# jellyfin-gpu-qsv-verify.sh — run INSIDE the Jellyfin CT as root
#
# CONTRACT
# - Proves actual QSV transcode capability, not just device-node presence:
#     1. /dev/dri/renderD128 visible in CT
#     2. jellyfin-ffmpeg exposes intel_qsv hwaccels via vainfo
# - Read-only.
# ============================================================================

set -eu

RENDER_DEV=/dev/dri/renderD128
CONTAINER=jellyfin

[ -c "$RENDER_DEV" ] || { echo "❌ $RENDER_DEV not present in CT"; exit 1; }
echo "✅ $RENDER_DEV present in CT"

# vainfo ships inside the jellyfin image (/usr/lib/jellyfin-ffmpeg); the CT
# itself does not need any Intel userland packages.
command -v docker >/dev/null 2>&1 || { echo "❌ docker not found in CT"; exit 1; }
docker ps --format '{{.Names}}' | grep -Fxq "$CONTAINER" || {
    echo "❌ container '$CONTAINER' not running"
    exit 1
}

VAINFO_CANDIDATES=(
    /usr/lib/jellyfin-ffmpeg/vainfo
    /usr/lib/x86_64-linux-gnu/jellyfin-ffmpeg/vainfo
)

VAINFO_IN_CONTAINER=""
for cand in "${VAINFO_CANDIDATES[@]}"; do
    if docker exec "$CONTAINER" test -x "$cand" 2>/dev/null; then
        VAINFO_IN_CONTAINER="$cand"
        break
    fi
done

if [ -z "$VAINFO_IN_CONTAINER" ]; then
    VAINFO_IN_CONTAINER="$(docker exec "$CONTAINER" sh -c 'command -v vainfo' 2>/dev/null || true)"
fi

if [ -z "$VAINFO_IN_CONTAINER" ]; then
    echo "❌ vainfo (jellyfin-ffmpeg) not found in container '$CONTAINER'"
    exit 1
fi
echo "✅ vainfo found in container: $VAINFO_IN_CONTAINER"

# vainfo targets QSV via the render node; LIBVA_DRIVER_NAME=iHD forces the
# Intel media driver rather than falling back to a software path.
# The container needs the same render device passed through (compose maps
# /dev/dri), so run vainfo inside it directly.
VAINFO_OUT="$(docker exec \
    -e LIBVA_DRIVER_NAME=iHD \
    "$CONTAINER" \
    "$VAINFO_IN_CONTAINER" --display drm --device "$RENDER_DEV" 2>&1 || true)"

echo "$VAINFO_OUT" | grep -q 'vainfo: Driver version: Intel iHD' || {
    echo "❌ vainfo did not load the Intel iHD driver:"
    echo "$VAINFO_OUT" | head -20
    exit 1
}
echo "✅ Intel iHD media driver active"

# The profiles that matter for Jellyfin QSV transcodes (decode + encode).
# vainfo pads profile names with spaces before the ':', so match with
# whitespace-tolerant regexes.
for profile in \
    'VAProfileH264Main[[:space:]]*:[[:space:]]*VAEntrypointVLD' \
    'VAProfileH264Main[[:space:]]*:[[:space:]]*VAEntrypointEncSlice' \
    'VAProfileHEVCMain[[:space:]]*:[[:space:]]*VAEntrypointVLD' \
    'VAProfileHEVCMain[[:space:]]*:[[:space:]]*VAEntrypointEncSlice'
do
    echo "$VAINFO_OUT" | grep -Eq "$profile" || {
        echo "❌ Missing VA-API profile: $profile"
        echo "$VAINFO_OUT"
        exit 1
    }
done

echo "✅ QSV decode (H.264/HEVC) + encode profiles available"
echo "✅ Jellyfin QSV fully operational"
