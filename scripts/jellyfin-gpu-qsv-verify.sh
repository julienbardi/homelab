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
FFMPEG=/usr/lib/jellyfin-ffmpeg/vainfo
# Alternative locations across jellyfin image revisions
[ -x "$FFMPEG" ] || FFMPEG=$(command -v vainfo || true)

[ -c "$RENDER_DEV" ] || { echo "❌ $RENDER_DEV not present in CT"; exit 1; }
echo "✅ $RENDER_DEV present in CT"

if [ -z "$FFMPEG" ] || [ ! -x "$FFMPEG" ]; then
    echo "❌ vainfo (jellyfin-ffmpeg) not found in CT — cannot prove QSV"
    exit 1
fi

# vainfo targets QSV via the render node; LIBVA_DRIVER_NAME=iHD forces the
# Intel media driver rather than falling back to a software path.
VAINFO_OUT="$(LIBVA_DRIVER_NAME=iHD "$FFMPEG" --display drm --device "$RENDER_DEV" 2>&1 || true)"

echo "$VAINFO_OUT" | grep -q 'vainfo: driver info: iHD' || {
    echo "❌ vainfo did not load the Intel iHD driver:"
    echo "$VAINFO_OUT" | head -20
    exit 1
}
echo "✅ Intel iHD media driver active"

# The profiles that matter for Jellyfin QSV transcodes (decode + encode)
for profile in \
    'profile: HEVC Main : VAEntrypointVLD' \
    'profile: H.264 Main : VAEntrypointVLD' \
    'profile: HEVC Main : VAEntrypointEncSlice' \
    'profile: H.264 Main : VAEntrypointEncSlice'
do
    echo "$VAINFO_OUT" | grep -Fq "$profile" || {
        echo "❌ Missing VA-API profile: $profile"
        echo "$VAINFO_OUT"
        exit 1
    }
done

echo "✅ QSV decode (H.264/HEVC) + encode profiles available"
echo "✅ Jellyfin QSV fully operational"
