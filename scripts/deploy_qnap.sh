#!/bin/sh
#
# deploy_qnap.sh
#
# Idempotent QNAP certificate deployment
#

set -eu

HOST="${1:?Missing QNAP hostname}"
CERT_DIR="${2:-/var/lib/ssl/canonical}"

FULLCHAIN="${CERT_DIR}/fullchain_rsa.pem"
PRIVKEY="${CERT_DIR}/privkey_rsa.pem"

SSH_USER="${QNAP_USER:-admin}"
SSH_PORT="${QNAP_PORT:-2222}"

QNAP_SNI="${QNAP_SNI:-qnap.${LAN_DOMAIN:-lan.bardi.ch}}"

COOKIE_TMP="$(mktemp)"
TMPDIR="$(mktemp -d)"
trap 'rm -f "$COOKIE_TMP"; rm -rf "$TMPDIR"' EXIT

log() {
    echo "$1"
}

PEM="$TMPDIR/stunnel.pem"

if [ "${VERBOSE:-0}" -ge 1 ]; then
    log "📁 [qnap] Building QNAP certificate bundle..."
fi

/usr/local/bin/run-as-root.sh sh -c "cat \"$PRIVKEY\"" \
    > "$TMPDIR/privkey_rsa.pem"

/usr/local/bin/run-as-root.sh sh -c "cat \"$FULLCHAIN\"" \
    > "$TMPDIR/fullchain_rsa.pem"

cat \
    "$TMPDIR/privkey_rsa.pem" \
    "$TMPDIR/fullchain_rsa.pem" \
    > "$PEM"

if [ ! -s "$PEM" ]; then
    log "❌ [qnap] Generated PEM is empty"
    exit 1
fi

grep -q "BEGIN .*PRIVATE KEY" "$PEM" || {
    log "❌ [qnap] PEM missing private key"
    exit 1
}

grep -q "BEGIN CERTIFICATE" "$PEM" || {
    log "❌ [qnap] PEM missing certificate"
    exit 1
}

changed=0

if [ "${VERBOSE:-0}" -ge 1 ]; then
    log "📦 [qnap] Installing persistent certificate bundle..."
fi

rc=0
"$INSTALL_FILE_IF_CHANGED" \
    "" \
    22 \
    "$PEM" \
    "${SSH_USER}@${HOST}" \
    "$SSH_PORT" \
    "/etc/config/stunnel/stunnel.pem" \
    admin \
    administ \
    600 || rc=$?

case "${rc:-0}" in
    3) changed=1 ;;
    0) ;;
    *) log "❌ [qnap] Failed installing persistent certificate"; exit "$rc" ;;
esac

if [ "${VERBOSE:-0}" -ge 1 ]; then
    log "📦 [qnap] Installing runtime certificate bundle..."
fi

rc=0
"$INSTALL_FILE_IF_CHANGED" \
    "" \
    22 \
    "$PEM" \
    "${SSH_USER}@${HOST}" \
    "$SSH_PORT" \
    "/etc/stunnel/stunnel.pem" \
    admin \
    administ \
    600 || rc=$?

case "${rc:-0}" in
    3) changed=1 ;;
    0) ;;
    *) log "❌ [qnap] Failed installing runtime certificate"; exit "$rc" ;;
esac

if [ "$changed" -eq 1 ]; then

    log "🔄 [qnap] Restarting HTTPS service..."

    ssh \
        -p "$SSH_PORT" \
        -o BatchMode=yes \
        -o ConnectTimeout=10 \
        "${SSH_USER}@${HOST}" '
    set -eu

    if [ -x /etc/init.d/Qthttpd.sh ]; then
        /etc/init.d/Qthttpd.sh restart
    else
        /usr/local/apache/bin/apache_proxys \
            -k restart \
            -f /etc/apache-sys-proxy-ssl.conf
    fi

    sleep 5
    '

    READY=0

    for _ in 1 2 3 4 5 6 7 8 9 10
    do
        if echo | timeout 5 openssl s_client \
            -connect "${HOST}:443" \
            -servername "$QNAP_SNI" \
            >/dev/null 2>&1
        then
            READY=1
            break
        fi

        sleep 2
    done

    [ "$READY" -eq 1 ] || {
        log "❌ [qnap] HTTPS service never became available"
        exit 1
    }
    if [ "${VERBOSE:-0}" -ge 1 ]; then
        log "✅ [qnap] HTTPS service available after restart"
    fi
else
    if [ "${VERBOSE:-0}" -ge 1 ]; then
        log "🟢 [qnap] Certificate already up-to-date"
    fi
fi
exit 0