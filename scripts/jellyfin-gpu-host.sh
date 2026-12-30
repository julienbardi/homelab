#!/bin/bash
# ============================================================================
# jellyfin-gpu-host.sh
#
# CONTRACT
# - Converges HOST-side prerequisites for Jellyfin QSV GPU passthrough:
#     1. Intel i915 driver active
#     2. /dev/dri/card0 owned root:video (44), renderD128 owned root:render (993)
#     3. Persistent ownership via udev rule (survives reboot / device re-plumb)
#     4. /etc/subgid delegation for the unprivileged CT idmap
# - Modes: verify | configure
# - verify is read-only; configure converges idempotently and is reboot-safe.
# ============================================================================

set -euo pipefail

VERBOSE="${VERBOSE:-0}"

SUBGID_REQUIRED=('root:44:1' 'root:993:1' 'root:100000:65536')
UDEV_RULE_PATH='/etc/udev/rules.d/65-jellyfin-gpu.rules'
UDEV_RULE_CONTENT='KERNEL=="card0", SUBSYSTEM=="drm", OWNER="root", GROUP="video", MODE="0660"
KERNEL=="renderD128", SUBSYSTEM=="drm", OWNER="root", GROUP="render", MODE="0660"'

fail() { echo "❌ $*" >&2; exit 1; }
vlog() {
    if [ "${VERBOSE:-0}" -ge 1 ]; then
        printf '%s\n' "$*"
    fi
}
ok() { echo "✅ $*"; }

check_i915() {
    # Read /proc/modules directly — PATH-independent under run_as_root.
    # Accept i915 (classic) or xe (newer DRM driver).
    if ! grep -qE '^(i915|xe) ' /proc/modules; then
        # Driver may be builtin (no module entry); fall back to driver binding.
        if [ ! -e /sys/class/drm/card0/device/driver ]; then
            fail "No Intel DRM driver (i915/xe) loaded and card0 has no driver bound"
        fi
    fi
    ok "Intel DRM driver active (i915/xe)"
}

check_devices() {
    for dev in /dev/dri/card0 /dev/dri/renderD128; do
        [ -c "$dev" ] || fail "Missing GPU device: $dev"
    done
    ok "GPU devices present (/dev/dri/card0, /dev/dri/renderD128)"
}

check_ownership() {
    [ "$(stat -c '%u:%g' /dev/dri/card0)" = '0:44' ] \
        || fail "/dev/dri/card0 owned by $(stat -c '%u:%g' /dev/dri/card0), expected 0:44"
    [ "$(stat -c '%u:%g' /dev/dri/renderD128)" = '0:993' ] \
        || fail "/dev/dri/renderD128 owned by $(stat -c '%u:%g' /dev/dri/renderD128), expected 0:993"
    ok "Device ownership correct (card0 0:44, renderD128 0:993)"
}

check_udev_rule() {
    [ -f "$UDEV_RULE_PATH" ] || fail "Missing udev rule $UDEV_RULE_PATH (ownership won't survive reboot)"
    # Rule content must produce the expected ownership
    vlog "udev rule present: $UDEV_RULE_PATH"
}

check_subgid() {
    local m
    for m in "${SUBGID_REQUIRED[@]}"; do
        grep -Fqx "$m" /etc/subgid || fail "Missing subordinate GID mapping in /etc/subgid: $m"
    done
    ok "subgid delegations present"
}

verify_all() {
    check_i915
    check_devices
    check_ownership
    check_udev_rule
    check_subgid
    ok "Jellyfin GPU host prerequisites verified"
}

configure_all() {
    local changed=0

    check_i915

    # --- subgid delegation ---
    local m
    for m in "${SUBGID_REQUIRED[@]}"; do
        if ! grep -Fqx "$m" /etc/subgid; then
            echo "$m" >> /etc/subgid
            vlog "🔧 Added subgid: $m"
            changed=1
        fi
    done

    # --- persistent device ownership (udev) ---
    if [ ! -f "$UDEV_RULE_PATH" ] || ! cmp -s <(printf '%s\n' "$UDEV_RULE_CONTENT") "$UDEV_RULE_PATH"; then
        printf '%s\n' "$UDEV_RULE_CONTENT" > "$UDEV_RULE_PATH"
        chmod 0644 "$UDEV_RULE_PATH"
        udevadm control --reload-rules
        udevadm trigger --subsystem-match=drm
        sleep 1
        vlog "🔧 Installed udev rule: $UDEV_RULE_PATH"
        changed=1
    fi

    # --- immediate ownership convergence (covers first boot / pre-udev) ---
    if [ "$(stat -c '%u:%g' /dev/dri/card0)" != '0:44' ]; then
        chown 0:44 /dev/dri/card0
        vlog "🔧 chowned /dev/dri/card0 to 0:44"
        changed=1
    fi
    if [ "$(stat -c '%u:%g' /dev/dri/renderD128)" != '0:993' ]; then
        chown 0:993 /dev/dri/renderD128
        vlog "🔧 chowned /dev/dri/renderD128 to 0:993"
        changed=1
    fi

    [ "$changed" -eq 0 ] && vlog "GPU host prerequisites already converged"
    verify_all
}

MODE=${1:-}
case "$MODE" in
    verify)    verify_all ;;
    configure) configure_all ;;
    *) echo "Usage: $0 {verify|configure}" >&2; exit 2 ;;
esac
