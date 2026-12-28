#!/usr/bin/env bash
# wg-revoke-peer.sh — revoke a peer by NAME: fingerprints its public key
# into the revocation blocklist, removes it from clients.tsv + SOPS, and
# deletes local key material. Re-enrollment with the SAME (compromised)
# key is refused forever.
#
# Required env: WG_ROOT, REVOKED_PUBKEYS, SECRETS_FILE, SOPS_BIN,
#               SOPS_AGE_PUBKEY_EXPECTED
# Optional env: NAME, REASON, WG_BIN (default: wg)
set -euo pipefail

WG_BIN="${WG_BIN:-wg}"

: "${WG_ROOT:?WG_ROOT is required}"
: "${REVOKED_PUBKEYS:?REVOKED_PUBKEYS is required}"
: "${SECRETS_FILE:?SECRETS_FILE is required}"
: "${SOPS_BIN:?SOPS_BIN is required}"
: "${SOPS_AGE_PUBKEY_EXPECTED:?SOPS_AGE_PUBKEY_EXPECTED is required}"
: "${NAME:?usage: wg-revoke-peer.sh NAME=<peer> [REASON=<text>]}"

CLIENTS_TSV="$WG_ROOT/input/clients.tsv"
KEY_DIR="$WG_ROOT/keys/clients"
REVOCATION_LIST="$REVOKED_PUBKEYS"

grep -q "^${NAME}$(printf '\t')" "$CLIENTS_TSV" \
    || { echo "❌ Peer $NAME not found in clients.tsv" >&2; exit 1; }

# --- Fingerprint the peer's public key -------------------------------------
if [[ -f "$KEY_DIR/$NAME.pub" ]]; then
    KPUB="$(cat "$KEY_DIR/$NAME.pub")"
elif [[ -f "$KEY_DIR/$NAME.key" ]]; then
    KPUB="$("$WG_BIN" pubkey < "$KEY_DIR/$NAME.key")"
else
    echo "❌ No key material for $NAME under $KEY_DIR — cannot fingerprint" >&2
    exit 1
fi
FP="$(printf '%s' "$KPUB" | sha256sum | cut -c1-16)"

note="$NAME"
[[ -n "${REASON:-}" ]] && note="$note — $REASON"
printf '%s  %s  %s\n' "$FP" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$note" >> "$REVOCATION_LIST"

sed -i "\|^${NAME}$(printf '\t')|d" "$CLIENTS_TSV"
shred -u "$KEY_DIR/$NAME.key" 2>/dev/null || rm -f "$KEY_DIR/$NAME.key"
shred -u "$KEY_DIR/$NAME.pub" 2>/dev/null || rm -f "$KEY_DIR/$NAME.pub"
shred -u "$WG_ROOT/output/clients/$NAME.conf" 2>/dev/null || true

# --- Drop the peer's PSK from SOPS -----------------------------------------
PLAIN="$(mktemp /tmp/wg-revoke.plain.XXXXXX)"
ENC="$(mktemp /tmp/wg-revoke.enc.XXXXXX)"
trap 'shred -u "$PLAIN" 2>/dev/null || true; [ -f "$ENC" ] && shred -u "$ENC" 2>/dev/null || true' EXIT

"$SOPS_BIN" -d "$SECRETS_FILE" > "$PLAIN" || true
grep -v "^wireguard_psk_${NAME//-/_}:" "$PLAIN" > "$PLAIN.new" || true
mv -f "$PLAIN.new" "$PLAIN"
( cd /tmp && "$SOPS_BIN" -e --age "$SOPS_AGE_PUBKEY_EXPECTED" --input-type yaml --output-type yaml "$PLAIN" ) > "$ENC"
[[ -s "$ENC" ]] || { echo "❌ Encryption produced empty output — aborting, $SECRETS_FILE untouched (peer row already removed)" >&2; exit 1; }
"$SOPS_BIN" -d --input-type yaml --output-type yaml "$ENC" >/dev/null \
    || { echo "❌ Encrypted output failed validation — aborting, $SECRETS_FILE untouched" >&2; exit 1; }
chmod --reference="$SECRETS_FILE" "$ENC" 2>/dev/null || chmod 600 "$ENC"
mv -f "$ENC" "$SECRETS_FILE"
unset KPUB

echo "✅ Peer $NAME REVOKED: fingerprint $FP added to $REVOCATION_LIST"
echo "   clients.tsv row removed, key material shredded, PSK dropped from SOPS"
echo "➡️ Next: make wg-generate && deploy — the peer disappears from peer-map/server configs"
