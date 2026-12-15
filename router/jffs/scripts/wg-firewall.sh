#!/bin/sh
# wg-firewall.sh, generated - DO NOT EDIT
set -e

# Skip firewall rendering until WireGuard is available.
# This is expected during early boot before wgs1 is created.
ip link show wgs1 >/dev/null 2>&1 || {
    logger -t wg-firewall "wgs1 not present yet"
    exit 0
}

# Basic State Tracking
iptables -C FORWARD -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
ip6tables -C FORWARD -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT 2>/dev/null || ip6tables -I FORWARD 1 -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
# Zone rules: tunnel egress and LAN->tunnel initiation.
# No blanket -i wgs1 accept (see generator rationale); unmatched WG ingress drops below.
iptables -C FORWARD -o wgs1 -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -o wgs1 -j ACCEPT
iptables -C FORWARD -i br0 -o wgs1 -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -i br0 -o wgs1 -j ACCEPT
# --- wgs1 (Port 51819) ---
iptables -C INPUT -p udp --dport 51819 -j ACCEPT 2>/dev/null || iptables -I INPUT 1 -p udp --dport 51819 -j ACCEPT
ip6tables -C INPUT -p udp --dport 51819 -j ACCEPT 2>/dev/null || ip6tables -I INPUT 1 -p udp --dport 51819 -j ACCEPT

# --- HARD BLOCK: SSH ON WAN (port 2222) ---
iptables -C INPUT -p tcp --dport 2222 ! -i br0 -j DROP 2>/dev/null || \
iptables -I INPUT 1 -p tcp --dport 2222 ! -i br0 -j DROP

ip6tables -C INPUT -p tcp --dport 2222 ! -i br0 -j DROP 2>/dev/null || \
ip6tables -I INPUT 1 -p tcp --dport 2222 ! -i br0 -j DROP

iptables -C FORWARD -i wgs1 -s 10.89.101.240/32 -o br0 -j ACCEPT 2>/dev/null || iptables -I FORWARD 2 -i wgs1 -s 10.89.101.240/32 -o br0 -j ACCEPT
# NOTE (Julien, 2026-06-30):
# This per-client IPv6 FORWARD rule was auto-generated with a malformed IPv6 literal.
# ip6tables parses part of the address as an option (e.g., "-::65f0"), causing firewall-start to abort.
# The rule is commented out as a hotfix to allow the router firewall to load cleanly.
# WG IPv6 routing remains functional because WGSF6 handles global WG IPv6 forwarding.
# Once the homelab WG config generator is patched to emit correct IPv6 literals,
# this line can be safely re-enabled.
#ip6tables -C FORWARD -i wgs1 -s fd89:7a3b:42c0:101::65f0/128 -o br0 -j ACCEPT 2>/dev/null || ip6tables -I FORWARD 2 -i wgs1 -s fd89:7a3b:42c0:101::65f0/128 -o br0 -j ACCEPT
iptables -t nat -C POSTROUTING -s 10.89.101.240/32 -j MASQUERADE 2>/dev/null || iptables -t nat -I POSTROUTING -s 10.89.101.240/32 -j MASQUERADE
iptables -C FORWARD -i wgs1 -s 10.89.101.240/32 ! -d 10.89.12.0/24 -j ACCEPT 2>/dev/null || iptables -I FORWARD 2 -i wgs1 -s 10.89.101.240/32 ! -d 10.89.12.0/24 -j ACCEPT
ip6tables -C FORWARD -i wgs1 -s fd89:7a3b:42c0:101::65f0/128 ! -d fd89:7a3b:42c0::/64 -j ACCEPT 2>/dev/null || ip6tables -I FORWARD 2 -i wgs1 -s fd89:7a3b:42c0:101::65f0/128 ! -d fd89:7a3b:42c0::/64 -j ACCEPT
iptables -C FORWARD -i wgs1 -s 10.89.101.10/32 -o br0 -j ACCEPT 2>/dev/null || iptables -I FORWARD 2 -i wgs1 -s 10.89.101.10/32 -o br0 -j ACCEPT
ip6tables -C FORWARD -i wgs1 -s fd89:7a3b:42c0:101::650a/128 -o br0 -j ACCEPT 2>/dev/null || ip6tables -I FORWARD 2 -i wgs1 -s fd89:7a3b:42c0:101::650a/128 -o br0 -j ACCEPT
iptables -t nat -C POSTROUTING -s 10.89.101.10/32 -j MASQUERADE 2>/dev/null || iptables -t nat -I POSTROUTING -s 10.89.101.10/32 -j MASQUERADE
iptables -C FORWARD -i wgs1 -s 10.89.101.10/32 ! -d 10.89.12.0/24 -j ACCEPT 2>/dev/null || iptables -I FORWARD 2 -i wgs1 -s 10.89.101.10/32 ! -d 10.89.12.0/24 -j ACCEPT
ip6tables -C FORWARD -i wgs1 -s fd89:7a3b:42c0:101::650a/128 ! -d fd89:7a3b:42c0::/64 -j ACCEPT 2>/dev/null || ip6tables -I FORWARD 2 -i wgs1 -s fd89:7a3b:42c0:101::650a/128 ! -d fd89:7a3b:42c0::/64 -j ACCEPT
iptables -C FORWARD -i wgs1 -s 10.89.101.133/32 -o br0 -j ACCEPT 2>/dev/null || iptables -I FORWARD 2 -i wgs1 -s 10.89.101.133/32 -o br0 -j ACCEPT
ip6tables -C FORWARD -i wgs1 -s fd89:7a3b:42c0:101::6585/128 -o br0 -j ACCEPT 2>/dev/null || ip6tables -I FORWARD 2 -i wgs1 -s fd89:7a3b:42c0:101::6585/128 -o br0 -j ACCEPT
iptables -t nat -C POSTROUTING -s 10.89.101.133/32 -j MASQUERADE 2>/dev/null || iptables -t nat -I POSTROUTING -s 10.89.101.133/32 -j MASQUERADE
iptables -C FORWARD -i wgs1 -s 10.89.101.133/32 ! -d 10.89.12.0/24 -j ACCEPT 2>/dev/null || iptables -I FORWARD 2 -i wgs1 -s 10.89.101.133/32 ! -d 10.89.12.0/24 -j ACCEPT
ip6tables -C FORWARD -i wgs1 -s fd89:7a3b:42c0:101::6585/128 ! -d fd89:7a3b:42c0::/64 -j ACCEPT 2>/dev/null || ip6tables -I FORWARD 2 -i wgs1 -s fd89:7a3b:42c0:101::6585/128 ! -d fd89:7a3b:42c0::/64 -j ACCEPT
iptables -C FORWARD -i wgs1 -s 10.89.101.37/32 -o br0 -j ACCEPT 2>/dev/null || iptables -I FORWARD 2 -i wgs1 -s 10.89.101.37/32 -o br0 -j ACCEPT
ip6tables -C FORWARD -i wgs1 -s fd89:7a3b:42c0:101::6525/128 -o br0 -j ACCEPT 2>/dev/null || ip6tables -I FORWARD 2 -i wgs1 -s fd89:7a3b:42c0:101::6525/128 -o br0 -j ACCEPT
iptables -t nat -C POSTROUTING -s 10.89.101.37/32 -j MASQUERADE 2>/dev/null || iptables -t nat -I POSTROUTING -s 10.89.101.37/32 -j MASQUERADE
iptables -C FORWARD -i wgs1 -s 10.89.101.37/32 ! -d 10.89.12.0/24 -j ACCEPT 2>/dev/null || iptables -I FORWARD 2 -i wgs1 -s 10.89.101.37/32 ! -d 10.89.12.0/24 -j ACCEPT
ip6tables -C FORWARD -i wgs1 -s fd89:7a3b:42c0:101::6525/128 ! -d fd89:7a3b:42c0::/64 -j ACCEPT 2>/dev/null || ip6tables -I FORWARD 2 -i wgs1 -s fd89:7a3b:42c0:101::6525/128 ! -d fd89:7a3b:42c0::/64 -j ACCEPT
iptables -C FORWARD -i wgs1 -s 10.89.101.241/32 -d 10.89.12.4/32 -o br0 -j ACCEPT 2>/dev/null || iptables -I FORWARD 2 -i wgs1 -s 10.89.101.241/32 -d 10.89.12.4/32 -o br0 -j ACCEPT
ip6tables -C FORWARD -i wgs1 -s fd89:7a3b:42c0:101::65f1/128 -d fd89:7a3b:42c0::4/128 -o br0 -j ACCEPT 2>/dev/null || ip6tables -I FORWARD 2 -i wgs1 -s fd89:7a3b:42c0:101::65f1/128 -d fd89:7a3b:42c0::4/128 -o br0 -j ACCEPT
iptables -t nat -C POSTROUTING -s 10.89.101.241/32 -j MASQUERADE 2>/dev/null || iptables -t nat -I POSTROUTING -s 10.89.101.241/32 -j MASQUERADE
iptables -C FORWARD -i wgs1 -s 10.89.101.241/32 ! -d 10.89.12.0/24 -j ACCEPT 2>/dev/null || iptables -I FORWARD 2 -i wgs1 -s 10.89.101.241/32 ! -d 10.89.12.0/24 -j ACCEPT
ip6tables -C FORWARD -i wgs1 -s fd89:7a3b:42c0:101::65f1/128 ! -d fd89:7a3b:42c0::/64 -j ACCEPT 2>/dev/null || ip6tables -I FORWARD 2 -i wgs1 -s fd89:7a3b:42c0:101::65f1/128 ! -d fd89:7a3b:42c0::/64 -j ACCEPT
iptables -C FORWARD -i wgs1 -s 10.89.101.165/32 -d 10.89.12.4/32 -o br0 -j ACCEPT 2>/dev/null || iptables -I FORWARD 2 -i wgs1 -s 10.89.101.165/32 -d 10.89.12.4/32 -o br0 -j ACCEPT
ip6tables -C FORWARD -i wgs1 -s fd89:7a3b:42c0:101::65a5/128 -d fd89:7a3b:42c0::4/128 -o br0 -j ACCEPT 2>/dev/null || ip6tables -I FORWARD 2 -i wgs1 -s fd89:7a3b:42c0:101::65a5/128 -d fd89:7a3b:42c0::4/128 -o br0 -j ACCEPT
iptables -t nat -C POSTROUTING -s 10.89.101.165/32 -j MASQUERADE 2>/dev/null || iptables -t nat -I POSTROUTING -s 10.89.101.165/32 -j MASQUERADE
iptables -C FORWARD -i wgs1 -s 10.89.101.165/32 ! -d 10.89.12.0/24 -j ACCEPT 2>/dev/null || iptables -I FORWARD 2 -i wgs1 -s 10.89.101.165/32 ! -d 10.89.12.0/24 -j ACCEPT
ip6tables -C FORWARD -i wgs1 -s fd89:7a3b:42c0:101::65a5/128 ! -d fd89:7a3b:42c0::/64 -j ACCEPT 2>/dev/null || ip6tables -I FORWARD 2 -i wgs1 -s fd89:7a3b:42c0:101::65a5/128 ! -d fd89:7a3b:42c0::/64 -j ACCEPT
iptables -C FORWARD -i wgs1 -s 10.89.101.227/32 -d 10.89.12.4/32 -o br0 -j ACCEPT 2>/dev/null || iptables -I FORWARD 2 -i wgs1 -s 10.89.101.227/32 -d 10.89.12.4/32 -o br0 -j ACCEPT
ip6tables -C FORWARD -i wgs1 -s fd89:7a3b:42c0:101::65e3/128 -d fd89:7a3b:42c0::4/128 -o br0 -j ACCEPT 2>/dev/null || ip6tables -I FORWARD 2 -i wgs1 -s fd89:7a3b:42c0:101::65e3/128 -d fd89:7a3b:42c0::4/128 -o br0 -j ACCEPT
iptables -t nat -C POSTROUTING -s 10.89.101.227/32 -j MASQUERADE 2>/dev/null || iptables -t nat -I POSTROUTING -s 10.89.101.227/32 -j MASQUERADE
iptables -C FORWARD -i wgs1 -s 10.89.101.227/32 ! -d 10.89.12.0/24 -j ACCEPT 2>/dev/null || iptables -I FORWARD 2 -i wgs1 -s 10.89.101.227/32 ! -d 10.89.12.0/24 -j ACCEPT
ip6tables -C FORWARD -i wgs1 -s fd89:7a3b:42c0:101::65e3/128 ! -d fd89:7a3b:42c0::/64 -j ACCEPT 2>/dev/null || ip6tables -I FORWARD 2 -i wgs1 -s fd89:7a3b:42c0:101::65e3/128 ! -d fd89:7a3b:42c0::/64 -j ACCEPT
iptables -C FORWARD -i wgs1 -s 10.89.101.95/32 -d 10.89.12.4/32 -o br0 -j ACCEPT 2>/dev/null || iptables -I FORWARD 2 -i wgs1 -s 10.89.101.95/32 -d 10.89.12.4/32 -o br0 -j ACCEPT
ip6tables -C FORWARD -i wgs1 -s fd89:7a3b:42c0:101::655f/128 -d fd89:7a3b:42c0::4/128 -o br0 -j ACCEPT 2>/dev/null || ip6tables -I FORWARD 2 -i wgs1 -s fd89:7a3b:42c0:101::655f/128 -d fd89:7a3b:42c0::4/128 -o br0 -j ACCEPT
iptables -t nat -C POSTROUTING -s 10.89.101.95/32 -j MASQUERADE 2>/dev/null || iptables -t nat -I POSTROUTING -s 10.89.101.95/32 -j MASQUERADE
iptables -C FORWARD -i wgs1 -s 10.89.101.95/32 ! -d 10.89.12.0/24 -j ACCEPT 2>/dev/null || iptables -I FORWARD 2 -i wgs1 -s 10.89.101.95/32 ! -d 10.89.12.0/24 -j ACCEPT
ip6tables -C FORWARD -i wgs1 -s fd89:7a3b:42c0:101::655f/128 ! -d fd89:7a3b:42c0::/64 -j ACCEPT 2>/dev/null || ip6tables -I FORWARD 2 -i wgs1 -s fd89:7a3b:42c0:101::655f/128 ! -d fd89:7a3b:42c0::/64 -j ACCEPT

# Terminal deny: unmatched WG ingress drops (fail-closed)
iptables -C FORWARD -i wgs1 -j DROP 2>/dev/null || iptables -A FORWARD -i wgs1 -j DROP
ip6tables -C FORWARD -i wgs1 -j DROP 2>/dev/null || ip6tables -A FORWARD -i wgs1 -j DROP

# ------------------------------------------------------------
# Install IPv6 default route for WireGuard server (wgs1)
# ------------------------------------------------------------

# Only install if missing (idempotent)
if ! ip -6 route show default | grep -q "dev wgs1"; then
    echo "[wg-firewall] installing IPv6 default route via wgs1"
    ip -6 route add default dev wgs1 2>/dev/null || true
fi
