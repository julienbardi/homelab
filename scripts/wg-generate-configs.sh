#!/usr/bin/env bash
# wg-generate-configs.sh
set -euo pipefail

TMPDIR="${RUNTIME_DIR:?RUNTIME_DIR must be exported}"
mkdir -p "$TMPDIR"

# --- 1. Environment Requirements ---
: "${WG_ROOT:?WG_ROOT must be exported by the Makefile}"
: "${REVOKED_PUBKEYS:?REVOKED_PUBKEYS must be exported by the Makefile}"
: "${WG_PSK_DIR:?WG_PSK_DIR must be exported by the Makefile}"
: "${INSTALL_FILE_IF_CHANGED:?INSTALL_FILE_IF_CHANGED must be exported by the Makefile}"
: "${LAN_NAS:?LAN_NAS must be exported by the Makefile}"
: "${LAN6_NAS:?LAN6_NAS must be exported by the Makefile}"
: "${LAN_ROUTER:?LAN_ROUTER must be exported by the Makefile}"

: "${WG_DOH_IPV4:?WG_DOH_IPV4 must be exported}"
: "${WG_DOH_IPV6:?WG_DOH_IPV6 must be exported}"
: "${WG_DNS_ROUTER_IPV4:?WG_DNS_ROUTER_IPV4 must be exported}"
: "${WG_DNS_NAS_IPV6:?WG_DNS_NAS_IPV6 must be exported}"

# Mandatory variables for Firewall generation
: "${USER_GID:?USER_GID must be exported}"
: "${ROUTER_WAN_IFACE:?ROUTER_WAN_IFACE must be exported}"
: "${LAN_NAS:?LAN_NAS must be exported (DNS IPv4)}"
: "${LAN6_NAS:?LAN6_NAS must be exported (DNS IPv6)}"
: "${LAN_NET:?LAN_NET must be exported (e.g., 10.89.12.0/24)}"
: "${LAN6_NET:?LAN6_NET must be exported (e.g., fd89:7a3b:42c0::/64)}"

: "${DNS_TOPDOMAIN_NAME:?DNS_TOPDOMAIN_NAME must be exported}"

INPUT_DIR="${WG_ROOT}/input"
OUTPUT_DIR="${WG_ROOT}/output"
KEY_DIR="${WG_ROOT}/keys"
IFACES_TSV="$INPUT_DIR/wg-interfaces.tsv"
CLIENTS_TSV="$INPUT_DIR/clients.tsv"
OUT_SERVER="$OUTPUT_DIR/server"
OUT_ROUTER="$OUTPUT_DIR/router"
OUT_CLIENTS="$OUTPUT_DIR/clients"

declare -A IF_HOST IF_PORT IF_ADDR_V4 IF_ADDR_V6 IF_ENABLED IF_MTU
# shellcheck disable=SC1091
source /usr/local/bin/common.sh

# --- Canonical router SSH (authoritative, non‑drifting) ---
: "${SSH_USER_ROUTER:?SSH_USER_ROUTER required}"
: "${ROUTER_ADDR:?ROUTER_ADDR required}"
: "${ROUTER_SSH_PORT:?ROUTER_SSH_PORT required}"
: "${SSH_OPTS:?SSH_OPTS required}"
: "${ROUTER_IDENTITY:?ROUTER_IDENTITY required}"

: "${INSTALL_FILE_IF_CHANGED:?INSTALL_FILE_IF_CHANGED required}"

# shellcheck disable=SC2206
ROUTER_SSH_CMD=(ssh ${SSH_OPTS} -i "$ROUTER_IDENTITY" -p "$ROUTER_SSH_PORT" "$SSH_USER_ROUTER@$ROUTER_ADDR")

# --- 2. Helpers -------------------------------------------------------------

install_content() {
    local target="$1" mode="$2"
    local tmp_src=
    tmp_src=$(mktemp -p "$TMPDIR" homelab.content.XXXXXX)

    cat > "$tmp_src"

    set +e
    run_as_root "$INSTALL_FILE_IF_CHANGED" -q \
        "" "22" "$tmp_src" \
        "" "22" "$target" \
        "root" "$(id -gn)" "$mode"
    rc=$?
    set -e

    rm -f "$tmp_src"
    [[ $rc -eq 0 || $rc -eq 3 ]]
}

ipv4_network() {
    local cidr="$1"
    local ip="${cidr%/*}" mask="${cidr#*/}"
    local o1 o2 o3 o4
    IFS=. read -r o1 o2 o3 o4 <<<"$ip"
    local ip_int=$(( (o1<<24)|(o2<<16)|(o3<<8)|o4 ))
    local mask_int=$(( 0xFFFFFFFF << (32-mask) & 0xFFFFFFFF ))
    local net_int=$(( ip_int & mask_int ))
    printf "%d.%d.%d.%d/%d" \
        $((net_int>>24&255)) $((net_int>>16&255)) \
        $((net_int>>8&255))  $((net_int&255)) "$mask"
}

hash_to_host_octet() {
    local h; h=$(printf '%s' "$1" | sha256sum | cut -c1-6)
    echo $(( (0x$h % 241) + 10 ))
}

alloc_client_ip_v4() {
    local iface="$1" name="$2"

    # Skip header or invalid interface rows gracefully
    if [[ "$iface" == "iface" || -z "$iface" ]]; then
        return 0
    fi

    local v4_raw="${IF_ADDR_V4[$iface]:-}"

    if [[ -z "$v4_raw" ]]; then
        echo "ERROR: alloc_client_ip_v4(): missing IPv4 for iface='$iface'" >&2
        return 1
    fi

    local base="${v4_raw%/*}"
    local host_oct; host_oct=$(hash_to_host_octet "${iface}:${name}")
    echo "${base%.*}.${host_oct}"
}

fw_lan() {
    local iface="$1" v4="$2" v6="$3"
    cat <<EOF
iptables -C FORWARD -i $iface -s $v4/32 -o br0 -j ACCEPT 2>/dev/null || iptables -I FORWARD 2 -i $iface -s $v4/32 -o br0 -j ACCEPT
ip6tables -C FORWARD -i $iface -s ${v6}/128 -o br0 -j ACCEPT 2>/dev/null || ip6tables -I FORWARD 2 -i $iface -s ${v6}/128 -o br0 -j ACCEPT
EOF
}

fw_dns_only() {
    local iface="$1" v4="$2" v6="$3" dns4="$4" dns6="$5"
    cat <<EOF
iptables -C FORWARD -i $iface -s $v4/32 -d $dns4/32 -o br0 -j ACCEPT 2>/dev/null || iptables -I FORWARD 2 -i $iface -s $v4/32 -d $dns4/32 -o br0 -j ACCEPT
ip6tables -C FORWARD -i $iface -s ${v6}/128 -d $dns6/128 -o br0 -j ACCEPT 2>/dev/null || ip6tables -I FORWARD 2 -i $iface -s ${v6}/128 -d $dns6/128 -o br0 -j ACCEPT
EOF
}

fw_inet() {
    local iface="$1" v4="$2" v6="$3" lan4="$4" lan6="$5"
    # NOTE: This function only runs for router-terminated interfaces (wgs1).
    # NAS-terminated interfaces (wg7, etc.) are skipped by generate_router_firewall()
    # and their IPv6 internet is handled entirely by NAS nftables NAT66 (homelab_nat6)
    cat <<EOF
iptables -t nat -C POSTROUTING -s $v4/32 -o $wan_if -j MASQUERADE 2>/dev/null || iptables -t nat -I POSTROUTING -s $v4/32 -o $wan_if -j MASQUERADE
iptables -C FORWARD -i $iface -s $v4/32 -o $wan_if ! -d $lan4 -j ACCEPT 2>/dev/null || iptables -I FORWARD 2 -i $iface -s $v4/32 -o $wan_if ! -d $lan4 -j ACCEPT
# IPv6 internet: NAT66 not available on this router (Asus Merlin lacks CONFIG_IP6_NF_NAT).
# REJECT (not DROP) so the client gets an immediate ICMPv6 no-route error and Happy Eyeballs
# retries on IPv4 within ~100ms. Traffic is still routed into the tunnel (no location leak).
# ::/0 remains in wgs1 client AllowedIPs for full tunnel / location privacy.
ip6tables -C FORWARD -i $iface -s ${v6}/128 ! -d $lan6 -j REJECT --reject-with icmp6-no-route 2>/dev/null || ip6tables -I FORWARD 2 -i $iface -s ${v6}/128 ! -d $lan6 -j REJECT --reject-with icmp6-no-route
EOF
}

load_interfaces() {
    while read -r iface host port mtu v4 v6 enabled; do
        # Trim whitespace
        iface="$(echo "$iface" | xargs)"

        # Skip headers (case-insensitive check for 'iface'), comments, or empty lines
        if [[ -z "$iface" ]] || [[ "$iface" =~ ^[#[:space:]]*$ ]] || [[ "${iface,,}" = "iface" ]]; then
            continue
        fi

        IF_HOST["$iface"]="$host"
        IF_PORT["$iface"]="$port"
        IF_ADDR_V4["$iface"]="$v4"
        IF_ADDR_V6["$iface"]="$v6"
        IF_ENABLED["$iface"]="$enabled"
        IF_MTU["$iface"]="$mtu"
    done < "$IFACES_TSV"
}

server_out_path() {
    [[ "${IF_HOST[$1]:-}" == "router" ]] && echo "$OUT_ROUTER/$1.conf" || echo "$OUT_SERVER/$1.conf"
}

# --- 3. Config Generation ---------------------------------------------------

generate_configs() {
    declare -A SERVER_BUFFERS
    local peer_map_tmp=""
    peer_map_tmp=$(mktemp -p "$TMPDIR" homelab.ifc.tmp.XXXXXX)
    printf "pubkey\tname\tiface\tipv4\tipv6\taccess\tlan\n" > "$peer_map_tmp"

    for iface in $(printf '%s\n' "${!IF_ENABLED[@]}" | sort); do
        # Skip empty, header, or bogus iface keys
        if [[ -z "$iface" ]] || [[ "$iface" == "iface" ]] || [[ "$iface" == "enabled" ]]; then
            continue
        fi

        [[ "${IF_ENABLED[$iface]}" != "1" ]] && continue

        local kb="$KEY_DIR/servers/$iface"
        local host="${IF_HOST[$iface]:-}"
        local priv pub

        if [[ "$host" == "router" ]]; then
            # Router keys come from nvram
            priv=$("${ROUTER_SSH_CMD[@]}" "nvram get ${iface}_priv")
            pub=$("${ROUTER_SSH_CMD[@]}" "nvram get ${iface}_pub")
            [[ -z "$priv" || -z "$pub" ]] && { echo "ERROR: Missing router keys for $iface"; exit 1; }
            # Use printf to avoid interpreting backslash sequences in the raw keys (e.g. \n in base64)
            (umask 077; printf '%s\n' "$priv" > "$kb.key")
            printf '%s\n' "$pub"  > "$kb.pub"
        else
            # NAS/server keys generated locally
            [[ ! -f "$kb.key" ]] && { umask 077; wg genkey | tee "$kb.key" | wg pubkey > "$kb.pub"; }
            priv=$(<"$kb.key")
        fi

        local v6_raw="${IF_ADDR_V6[$iface]:-}"
        local v6_prefix="${v6_raw%%::*}"

        # Router gets RAW wg config (NO Address=)
        # NAS/server keeps wg-quick config (WITH Address=)
        #
        if [[ "$host" == "router" ]]; then
            SERVER_BUFFERS[$iface]=$(cat <<EOF
[Interface]
PrivateKey = $priv
ListenPort = ${IF_PORT[$iface]:-}
EOF
)
        else
            SERVER_BUFFERS[$iface]=$(cat <<EOF
[Interface]
Address = ${IF_ADDR_V4[$iface]:-}, ${v6_prefix}::1/64
ListenPort = ${IF_PORT[$iface]:-}
PrivateKey = $priv
EOF
)
        fi
    done

    #
    # --- CLIENT GENERATION ---
    #
    # LAN routes (LAN_NET/LAN6_NET) may be claimed by only ONE peer per
    # interface: the kernel cryptokey routing table rejects duplicate
    # prefixes, and wg setconf silently keeps the last claim. Assign
    # them to the last Windows full-tunnel peer per interface so the
    # generated config is deterministic and matches runtime.
    declare -A LAN_OWNER
    while IFS=$'\t' read -r _name _os _iface _mode _lan _enabled _rest; do
        _name="$(echo "$_name" | xargs)"; _iface="$(echo "$_iface" | xargs)"
        [[ -z "$_name" || "${_name,,}" == "name" || "${_iface,,}" == "iface" || "$_name" == "#"* ]] && continue
        [[ "$_os" == "windows" && "$_mode" == "full" ]] && LAN_OWNER["$_iface"]="$_name"
    done < <(grep -vE '^\s*(#|name|$)' "$CLIENTS_TSV")

# shellcheck disable=SC2034
    while IFS=$'\t' read -r name os iface mode lan enabled rest; do
        # Trim whitespace
        name="$(echo "$name" | xargs)"
        iface="$(echo "$iface" | xargs)"
        local acc="$mode"

        # Skip header, comments, or empty name/iface
        if [[ -z "$name" ]] || [[ "${name,,}" == "name" ]] || [[ "${iface,,}" == "iface" ]] || [[ "$name" == "#"* ]]; then
            continue
        fi

        local ck="$KEY_DIR/clients/$name"
        if [[ ! -f "$ck.key" && -f "$ck.pub" ]]; then
            # BYOK profile: client enrolled via wg-add-peer-pubkey; it holds
            # the private key, we only have its public half.
            local pubkey; pubkey=$(<"$ck.pub")
            if wg-revoke-is-blocked "$pubkey"; then
                echo "❌ Peer '$name': public key is REVOKED — refusing to generate config." >&2
                echo "   Remove the peer from clients.tsv or un-revoke deliberately." >&2
                exit 1
            fi
        elif [[ ! -f "$ck.key" ]]; then
            { umask 077; wg genkey | tee "$ck.key" | wg pubkey > "$ck.pub"; }
        fi

        local ipv4; ipv4=$(alloc_client_ip_v4 "$iface" "$name")
        local o3 o4 host_hex
        o3=$(echo "$ipv4" | cut -d. -f3)
        o4=$(echo "$ipv4" | cut -d. -f4)
        host_hex=$(printf '%04x' $(( (o3<<8) + o4 )))

        local v6_raw="${IF_ADDR_V6[$iface]:-}"
        local v6_prefix="${v6_raw%%::*}"
        local ipv6="${v6_prefix}::${host_hex}"

        # Endpoint MUST always be the bare domain (WAN IP, no split-horizon override).
        # Using IF_HOST[iface].domain (e.g. router.bardi.ch) is wrong for LAN clients because
        # Unbound's split-horizon returns the router's *internal* IP, causing the
        # Wireguard handshake to target the wrong host and silently black-hole.
        local endpoint_host="${DNS_TOPDOMAIN_NAME}"

		# PSK lifecycle contract:
		#
		# Source of truth:
		#   secrets.enc.yaml
		#
		# Runtime cache:
		#   /run/homelab/wireguard/psk/*.psk
		#
		# Rotation:
		#   1. wg genpsk
		#   2. make secrets-edit
		#   3. update wireguard_psk_<peer> in secrets.enc.yaml
		#   4. make wg-generate
		#   5. deploy updated configs
		#
		# Never edit rendered .psk files directly.
		local PSK_FILE="${WG_PSK_DIR}/${name}.psk"

		if [ ! -f "$PSK_FILE" ]; then
			echo "❌ Missing PSK: $PSK_FILE" >&2
			exit 1
		fi

		local PSK_VALUE
		PSK_VALUE="$(<"$PSK_FILE")"
        # PSK_VALUE is now available for both router + client config blocks

        # BYOK peers hold the private key themselves — we only render the
        # router/NAS-side peer entry plus a client-side instruction file.
        if [[ -f "$ck.key" ]]; then
            install_content "$OUT_CLIENTS/$name.conf" "0600" <<EOF
[Interface]
# Device = ${name}
PrivateKey = $(<"$ck.key")
Address = ${ipv4}/32, ${ipv6}/128
DNS = $(
    case "$os" in
        android|iphone)
            # Mobile-safe DNS: pure IPs only, fastest-first (NAS IPv6 ➡️ Router IPv4)
            echo "${WG_DNS_NAS_IPV6}, ${WG_DNS_ROUTER_IPV4}"
            ;;
        *)
            # Full DNS for Linux/Windows: includes DoH/DoT ports
            echo "${WG_DOH_IPV4}, ${WG_DOH_IPV6}, ${WG_DNS_ROUTER_IPV4}, ${WG_DNS_NAS_IPV6}"
            ;;
    esac
)
$( if [[ "$os" == "windows" && "${IF_HOST[$iface]}" == "router" ]]; then
       printf "Table = auto"
   elif [[ "$os" == "windows" && "${IF_HOST[$iface]}" == "nas" && "$acc" == "full" ]]; then
       printf "Table = auto"
   elif [[ "$os" == "windows" && "${IF_HOST[$iface]}" == "nas" ]]; then
       printf "Table = off"
   fi )
[Peer]
PublicKey = $(<"$KEY_DIR/servers/$iface.pub")
PresharedKey = $PSK_VALUE
Endpoint = ${endpoint_host}:${IF_PORT[$iface]}
AllowedIPs = $(
    if [[ "$acc" == "full" ]]; then
        # LAN-friendly full tunnel:
        # - WAN routed through WG
        # - LAN stays local (no routing conflict)
        # - IPv6 full tunnel without blackhole (split default route)
        echo "0.0.0.0/1, 128.0.0.0/1, ::/1, 8000::/1"
    else
        # Restricted mode: only WG subnet + LAN
        echo "$(ipv4_network "${IF_ADDR_V4[$iface]}"), ${IF_ADDR_V6[$iface]}, 10.89.12.0/24, fd89:7a3b:42c0::/64"
    fi
)
PersistentKeepalive = 25
EOF
        else
            # BYOK: no client .conf (client already has the keypair). Emit an
            # import snippet the user merges into the client-side config.
            install_content "$OUT_CLIENTS/$name.byok.md" "0644" <<EOF
# $name — BYOK profile (private key held by the client, not here)
#
# Tunnel address : ${ipv4}/32, ${ipv6}/128
# Endpoint       : ${endpoint_host}:${IF_PORT[$iface]}
# DNS            : ${WG_DOH_IPV4}, ${WG_DOH_IPV6}, ${WG_DNS_ROUTER_IPV4}, ${WG_DNS_NAS_IPV6}
# Server pubkey  : $(<"$KEY_DIR/servers/$iface.pub")
# PSK            : stored in SOPS (wireguard_psk_${name//-/_}); NOT printed here.
#                  Retrieve with: sudo grep wireguard_psk_ /run/… or sops -d secrets.enc.yaml
#
# In the client's [Interface] use Address/DNS above plus the client's own
# PrivateKey. In [Peer] use PublicKey/Endpoint above plus the PSK.
# AllowedIPs (mode=${acc}): $(
    if [[ "$acc" == "full" ]]; then
        echo "0.0.0.0/1, 128.0.0.0/1, ::/1, 8000::/1"
    else
        echo "$(ipv4_network "${IF_ADDR_V4[$iface]}"), ${IF_ADDR_V6[$iface]}, 10.89.12.0/24, fd89:7a3b:42c0::/64"
    fi
)
EOF
        fi
    # -------------------------------
    # Compute router AllowedIPs safely
    # -------------------------------
    if [[ "$os" == "windows" && "$acc" == "full" && "${LAN_OWNER[$iface]:-}" == "$name" ]]; then
        # Full tunnel Windows client designated LAN owner for this interface
        ROUTER_ALLOWEDIPS="${ipv4}/32, ${ipv6}/128, 10.89.12.0/24, fd89:7a3b:42c0::/64"
    else
        # Default restricted client (incl. non-owner full-tunnel peers:
        # duplicate LAN prefixes are rejected by the kernel)
        ROUTER_ALLOWEDIPS="${ipv4}/32, ${ipv6}/128"
    fi

    SERVER_BUFFERS[$iface]+=$'\n\n'"[Peer]
# $name
PublicKey = $(<"$ck.pub")
PresharedKey = $PSK_VALUE
AllowedIPs = ${ROUTER_ALLOWEDIPS}"
        printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\n" \
            "$(<"$ck.pub")" "$name" "$iface" "$ipv4" "${ipv6}" "$acc" "$lan" >> "$peer_map_tmp"
    done < <(grep -vE '^\s*(#|name|$)' "$CLIENTS_TSV")

    #
    # --- WRITE SERVER CONFIGS ---
    #
    for iface in "${!SERVER_BUFFERS[@]}"; do
        echo "${SERVER_BUFFERS[$iface]}" | install_content "$(server_out_path "$iface")" "0640"
    done

    install_content "$OUTPUT_DIR/peer-map.tsv" "0644" < "$peer_map_tmp"
    [[ -n "${peer_map_tmp:-}" ]] && rm -f "$peer_map_tmp"

    # Guard: the router firewall generator consumes peer-map.tsv; an empty
    # map would silently emit a firewall that drops all WG ingress.
    if [[ ! -s "$OUTPUT_DIR/peer-map.tsv" ]] \
        || [[ "$(wc -l < "$OUTPUT_DIR/peer-map.tsv")" -le 1 ]]; then
        echo "❌ peer-map.tsv is empty — check clients.tsv and IF_ENABLED" >&2
        exit 1
    fi
}

# --- 2b. Revocation ---------------------------------------------------------
# Blocklist of revoked client public keys (sha256 fingerprints, one per line,
# with optional trailing comment). Managed by wg-revoke-peer. Enforced in
# generate_configs(): a revoked BYOK pubkey can never be reused or re-enrolled.

REVOCATION_LIST="${REVOKED_PUBKEYS}"

wg_revoke_fingerprint() {
    printf '%s' "$1" | sha256sum | cut -c1-16
}

wg-revoke-is-blocked() {
    local fp; fp=$(wg_revoke_fingerprint "$1")
    [[ -f "$REVOCATION_LIST" ]] && grep -qE "^${fp}([[:space:]]|$)" "$REVOCATION_LIST"
}

# --- 4. Firewall Generation -------------------------------------------------

generate_router_firewall() {
    local fw_out="$OUT_ROUTER/wg-firewall.sh"

    local dns_v4="$LAN_NAS"
    local dns_v6="$LAN6_NAS"
    local lan_v4="$LAN_NET"
    local lan_v6="$LAN6_NET"
    local wan_if="$ROUTER_WAN_IFACE"

    local peer_map_local="" tmp=""
    peer_map_local=$(mktemp -p "$TMPDIR" homelab.ifc.tmp.XXXXXX)
    tmp=$(mktemp -p "$TMPDIR" homelab.ifc.tmp.XXXXXX)
    trap 'rm -f "${peer_map_local:-}" "${tmp:-}"' EXIT

    cat "$OUTPUT_DIR/peer-map.tsv" > "$peer_map_local"

    local buffer
    buffer=$(cat <<'EOF'
#!/bin/sh
# Generated - DO NOT EDIT
set -e

ip link show wgs1 >/dev/null 2>&1 || exit 0

# Ensure conntrack rule exists
iptables -C FORWARD -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT 2>/dev/null || \
iptables -I FORWARD 1 -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
ip6tables -C FORWARD -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT 2>/dev/null || \
ip6tables -I FORWARD 1 -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT

# --- Cleanup old WG rules ---
# Matches the current wgs1 subnet (10.101.0.0/24, fd89:7a3b:42c0:101::/64)
# and the retired legacy subnet 10.89.101.0/24 so both generations are
# removed on every apply.
iptables -S FORWARD | grep -E 'wgs1|10\.89\.101|10\.101\.' | sed 's/^-A/iptables -D/' | sh
iptables -t nat -S POSTROUTING | grep -E '10\.89\.101|10\.101\.' | sed 's/^-A/iptables -t nat -D/' | sh

# --- Dynamic WG zone rule placement ---
# Find conntrack rule index on router (BusyBox-safe)
CT_LINE="$(iptables -S FORWARD 2>/dev/null | awk '/ctstate ESTABLISHED,RELATED/ {print NR; exit}')"
if [ -z "$CT_LINE" ]; then CT_LINE=1; fi

# Insert WG rules immediately after conntrack
# Zone rules: tunnel egress and LAN->tunnel initiation.
# NO blanket '-i wgs1 -j ACCEPT' or '-i wgs1 -o br0 -j ACCEPT':
# iptables evaluates first-match, so a blanket accept would shadow the
# per-peer access profiles emitted below (e.g. let a dns-only peer reach
# the whole LAN). Unmatched WG ingress is denied by the terminal DROP
# emitted after the per-peer rules.
iptables -C FORWARD -o wgs1 -j ACCEPT 2>/dev/null || iptables -I FORWARD $((CT_LINE+1)) -o wgs1 -j ACCEPT
iptables -C FORWARD -i br0 -o wgs1 -j ACCEPT 2>/dev/null || iptables -I FORWARD $((CT_LINE+2)) -i br0 -o wgs1 -j ACCEPT

# --- HARD BLOCK: SSH ON WAN (port 2222) ---
# Security-critical: keep out of the per-peer loop so it never regresses.
iptables -C INPUT -p tcp --dport 2222 ! -i br0 -j DROP 2>/dev/null || \
iptables -I INPUT 1 -p tcp --dport 2222 ! -i br0 -j DROP
ip6tables -C INPUT -p tcp --dport 2222 ! -i br0 -j DROP 2>/dev/null || \
ip6tables -I INPUT 1 -p tcp --dport 2222 ! -i br0 -j DROP
EOF
)

    for iface in $(printf '%s\n' "${!IF_HOST[@]}" | sort); do
        [[ "${IF_HOST[$iface]}" != "router" ]] && continue
        local port="${IF_PORT[$iface]}"
        local mtu="${IF_MTU[$iface]}"

        buffer+=$'\n'"# --- ${iface} (Port ${port}) ---"
        buffer+=$'\n'"ip link set dev ${iface} mtu ${mtu} 2>/dev/null || true"

        buffer+=$'\n'"iptables -C INPUT -p udp --dport ${port} -j ACCEPT 2>/dev/null || iptables -I INPUT 1 -p udp --dport ${port} -j ACCEPT"
        buffer+=$'\n'"ip6tables -C INPUT -p udp --dport ${port} -j ACCEPT 2>/dev/null || ip6tables -I INPUT 1 -p udp --dport ${port} -j ACCEPT"

        while IFS=$'\t' read -r pub name ifc v4 v6 acc lan; do
            [[ "$ifc" != "$iface" ]] && continue

            if [[ "$lan" == "1" ]]; then
                buffer+=$'\n'"$(fw_lan "$iface" "$v4" "${v6}")"
            else
                buffer+=$'\n'"$(fw_dns_only "$iface" "$v4" "${v6}" "$dns_v4" "$dns_v6")"
            fi

            if [[ "$acc" == "full" ]]; then
                buffer+=$'\n'"$(fw_inet "$iface" "$v4" "${v6}" "$lan_v4" "$lan_v6")"
                # NAT66 for IPv6 WAN
                #buffer+=$'\n'"ip6tables -t nat -C POSTROUTING -s fd89:7a3b:42c0:101::/64 -o eth0 -j MASQUERADE 2>/dev/null || ip6tables -t nat -A POSTROUTING -s fd89:7a3b:42c0:101::/64 -o eth0 -j MASQUERADE"
                # NAT66 intentionally NOT generated:
                # Asus Merlin (RT-AX86U) kernel lacks CONFIG_IP6_NF_NAT.
                # The ip6tables nar table does not exist on this router.
                #
                # IPv6 internet for wgs1 clients is rejected at the router (ICMPv6 no-route);
                # OD Happy Eyeballs falls back to IPv4 in ~100ms. No black hole, no location leak.
                # wg7 IPv6 internet is unaffected - it is NAS-terminated and uses NAS NAT66.
            fi
        done < <(grep -vE '^(#|pubkey)' "$peer_map_local" || true)
    done

    # Terminal deny: anything from WG ingress that no per-peer rule matched
    # is dropped (fail-closed). Counter keeps the chain observable.
    buffer+=$'\n'"iptables -C FORWARD -i wgs1 -j DROP 2>/dev/null || iptables -A FORWARD -i wgs1 -j DROP"
    buffer+=$'\n'"ip6tables -C FORWARD -i wgs1 -j DROP 2>/dev/null || ip6tables -A FORWARD -i wgs1 -j DROP"

    # IPv6 default route via wgs1: hand-added to the deployed artifact when
    # Merlin drops the IPv6 default route; preserved here so regeneration
    # does not lose it. Idempotent.
    buffer+=$'\n'
    buffer+=$(cat <<'EOF'

# ------------------------------------------------------------
# Install IPv6 default route for WireGuard server (wgs1)
# ------------------------------------------------------------
if ! ip -6 route show default | grep -q "dev wgs1"; then
    ip -6 route add default dev wgs1 2>/dev/null || true
fi
EOF
)

    printf "%s\n" "$buffer" > "$tmp"

    if [[ ! -f "$fw_out" ]] || ! cmp -s "$tmp" "$fw_out"; then
            install_content "$fw_out" "0755" < "$tmp"
            chmod +r "$fw_out"
    fi
}

# --- 6. Main ---------------------------------------------------------------

main() {
    load_interfaces
    generate_configs
    generate_router_firewall
}

main "$@"
