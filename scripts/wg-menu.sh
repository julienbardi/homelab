#!/usr/bin/env bash
# ============================================================================
# wg-menu.sh — amtm-style interactive menu for WireGuard peer lifecycle
#
#   sudo scripts/wg-menu.sh
#
# Read-only navigation (status, listing, help) happens entirely inside this
# script — no make recursion. Mutating/enforcing actions (enroll, revoke,
# generate, deploy) delegate to a SINGLE `exec make ...` invocation: the menu
# process is replaced by make, so there is never make-inside-make. After the
# action completes, simply rerun the menu (or chain via `&&`).
#
# Usage patterns:
#   sudo scripts/wg-menu.sh              # interactive
#   sudo scripts/wg-menu.sh --no-clear   # keep prior terminal scrollback
# ============================================================================
set -euo pipefail

# Locate the repo root. Order:
#   1. explicit override: HOMELAB_ROOT=/path wg-menu.sh
#   2. canonical env file installed by `make homelab-env`
#   3. directory containing this script (repo checkout usage)
if [[ -n "${HOMELAB_ROOT:-}" && -d "$HOMELAB_ROOT" ]]; then
    REPO_ROOT="$HOMELAB_ROOT"
elif [[ -r /etc/homelab/homelab-prefix.env ]]; then
    # installed by `make homelab-prefix-env`; carries HOMELAB_ROOT
    # shellcheck disable=SC1091
    source /etc/homelab/homelab-prefix.env
    REPO_ROOT="${HOMELAB_ROOT:?homelab-prefix.env lacks HOMELAB_ROOT}"
else
    REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fi
cd "$REPO_ROOT"

# ---------------------------------------------------------------------------
# Rendering helpers (amtm look: boxed header, green bullets, numbered menu)
# ---------------------------------------------------------------------------
CYAN=$'\033[0;36m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[0;33m'; RED=$'\033[0;31m'
BOLD=$'\033[1m'; DIM=$'\033[2m'; NC=$'\033[0m'

hr() { printf '%s\n' "${DIM}────────────────────────────────────────────────────────────${NC}"; }

header() {
    hr
    printf '%s  WireGuard Peer Manager  %s(homelab)%s\n' "${CYAN}${BOLD}" "${DIM}" "${NC}"
    hr
}

press_enter() {
    printf '\n%sPress Enter to return to the menu...%s' "$DIM" "$NC"
    read -r
}

confirm() {
    local prompt="$1" reply
    read -r -p "$prompt [y/N]: " reply
    [[ "$reply" =~ ^[Yy]$ ]]
}

abort_msg() { printf '%sAborted.%s\n' "$YELLOW" "$NC"; }

# ---------------------------------------------------------------------------
# Read-only status (pure awk/cat — no make)
# ---------------------------------------------------------------------------
show_status() {
    printf '\n%sEnrolled peers (clients.tsv):%s\n' "$BOLD" "$NC"
    awk -F'\t' '$1 !~ /^#/ && $1 != "" && $1 != "client" {
        printf "  %-24s %-10s %-6s %-6s lan=%s enabled=%s\n", $1, $2, $3, $4, $5, $6
    }' wireguard/input/clients.tsv
    printf '\n%sActive peer map (wireguard/output/peer-map.tsv):%s\n' "$BOLD" "$NC"
    if [[ -s wireguard/output/peer-map.tsv ]]; then
        column -t -s$'\t' wireguard/output/peer-map.tsv | sed 's/^/  /'
    else
        printf '  %s(no peer-map generated yet — run option 8)%s\n' "$DIM" "$NC"
    fi
    printf '\n%sRevoked keys:%s\n' "$BOLD" "$NC"
    if [[ -f security/revoked-pubkeys.txt ]]; then
        sed 's/^/  /' security/revoked-pubkeys.txt
    else
        printf '  %s(none)%s\n' "$DIM" "$NC"
    fi
}

peer_names() {
    awk -F'\t' '$1 !~ /^#/ && $1 != "" && $1 != "client" { print $1 }' wireguard/input/clients.tsv
}

ask_peer() {
    local peers reply i=1
    mapfile -t peers < <(peer_names)
    if [[ ${#peers[@]} -eq 0 ]]; then
        printf '%sNo peers enrolled.%s\n' "$YELLOW" "$NC"
        return 1
    fi
    printf '\n%sAvailable peers:%s\n' "$BOLD" "$NC"
    for p in "${peers[@]}"; do printf '  %2d) %s\n' "$i" "$p"; ((i++)); done
    read -r -p "Select peer [1-${#peers[@]}, or name]: " reply
    if [[ "$reply" =~ ^[0-9]+$ ]] && (( reply >= 1 && reply <= ${#peers[@]} )); then
        PEER_SELECTED="${peers[$((reply-1))]}"
    else
        PEER_SELECTED="$reply"
    fi
    peer_names | grep -qx "$PEER_SELECTED" || { printf '%sUnknown peer: %s%s\n' "$RED" "$PEER_SELECTED" "$NC"; return 1; }
}

# ---------------------------------------------------------------------------
# Delegating action: exec make <target> <args...>
# The shell process is REPLACED by make — this is the anti-recursion design.
# ---------------------------------------------------------------------------
delegate() {
    local target="$1"; shift
    printf '\n%s▶ make %s%s\n' "$CYAN" "$target $*" "$NC"
    # SC2016: literal text is intentional (no expansion wanted in the hint)
    # shellcheck disable=SC2016
    printf '%s(menu exits; rerun `sudo scripts/wg-menu.sh` to return)%s\n\n' "$DIM" "$NC"
    exec make "$target" "$@"
}

# ---------------------------------------------------------------------------
# Actions
# ---------------------------------------------------------------------------
act_add() {
    printf '\n%sEnroll a new peer (server generates the keypair)%s\n' "$BOLD" "$NC"
    local name os iface mode lan
    read -r -p "Profile name (e.g. phone-julie-full): " name
    [[ -n "$name" ]] || { abort_msg; return; }
    read -r -p "OS [windows|linux|android|iphone] (windows): " os;  os="${os:-windows}"
    read -r -p "Interface [wg7|wgs1] (wg7): " iface; iface="${iface:-wg7}"
    read -r -p "Mode [full|split] (full): " mode; mode="${mode:-full}"
    read -r -p "LAN access 0|1 (1): " lan; lan="${lan:-1}"
    confirm "Enroll '$name' ($os/$iface/$mode/lan=$lan)?" || { abort_msg; return; }
    delegate wg-add-peer NAME="$name" OS="$os" IFACE="$iface" MODE="$mode" LAN="$lan"
}

act_add_byok() {
    printf '\n%sEnroll a BYOK peer (client supplies its public key)%s\n' "$BOLD" "$NC"
    printf '%sThe client keeps the private key; you only paste its public key.%s\n' "$DIM" "$NC"
    printf '%sOn the client:  wg genkey | tee private.key | wg pubkey%s\n' "$DIM" "$NC"
    local name pubkey os iface mode lan
    read -r -p "Profile name: " name
    read -r -p "Public key (44-char base64): " pubkey
    [[ -n "$name" && -n "$pubkey" ]] || { abort_msg; return; }
    read -r -p "OS [windows|linux|android|iphone] (windows): " os; os="${os:-windows}"
    read -r -p "Interface [wg7|wgs1] (wg7): " iface; iface="${iface:-wg7}"
    read -r -p "Mode [full|split] (full): " mode; mode="${mode:-full}"
    read -r -p "LAN access 0|1 (1): " lan; lan="${lan:-1}"
    confirm "Enroll BYOK '$name' ($os/$iface/$mode/lan=$lan)?" || { abort_msg; return; }
    delegate wg-add-peer-pubkey NAME="$name" PUBKEY="$pubkey" OS="$os" IFACE="$iface" MODE="$mode" LAN="$lan"
}

act_revoke() {
    printf '\n%s%sRevoke a peer (destructive: key blocked forever)%s\n' "$BOLD" "$RED" "$NC"
    ask_peer || return
    local peer="$PEER_SELECTED" reason
    read -r -p "Reason (optional, recorded in the blocklist): " reason
    printf '%sThis removes %s from clients.tsv, shreds its keys, and blocks its\n' "$YELLOW" "$peer"
    printf 'public key fingerprint permanently. The client loses tunnel access.%s\n' "$NC"
    confirm "Really revoke '$peer'?" || { abort_msg; return; }
    if [[ -n "$reason" ]]; then
        delegate wg-revoke-peer NAME="$peer" REASON="$reason"
    else
        delegate wg-revoke-peer NAME="$peer"
    fi
}

act_rotate() {
    printf '\n%sRotate a peer keypair + PSK (peer stays enrolled, same tunnel IP)%s\n' "$BOLD" "$NC"
    ask_peer || return
    local peer="$PEER_SELECTED" reason pubkey=""
    read -r -p "Reason (optional, recorded in the blocklist): " reason
    if [[ ! -f "wireguard/keys/clients/${peer}.key" ]]; then
        printf '%sBYOK peer: paste the client-generated new public key.%s\n' "$DIM" "$NC"
        read -r -p "New public key (44-char base64): " pubkey
        [[ -n "$pubkey" ]] || { abort_msg; return; }
    fi
    confirm "Rotate '$peer'? The old key is blocked forever." || { abort_msg; return; }
    if [[ -n "$pubkey" ]]; then
        if [[ -n "$reason" ]]; then
            delegate wg-rotate-peer NAME="$peer" PUBKEY="$pubkey" REASON="$reason"
        else
            delegate wg-rotate-peer NAME="$peer" PUBKEY="$pubkey"
        fi
    elif [[ -n "$reason" ]]; then
        delegate wg-rotate-peer NAME="$peer" REASON="$reason"
    else
        delegate wg-rotate-peer NAME="$peer"
    fi
}

act_revoke_list() {
    if [[ -f security/revoked-pubkeys.txt ]]; then
        printf '\n%sRevocation blocklist:%s\n' "$BOLD" "$NC"
        sed 's/^/  /' security/revoked-pubkeys.txt
    else
        printf '%s(none)%s\n' "$DIM" "$NC"
    fi
}

act_show_conf() {
    local confs=() label
    if [[ -d wireguard/output/clients ]]; then
        mapfile -t confs < <(find wireguard/output/clients -maxdepth 1 -name '*.conf' -printf '%f\n' | sort)
    fi
    if [[ ${#confs[@]} -eq 0 ]]; then
        printf '\n  %s(no client configs — run option 8 first)%s\n' "$DIM" "$NC"
        return
    fi
    printf '\n%sGenerated client configs:%s\n' "$BOLD" "$NC"
    local i=1
    for c in "${confs[@]}"; do printf '  %2d) %s\n' "$i" "${c%.conf}"; ((i++)); done
    local reply conf idx
    read -r -p "Show QR for which [1-${#confs[@]}, blank to skip]: " reply
    [[ -n "$reply" ]] || return
    if [[ "$reply" =~ ^[0-9]+$ ]] && (( reply >= 1 && reply <= ${#confs[@]} )); then
        idx=$((reply-1))
    else
        # allow typing the bare name as well
        idx=-1
        for i in "${!confs[@]}"; do
            [[ "${confs[$i]}" == "${reply%.conf}.conf" ]] && { idx=$i; break; }
        done
    fi
    (( idx >= 0 )) || { printf '%sNo such config: %s%s\n' "$RED" "$reply" "$NC"; return; }
    conf="wireguard/output/clients/${confs[$idx]}"
    printf '%s⚠ Displaying a private key — protect your screen.%s\n' "$YELLOW" "$NC"
    local mode
    read -r -p "Display mode [t]ext or [q]r (t): " mode
    mode="${mode:-t}"
    if [[ "$mode" =~ ^[Qq] ]] && command -v qrencode >/dev/null; then
        sudo cat "$conf" | qrencode -t ansiutf8
    else
        if [[ "$mode" =~ ^[Qq] ]]; then
            printf '%sqrencode not installed — falling back to text.%s\n' "$YELLOW" "$NC"
        fi
        sudo cat "$conf"
    fi
}

act_help() {
    cat <<'EOF'

  WireGuard lifecycle (make targets — the menu delegates to them, it never
  nests make):
    wg-add-peer         server-generated keypair + PSK in SOPS
    wg-add-peer-pubkey  BYOK: client-supplied public key + PSK in SOPS
    wg-revoke-peer      fingerprint into security/revoked-pubkeys.txt, shred, de-enroll
    wg-rotate-peer      fresh keypair + PSK, old key blocked, TSV row kept
    wg-revoke-check     fail wg-generate if an active key is revoked
    wg-list-peers       roster from clients.tsv
    wg-generate         regenerate configs, peer-map, firewall inputs
    wg-up               full converge: generate -> install -> up (router+NAS)

  Onboarding a new machine:
    1. Enroll the peer (option 3; BYOK via option 4 if the client made
       its own keypair).
    2. Generate configs (option 8).
    3. Option 2 shows the client config / renders a scannable QR:
       - Windows/macOS/Android/iPhone: official WireGuard app -> import
         tunnel (or scan the QR).
       - Linux (wg-quick): paste the conf into
         /etc/wireguard/<iface>.conf, then: sudo wg-quick up <iface>
    4. Import ONLY ONE tunnel at a time on a client; two active tunnels
       to overlapping subnets will black-hole routes.

  Keys live in wireguard/keys/clients/, PSKs in SOPS (secrets.enc.yaml),
  server peers + peer-map in wireguard/output/.

  Anti-recursion note: this menu is itself a plain script. Options that need
  make use `exec make`, replacing this process — make never runs under make.
EOF
}

# ---------------------------------------------------------------------------
# Menu loop
# ---------------------------------------------------------------------------
MENU_ITEMS=(
    "1" "Status / overview"
    "2" "Show / QR a client config (onboarding)"
    "3" "Enroll peer (server-generated keypair)"
    "4" "Enroll peer (BYOK — client provides public key)"
    "5" "Revoke peer (permanent)"
    "6" "Rotate peer keypair + PSK"
    "7" "Show revocation list"
    "8" "Generate configs (wg-generate)"
    "9" "Deploy & converge (wg-up)"
    "h" "Help"
    "q" "Quit"
)

menu_line() {
    local sel="$1" label="$2"
    printf '  %s[%s]%s %-42s\n' "$CYAN" "$sel" "$NC" "$label"
}

NO_CLEAR=0
[[ "${1:-}" == "--no-clear" ]] && NO_CLEAR=1

while true; do
    (( NO_CLEAR )) || { clear 2>/dev/null || true; }
    header
    show_status
    hr
    for ((i=0; i<${#MENU_ITEMS[@]}; i+=2)); do
        menu_line "${MENU_ITEMS[$i]}" "${MENU_ITEMS[$((i+1))]}"
    done
    hr
    reply=""
    read -r -n1 -p "Choose an option: " reply || true
    printf '\n'
    case "$reply" in
        1) show_status ;;
        2) act_show_conf ;;
        3) act_add ;;
        4) act_add_byok ;;
        5) act_revoke ;;
        6) act_rotate ;;
        7) act_revoke_list ;;
        8) delegate wg-generate ;;
        9) delegate wg-up ;;
        h|H) act_help ;;
        q|Q) printf '%sBye.%s\n' "$GREEN" "$NC"; exit 0 ;;
        *) printf '%sUnknown option.%s\n' "$RED" "$NC"; sleep 1 ;;
    esac
    press_enter
done
