#!/usr/bin/env bash
set -euo pipefail
umask 077

OUT="${1:?snapshot dir required}"
[ -d "$OUT" ] || mkdir -p "$OUT"

# Snapshot runtime network state in a canonical, volatile-free form.
#
# Rationale: before/after snapshots are taken seconds apart. Raw output
# embeds constantly-counting fields — WG handshake timestamps + transfer
# counters, RA address lifetimes (valid_lft/preferred_lft NNNsec), and RA
# route expiry (expires NNNsec) — so two snapshots of a *converged* host
# still differ on nearly every run. Stripping the volatile numeric fields
# lets the diff report genuine topology/address changes only.

# WireGuard runtime (canonical, order-independent).
# Identity columns only: interface/pubkey/listen-port (+allowed-ips via
# column position); drop volatile handshake/counter columns. Non-peer
# (interface header) lines with fewer columns pass through untouched.
wg show all dump \
	| awk '{ if (NF >= 5) { print $1, $2, $3, $4, $5 } else { print $0 } }' \
	| sort >"$OUT/wg.dump"

# IP addresses (canonical) — neutralize RA lifetime countdowns.
ip -o addr show \
	| sed -E 's/(valid_lft|preferred_lft) [0-9]+sec/\1 volatile/g' \
	| sort >"$OUT/ip.addr"

# Routes (canonical) — neutralize RA route expiry countdowns (v6 only;
# v4 routes from DHCP use metric, which is stable and worth keeping).
ip route show table main | sort >"$OUT/route.v4"
ip -6 route show table main \
	| sed -E 's/expires [0-9]+(sec|min|hr)/expires volatile/g' \
	| sort >"$OUT/route.v6"
