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
# --- wgs1 (Port 51819) ---
ip link set dev wgs1 mtu 1420 2>/dev/null || true
iptables -C INPUT -p udp --dport 51819 -j ACCEPT 2>/dev/null || iptables -I INPUT 1 -p udp --dport 51819 -j ACCEPT
ip6tables -C INPUT -p udp --dport 51819 -j ACCEPT 2>/dev/null || ip6tables -I INPUT 1 -p udp --dport 51819 -j ACCEPT

# Terminal deny: anything from WG ingress that no per-peer rule matched
# is dropped (fail-closed). Counter keeps the chain observable.
iptables -C FORWARD -i wgs1 -j DROP 2>/dev/null || iptables -A FORWARD -i wgs1 -j DROP
ip6tables -C FORWARD -i wgs1 -j DROP 2>/dev/null || ip6tables -A FORWARD -i wgs1 -j DROP

# ------------------------------------------------------------
# Install IPv6 default route for WireGuard server (wgs1)
# ------------------------------------------------------------
if ! ip -6 route show default | grep -q "dev wgs1"; then
    ip -6 route add default dev wgs1 2>/dev/null || true
fi
