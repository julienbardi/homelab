#!/bin/bash
# /usr/local/bin/certs-deploy.sh
set -euo pipefail

# shellcheck disable=SC2034
SCRIPT_NAME=""
COMMON="/usr/local/bin/common.sh"
[[ -f "$COMMON" ]] || { echo "❌ Error: $COMMON not found" >&2; exit 1; }
# shellcheck source=common.sh
# shellcheck disable=SC1091
source "$COMMON"

# Constants
CA_PUB="/etc/ssl/certs/homelab_bardi_CA.pem"
CANON_CA="/var/lib/ssl/canonical/ca.cer"
CADDY_CA="/etc/ssl/caddy/homelab_bardi_CA.pem"

# ACME_HOME, DOMAIN, SSL paths already loaded by common.sh

# Caddy Target Paths
CADDY_CERT_DIR="/etc/ssl/caddy"
CADDY_CERT="$CADDY_CERT_DIR/$DOMAIN.cer"
CADDY_KEY="$CADDY_CERT_DIR/$DOMAIN.key"

# 1. Environment Hardening
if [ -d "$ACME_HOME" ]; then
    if [ "${VERBOSE:-0}" -ge 1 ]; then
        echo "🔧 Hardening ACME permissions at $ACME_HOME"
    fi
    {
        find "$ACME_HOME" -type f -exec chmod 640 {} \;
        chmod 750 "$ACME_HOME"
    } || {
        echo "⚠️  ACME permission adjustment failed (non-fatal)"
    }
fi

# 2. Synchronization Logic
require_file "$CA_PUB"
ANY_CHANGED=0

# Sync CA Public Certs
install_files_if_changed_v3 ANY_CHANGED \
    "" "22" "$CA_PUB"   "" "22" "$CANON_CA" "root" "root" "0644" \
    "" "22" "$CANON_CA" "" "22" "$CADDY_CA" "root" "root" "0644"

# Sync Site Certificates (Pushing ECC certs to Caddy)
SRC_DIR="$ACME_HOME/${DOMAIN}_ecc"
if [ -d "$SRC_DIR" ]; then
    if [ "${VERBOSE:-0}" -ge 1 ]; then
        log "📦 Deploying $DOMAIN ECC certificates to $CADDY_CERT_DIR"
    fi
    mkdir -p "$CADDY_CERT_DIR"

    # We use fullchain.cer for Caddy to ensure the intermediate is provided
    install_files_if_changed_v3 ANY_CHANGED \
        "" "22" "$SRC_DIR/fullchain.cer" "" "22" "$CADDY_CERT" "root" "root" "0644" \
        "" "22" "$SRC_DIR/$DOMAIN.key"   "" "22" "$CADDY_KEY"  "root" "root" "0600"
fi

# 3. Service Reload
if [[ "$ANY_CHANGED" -eq 1 ]]; then
    if [ "${VERBOSE:-0}" -ge 1 ]; then
        log "✅ Certificates updated and deployed"
    fi
    if systemctl is-active --quiet caddy; then
        log "🔄 Reloading Caddy..."
        systemctl reload caddy
    fi
else
    if [ "${VERBOSE:-0}" -ge 1 ]; then
        log "ℹ️ All certificates already up-to-date"
    fi
fi