#!/bin/bash
# ============================================================================
# jellyfin-transcode-verify.sh — run INSIDE the Jellyfin CT as root
#
# CONTRACT
# - Proves actual QSV transcode pipelines work end-to-end:
#     1. h264_qsv encode via jellyfin-ffmpeg inside the container
#     2. hevc_qsv encode likewise
# - Uses lavfi testsrc: no media files needed, read-only otherwise.
# ============================================================================

set -eu

CONTAINER=jellyfin
FFMPEG=/usr/lib/jellyfin-ffmpeg/ffmpeg

command -v docker >/dev/null 2>&1 || { echo "❌ docker not found in CT"; exit 1; }
docker ps --format '{{.Names}}' | grep -Fxq "$CONTAINER" || {
    echo "❌ container '$CONTAINER' not running"
    exit 1
}

docker exec "$CONTAINER" test -x "$FFMPEG" 2>/dev/null || {
    echo "❌ $FFMPEG not found in container '$CONTAINER'"
    exit 1
}

for codec in h264_qsv hevc_qsv; do
    if output=$(docker exec "$CONTAINER" "$FFMPEG" -hide_banner -loglevel error \
        -init_hw_device qsv=hw -filter_hw_device hw \
        -f lavfi -i testsrc=duration=2:size=1280x720:rate=30 \
        -vf format=nv12,hwupload=extra_hw_frames=16,scale_qsv=w=640:h=360 \
        -c:v "$codec" -f null - 2>&1); then
        echo "✅ $codec encode pipeline operational"
    else
        status=$?
        echo "❌ $codec encode pipeline failed"
        printf '%s\n' "$output"
        exit "$status"
    fi
done

echo "✅ Jellyfin QSV transcode verified (h264 + hevc)"
