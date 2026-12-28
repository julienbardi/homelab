#!/usr/bin/env bash
# wg-add-peer-pubkey.sh — enroll a BYOK peer: the client supplies its own
# public key (we never see the private key). Provisions a PSK in SOPS,
# stores the public key under keys/clients/, and appends a row to
# clients.tsv. Re-enrollment with a revoked or already-active key is
# refused.
#
# Required env: WG_ROOT, REVOKED_PUBKEYS, SECRETS_FILE, SOPS_BIN,
#               SOPS_AGE_PUBKEY_EXPECTED
# Optional env: NAME, PUBKEY, OS (default: windows), IFACE (default: wg7),
#               MODE (default: full), LAN (default: 1), WG_BIN (default: wg)
set -euo pipefail

WG_BIN="${WG_BIN:-wg}"

: "${WG_ROOT:?WG_ROOT is required}"
: "${REVOKED_PUBKEYS:?REVOKED_PUBKEYS is required}"
: "${SECRETS_FILE:?SECRETS_FILE is required}"
: "${SOPS_BIN:?SOPS_BIN is required}"
: "${SOPS_AGE_PUBKEY_EXPECTED:?SOPS_AGE_PUBKEY_EXPECTED is required}"
: "${NAME:?usage: wg-add-peer-pubkey.sh NAME=<peer> PUBKEY=<base64 pub> [OS=windows] [IFACE=wg7] [MODE=full|split] [LAN=1]}"
: "${PUBKEY:?usage: wg-add-peer-pubkey.sh NAME=<peer> PUBKEY=<base64 pub> [OS=windows] [IFACE=wg7] [MODE=full|split] [LAN=1]}"

OS="${OS:-windows}"
IFACE="${IFACE:-wg7}"
MODE="${MODE:-full}"
LAN="${LAN:-1}"

CLIENTS_TSV="$WG_ROOT/input/clients.tsv"
KEY_DIR="$WG_ROOT/keys/clients"
PEER_MAP="$WG_ROOT/output/peer-map.tsv"

grep -q "^${NAME}$(printf '\t')" "$CLIENTS_TSV" \
    && { echo "❌ Peer $NAME already enrolled in clients.tsv" >&2; exit 1; } || true

KPUB="$(printf '%s' "$PUBKEY" | tr -d ' \n\r')"
printf '%s' "$KPUB" | grep -qE '^[A-Za-z0-9+/]{43}=$' \
    || { echo "❌ PUBKEY is not a valid WireGuard public key (expected 44-char base64 ending '=')" >&2; exit 1; }

FP="$(printf '%s' "$KPUB" | sha256sum | cut -c1-16)"
if [[ -f "$REVOKED_PUBKEYS" ]] && grep -qE "^${FP}([[:space:]]|$)" "$REVOKED_PUBKEYS"; then
    echo "❌ REFUSED: this public key fingerprint ($FP) is on the revocation list (compromised key)" >&2
    exit 1
fi
if [[ -f "$PEER_MAP" ]] && grep -qE "^${KPUB}$(printf '\t')" "$PEER_MAP"; then
    echo "❌ REFUSED: this public key is already active on a peer (duplicate key)" >&2
    exit 1
fi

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

mkdir -p "$KEY_DIR"
printf '%s\n' "$KPUB" > "$KEY_DIR/$NAME.pub"
rm -f "$KEY_DIR/$NAME.key"
printf '%s\t%s\t%s\t%s\t%s\t1\n' "$NAME" "$OS" "$IFACE" "$MODE" "$LAN" >> "$CLIENTS_TSV"
unset PSK KPUB

echo "✅ BYOK peer $NAME enrolled: pubkey accepted (fp $FP), PSK provisioned in SOPS, row appended"
echo "➡️ Next: make wg-generate (client keeps its own private key; a .byok.md import guide is emitted)"
