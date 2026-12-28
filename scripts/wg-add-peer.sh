#!/usr/bin/env bash
# wg-add-peer.sh — enroll a new WireGuard client: provisions a PSK in
# SOPS and appends a row to clients.tsv. The keypair itself is generated
# later by `make wg-generate` (wg-generate-configs.sh).
#
# Required env: WG_ROOT, SECRETS_FILE, SOPS_BIN, SOPS_AGE_PUBKEY_EXPECTED
# Optional env: NAME, OS (default: windows), IFACE (default: wg7),
#               MODE (default: full), LAN (default: 1), WG_BIN (default: wg)
set -euo pipefail

WG_BIN="${WG_BIN:-wg}"

: "${WG_ROOT:?WG_ROOT is required}"
: "${SECRETS_FILE:?SECRETS_FILE is required}"
: "${SOPS_BIN:?SOPS_BIN is required}"
: "${SOPS_AGE_PUBKEY_EXPECTED:?SOPS_AGE_PUBKEY_EXPECTED is required}"
: "${NAME:?usage: wg-add-peer.sh NAME=<peer> [OS=windows] [IFACE=wg7] [MODE=full|split] [LAN=1]}"

OS="${OS:-windows}"
IFACE="${IFACE:-wg7}"
MODE="${MODE:-full}"
LAN="${LAN:-1}"

CLIENTS_TSV="$WG_ROOT/input/clients.tsv"

grep -q "^${NAME}$(printf '\t')" "$CLIENTS_TSV" \
    && { echo "❌ Peer $NAME already enrolled in clients.tsv" >&2; exit 1; } || true

PSK="$("$WG_BIN" genpsk)"
PLAIN="$(mktemp /tmp/wg-add-peer.plain.XXXXXX)"
ENC="$(mktemp /tmp/wg-add-peer.enc.XXXXXX)"
trap 'shred -u "$PLAIN" 2>/dev/null || true; [ -f "$ENC" ] && shred -u "$ENC" 2>/dev/null || true' EXIT

"$SOPS_BIN" -d "$SECRETS_FILE" > "$PLAIN"
printf '\nwireguard_psk_%s: %s\n' "${NAME//-/_}" "$PSK" >> "$PLAIN"
( cd /tmp && "$SOPS_BIN" -e --age "$SOPS_AGE_PUBKEY_EXPECTED" --input-type yaml --output-type yaml "$PLAIN" ) > "$ENC"
[[ -s "$ENC" ]] || { echo "❌ Encryption produced empty output — aborting, $SECRETS_FILE untouched" >&2; exit 1; }
"$SOPS_BIN" -d --input-type yaml --output-type yaml "$ENC" >/dev/null \
    || { echo "❌ Encrypted output failed validation — aborting, $SECRETS_FILE untouched" >&2; exit 1; }
chmod --reference="$SECRETS_FILE" "$ENC" 2>/dev/null || chmod 600 "$ENC"
mv -f "$ENC" "$SECRETS_FILE"

printf '%s\t%s\t%s\t%s\t%s\t1\n' "$NAME" "$OS" "$IFACE" "$MODE" "$LAN" >> "$CLIENTS_TSV"
unset PSK

echo "✅ Peer $NAME enrolled: PSK provisioned in SOPS, row appended to clients.tsv"
echo "➡️ Next: make wg-generate"
