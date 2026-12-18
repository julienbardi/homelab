#!/usr/bin/env bash
# ============================================================================
# wg-menu.sh — amtm-style interactive menu for WireGuard peer lifecycle
#
# Wraps the make targets (single source of truth) in an interactive menu.
# Run from the homelab root (as root is needed for some actions):
#
#   sudo make wg-menu            # or: sudo scripts/wg-menu.sh
#
# Every action delegates to `make ...` so behavior, guards, SOPS round-trips,
# and the revocation blocklist stay identical to the non-interactive flow.
# ============================================================================
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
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
    local prompt="$1"
    local reply
    read -r -p "$prompt [y/N]: " reply
    [[ "$reply" =~ ^[Yy]$ ]]
}

pause_fail() {
    printf '\n%s%s Action failed — see output above.%s\n' "$BOLD" "$RED" "$NC"
    press_enter
}

# Run a make target, reporting pass/fail without killing the menu.
run_target() {
    local desc="$1"; shift
    printf '\n%s▶ %s%s\n' "$CYAN" "$desc" "$NC"
    if make "$@"; then
        printf '\n%s✔ %s%s\n' "$GREEN" "$desc" "$NC"
    else
        pause_fail
    fi
}

# ---------------------------------------------------------------------------
# Data readers (direct TSV reads; generation itself is still make's job)
# ---------------------------------------------------------------------------
peers_list() {
    awk -F'\t' '$1 !~ /^#/ && $1 != "" && $1 != "client" {
        printf "%s|%s|%s|%s|%s|%s\n", $1, $2, $3, $4, $5, $6
    }' wireguard/input/clients.tsv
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

ask_param() {
    local prompt="$1" default="${2:-}" var reply
    read -r -p "$prompt${default:+ [$default]}: " reply
    printf -v "$var_placeholder" '%s' "${reply:-$default}"
}

show_status() {
    printf '\n%sEnrolled peers (clients.tsv):%s\n' "$BOLD" "$NC"
    awk -F'\t' '$1 !~ /^#/ && $1 != "" && $1 != "client" {
        printf "  %-24s %-10s %-6s %-6s lan=%s enabled=%s\n", $1, $2, $3, $4, $5, $6
    }' wireguard/input/clients.tsv
    printf '\n%sActive peer map (wireguard/output/peer-map.tsv):%s\n' "$BOLD" "$NC"
    if [[ -s wireguard/output/peer-map.tsv ]]; then
        column -t -s$'\t' wireguard/output/peer-map.tsv | sed 's/^/  /'
    else
        printf '  %s(no peer-map generated yet — run Generate configs)%s\n' "$DIM" "$NC"
    fi
    printf '\n%sRevoked keys:%s\n' "$BOLD" "$NC"
    if [[ -f wireguard/revoked-pubkeys.txt ]]; then
        sed 's/^/  /' wireguard/revoked-pubkeys.txt
    else
        printf '  %s(none)%s\n' "$DIM" "$NC"
    fi
}

# ---------------------------------------------------------------------------
# Actions
# ---------------------------------------------------------------------------
act_status()      { show_status; }
act_list()        { run_target "List peers" wg-list-peers; }

act_add() {
    printf '\n%sEnroll a new peer (server generates the keypair)%s\n' "$BOLD" "$NC"
    local name os iface mode lan
    read -r -p "Profile name (e.g. phone-julie-full): " name
    [[ -n "$name" ]] || { printf '%sAborted.%s\n' "$RED" "$NC"; return; }
    read -r -p "OS [windows|linux|android|iphone] (windows): " os;  os="${os:-windows}"
    read -r -p "Interface [wg7|wgs1] (wg7): " iface; iface="${iface:-wg7}"
    read -r -p "Mode [full|split] (full): " mode; mode="${mode:-full}"
    read -r -p "LAN access 0|1 (1): " lan; lan="${lan:-1}"
    confirm "Enroll '$name' ($os/$iface/$mode/lan=$lan)?" || { printf '%sAborted.%s\n' "$YELLOW" "$NC"; return; }
    run_target "Enroll $name" wg-add-peer NAME="$name" OS="$os" IFACE="$iface" MODE="$mode" LAN="$lan"
}

act_add_byok() {
    printf '\n%sEnroll a BYOK peer (client supplies its public key)%s\n' "$BOLD" "$NC"
    printf '%sThe client keeps the private key; you only paste its public key.%s\n' "$DIM" "$NC"
    printf '%sOn the client:  wg genkey | tee private.key | wg pubkey%s\n' "$DIM" "$NC"
    local name pubkey os iface mode lan
    read -r -p "Profile name: " name
    read -r -p "Public key (44-char base64): " pubkey
    [[ -n "$name" && -n "$pubkey" ]] || { printf '%sAborted.%s\n' "$RED" "$NC"; return; }
    read -r -p "OS [windows|linux|android|iphone] (windows): " os; os="${os:-windows}"
    read -r -p "Interface [wg7|wgs1] (wg7): " iface; iface="${iface:-wg7}"
    read -r -p "Mode [full|split] (full): " mode; mode="${mode:-full}"
    read -r -p "LAN access 0|1 (1): " lan; lan="${lan:-1}"
    confirm "Enroll BYOK '$name' ($os/$iface/$mode/lan=$lan)?" || { printf '%sAborted.%s\n' "$YELLOW" "$NC"; return; }
    run_target "Enroll BYOK $name" wg-add-peer-pubkey NAME="$name" PUBKEY="$pubkey" OS="$os" IFACE="$iface" MODE="$mode" LAN="$lan"
}

act_revoke() {
    printf '\n%s%sRevoke a peer (destructive: key blocked forever)%s\n' "$BOLD" "$RED" "$NC"
    ask_peer || return
    local peer="$PEER_SELECTED" reason
    read -r -p "Reason (optional, recorded in the blocklist): " reason
    printf '%sThis removes %s from clients.tsv, shreds its keys, and blocks its\n' "$YELLOW" "$peer"
    printf 'public key fingerprint permanently. The client loses tunnel access.%s\n' "$NC"
    confirm "Really revoke '$peer'?" || { printf '%sAborted.%s\n' "$YELLOW" "$NC"; return; }
    if [[ -n "$reason" ]]; then
        run_target "Revoke $peer" wg-revoke-peer NAME="$peer" REASON="$reason"
    else
        run_target "Revoke $peer" wg-revoke-peer NAME="$peer"
    fi
}

act_revoke_list() { run_target "Revocation list" wg-revoke-list; }

act_generate()    { run_target "Generate configs" wg-generate; }
act_deploy()      { run_target "Deploy & converge (wg-up)" wg-up; }

act_show_conf() {
    printf '\n%sGenerated client configs:%s\n' "$BOLD" "$NC"
    if [[ -d wireguard/output/clients ]] && compgen -G 'wireguard/output/clients/*.conf' > /dev/null; then
        ls -1 wireguard/output/clients/*.conf | sed 's/^/  /'
        local conf peer
        read -r -p "Show QR for which (name or full path, blank to skip): " conf
        [[ -n "$conf" ]] || return
        [[ -f "$conf" ]] || conf="wireguard/output/clients/${conf}.conf"
        if [[ -f "$conf" ]]; then
            printf '%s⚠ Displaying a private key — protect your screen.%s\n' "$YELLOW" "$NC"
            qrencode -t ansiutf8 < "$conf" || cat "$conf"
        else
            printf '%sNo such config: %s%s\n' "$RED" "$conf" "$NC"
        fi
    else
        printf '  %s(none — run Generate configs first)%s\n' "$DIM" "$NC"
    fi
}

act_help() {
    cat <<'EOF'

  WireGuard lifecycle targets (also in docs/help.md):
    wg-add-peer         server-generated keypair + PSK in SOPS
    wg-add-peer-pubkey  BYOK: client-supplied public key + PSK in SOPS
    wg-revoke-peer      fingerprint into revoked-pubkeys.txt, shred, de-enroll
    wg-revoke-check     fail wg-generate if an active key is revoked
    wg-list-peers       roster from clients.tsv
    wg-generate         regenerate configs, peer-map, firewall inputs
    wg-up               full converge: generate -> install -> up (router+NAS)

  Keys live in wireguard/keys/clients/, PSKs in SOPS (secrets.enc.yaml),
  server peers + peer-map in wireguard/output/.
EOF
}

# ---------------------------------------------------------------------------
# Menu loop
# ---------------------------------------------------------------------------
MENU_ITEMS=(
    "1" "Status / overview"
    "2" "List peers"
    "3" "Enroll peer (server-generated keypair)"
    "4" "Enroll peer (BYOK — client provides public key)"
    "5" "Revoke peer (permanent)"
    "6" "Show revocation list"
    "7" "Generate configs (wg-generate)"
    "8" "Deploy & converge (wg-up)"
    "9" "Show / QR a client config"
    "h" "Help"
    "q" "Quit"
)

menu_line() {
    local sel="$1" label="$2"
    printf '  %s[%s]%s %-42s\n' "$CYAN" "$sel" "$NC" "$label"
}

while true; do
    clear 2>/dev/null || true
    header
    show_status
    hr
    for ((i=0; i<${#MENU_ITEMS[@]}; i+=2)); do
        menu_line "${MENU_ITEMS[$i]}" "${MENU_ITEMS[$((i+1))]}"
    done
    hr
    local_reply=""
    read -r -n1 -p "Choose an option: " local_reply || true
    printf '\n'
    case "$local_reply" in
        1) act_status ;;
        2) act_list ;;
        3) act_add ;;
        4) act_add_byok ;;
        5) act_revoke ;;
        6) act_revoke_list ;;
        7) act_generate ;;
        8) act_deploy ;;
        9) act_show_conf ;;
        h|H) act_help ;;
        q|Q) printf '%sBye.%s\n' "$GREEN" "$NC"; exit 0 ;;
        *) printf '%sUnknown option.%s\n' "$RED" "$NC"; sleep 1 ;;
    esac
    press_enter
done
