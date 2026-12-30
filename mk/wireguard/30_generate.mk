# --------------------------------------------------------------------
# mk/wireguard/30_generate.mk — WireGuard Config Generation
# --------------------------------------------------------------------

# export RUNTIME_DIR := $(STAMP_DIR_ROOT)/runtime

.PHONY: ensure-wg-key-dirs
ensure-wg-key-dirs: | $(run_as_root)
	@[ -n "$(WG_ROOT)" ] || { \
		echo "ERROR: WG_ROOT is empty — contract violation"; \
		exit 1; \
	}
	@[ -d "$(WG_ROOT)" ] || { \
		echo "ERROR: WG_ROOT directory does not exist: $(WG_ROOT)"; \
		exit 1; \
	}
	@$(run_as_root) install -d -o $(ROOT_UID) -g $(ROOT_GID) -m 700 \
		$(WG_ROOT)/keys/servers \
		$(WG_ROOT)/keys/clients


# --------------------------------------------------------------------
# Verify that every WireGuard peer has a corresponding PSK in SOPS
# --------------------------------------------------------------------

.PHONY: wg-psk-check
wg-psk-check: secrets-ready
	@$(call WITH_SECRETS, bash -euo pipefail -c '\
		while IFS=$$'\''\t'\'' read -r name os iface mode lan enabled; do \
			[ "$${name:-}" = "name" ] && continue; \
			case "$${name:-}" in ""|\#*) continue;; esac; \
			key="wireguard_psk_$$(printf "%s" "$$name" | tr "-" "_")"; \
			value="$$(printenv "$$key" || true)"; \
			[ -n "$$value" ] || { \
				echo "❌ Missing or empty SOPS key: $$key"; \
				exit 1; \
			}; \
		done < "$(WG_ROOT)/input/clients.tsv"; \
		$(VLOG) "🟢 All WireGuard PSKs present in SOPS"; \
	')

# --------------------------------------------------------------------
# Enroll a new WireGuard client: provisions PSK in SOPS and appends to clients.tsv
# Usage: make wg-add-peer NAME=omen-julie-full [OS=windows] [IFACE=wg7] [MODE=full|split] [LAN=1]
# --------------------------------------------------------------------

.PHONY: wg-add-peer
wg-add-peer: secrets-ready $(INSTALL_PATH)/wg-add-peer.sh | $(run_as_root)
	@$(run_as_root) env NAME="$(NAME)" OS="$(OS)" IFACE="$(IFACE)" MODE="$(MODE)" LAN="$(LAN)" WG_ROOT="$(WG_ROOT)" SECRETS_FILE="$(SECRETS_FILE)" SOPS_BIN="$(SOPS_BIN)" SOPS_AGE_PUBKEY_EXPECTED="$(SOPS_AGE_PUBKEY_EXPECTED)" $(INSTALL_PATH)/wg-add-peer.sh

# --------------------------------------------------------------------
# Enroll a BYOK peer: the client supplies its own public key (we never see
# the private key). Provisions PSK in SOPS and appends to clients.tsv.
# Usage: make wg-add-peer-pubkey NAME=<peer> PUBKEY=<base64 pub> [OS=windows] [IFACE=wg7] [MODE=full|split] [LAN=1]
# --------------------------------------------------------------------

.PHONY: wg-add-peer-pubkey
wg-add-peer-pubkey: secrets-ready $(INSTALL_PATH)/wg-add-peer-pubkey.sh | $(run_as_root)
	@$(run_as_root) env NAME="$(NAME)" PUBKEY="$(PUBKEY)" OS="$(OS)" IFACE="$(IFACE)" MODE="$(MODE)" LAN="$(LAN)" WG_ROOT="$(WG_ROOT)" REVOKED_PUBKEYS="$(REVOKED_PUBKEYS)" SECRETS_FILE="$(SECRETS_FILE)" SOPS_BIN="$(SOPS_BIN)" SOPS_AGE_PUBKEY_EXPECTED="$(SOPS_AGE_PUBKEY_EXPECTED)" $(INSTALL_PATH)/wg-add-peer-pubkey.sh

# --------------------------------------------------------------------
# Revoke a peer by NAME: fingerprints its public key into the revocation
# blocklist, removes it from clients.tsv + SOPS, deletes local key material.
# Re-enrollment with the SAME (compromised) key is refused forever.
# Usage: make wg-revoke-peer NAME=<peer> [REASON=<text>]
# --------------------------------------------------------------------

.PHONY: wg-revoke-peer
wg-revoke-peer: $(INSTALL_PATH)/wg-revoke-peer.sh | $(run_as_root)
	@$(run_as_root) env NAME="$(NAME)" REASON="$(REASON)" WG_ROOT="$(WG_ROOT)" REVOKED_PUBKEYS="$(REVOKED_PUBKEYS)" SECRETS_FILE="$(SECRETS_FILE)" SOPS_BIN="$(SOPS_BIN)" SOPS_AGE_PUBKEY_EXPECTED="$(SOPS_AGE_PUBKEY_EXPECTED)" $(INSTALL_PATH)/wg-revoke-peer.sh

# --------------------------------------------------------------------
# Rotate a peer's keypair + PSK in place: the clients.tsv row (iface,
# mode, lan) is preserved, so the hash-derived tunnel IP is unchanged.
# The OLD public key is fingerprinted into security/revoked-pubkeys.txt
# (same blocklist as wg-revoke-peer), so the old key can never be re-enrolled
# or re-activated. Server-generated peers get a fresh local keypair;
# BYOK peers rotate by supplying the client's new PUBKEY.
# Usage: make wg-rotate-peer NAME=<peer> [PUBKEY=<base64 pub>] [REASON=<text>]
# --------------------------------------------------------------------

.PHONY: wg-rotate-peer
wg-rotate-peer: secrets-ready $(INSTALL_PATH)/wg-rotate-peer.sh | $(run_as_root)
	@set -euo pipefail; \
	[ -n "$(NAME)" ] || { echo "usage: make wg-rotate-peer NAME=<peer> [PUBKEY=<base64 pub>] [REASON=<text>]"; exit 1; }; \
	$(call WITH_SECRETS, $(run_as_root) env NAME="$(NAME)" PUBKEY="$(PUBKEY)" REASON="$(REASON)" WG_ROOT="$(WG_ROOT)" REVOKED_PUBKEYS="$(REVOKED_PUBKEYS)" SECRETS_FILE="$(SECRETS_FILE)" SOPS_BIN="$(SOPS_BIN)" SOPS_AGE_PUBKEY_EXPECTED="$(SOPS_AGE_PUBKEY_EXPECTED)" $(INSTALL_PATH)/wg-rotate-peer.sh)

# --------------------------------------------------------------------
# Read-only drift verification: live `wg show all dump` vs compiled
# intent (output/peer-map.tsv joined with input/clients.tsv and
# input/wg-interfaces.tsv). Side-effect free by contract
# (Drift-aware verification & remediation): no install-all prerequisite,
# no remediation — exits 1 with findings + remediation command, 2 when
# verification itself cannot run.
# --------------------------------------------------------------------

.PHONY: wg-drift-verify
wg-drift-verify: $(INSTALL_PATH)/wg-drift-verify.sh | $(run_as_root)
	@$(run_as_root) env WG_ROOT="$(WG_ROOT)" REVOKED_PUBKEYS="$(REVOKED_PUBKEYS)" LAN_NET="$(LAN_NET)" LAN6_NET="$(LAN6_NET)" $(INSTALL_PATH)/wg-drift-verify.sh

# --------------------------------------------------------------------
# Read-only file metadata drift verification (owner/group/mode/content)
# for WireGuard generated artifacts. The manifest is derived from the
# intent TSVs (input/wg-interfaces.tsv, input/clients.tsv) and the
# install_content() contract in scripts/wg-generate-configs.sh
# (owner root, group $(USER_GID), modes 0600/0640/0644/0755). Content
# is checked as "-" (metadata-only): generated configs are not stored
# in the repo, so their content drift is covered by wg-drift-verify
# (runtime vs peer-map.tsv) and by IFC v3 at install time. Side-effect
# free by contract (Drift-aware verification & remediation): no
# install-all prerequisite, no remediation — exits 1 with findings +
# remediation command, 2 when verification itself cannot run.
# --------------------------------------------------------------------

.PHONY: file-drift-verify
file-drift-verify: $(INSTALL_PATH)/file-drift-verify.sh
	@MANIFEST=$$(mktemp); trap 'rm -f "$$MANIFEST"' EXIT; \
	awk -F'\t' -v root="$(ROOT_UID)" -v gid="$(USER_GID)" -v out="$(WG_ROOT)/output" \
		'$$1 !~ /^#/ && $$1 != "" && $$1 != "iface" && $$7 == "1" { \
			if ($$2 == "router") printf "%s/router/%s.conf\t%s\t%s\t0640\t-\n", out, $$1, root, gid; \
			else printf "%s/server/%s.conf\t%s\t%s\t0640\t-\n", out, $$1, root, gid; }' \
		"$(WG_ROOT)/input/wg-interfaces.tsv" > "$$MANIFEST"; \
	awk -F'\t' -v root="$(ROOT_UID)" -v gid="$(USER_GID)" -v out="$(WG_ROOT)/output" -v keys="$(WG_ROOT)/keys/clients" \
		'$$1 !~ /^#/ && $$1 != "" && $$1 != "name" { \
			if (system("test -f " keys "/" $$1 ".key") == 0) \
				printf "%s/clients/%s.conf\t%s\t%s\t0600\t-\n", out, $$1, root, gid; \
			else if (system("test -f " keys "/" $$1 ".pub") == 0) \
				printf "%s/clients/%s.byok.md\t%s\t%s\t0644\t-\n", out, $$1, root, gid; }' \
		"$(WG_ROOT)/input/clients.tsv" >> "$$MANIFEST"; \
	printf '%s/output/peer-map.tsv\t%s\t%s\t0644\t-\n' "$(WG_ROOT)" "$(ROOT_UID)" "$(USER_GID)" >> "$$MANIFEST"; \
	printf '%s/output/router/wg-firewall.sh\t%s\t%s\t0755\t-\n' "$(WG_ROOT)" "$(ROOT_UID)" "$(USER_GID)" >> "$$MANIFEST"; \
	$(INSTALL_PATH)/file-drift-verify.sh "$$MANIFEST"

# --------------------------------------------------------------------
# List revoked public keys
# --------------------------------------------------------------------

.PHONY: wg-revoke-list
wg-revoke-list:
	@if [ ! -f "$(REVOKED_PUBKEYS)" ]; then echo "(no revoked keys)"; else cat "$(REVOKED_PUBKEYS)"; fi

# --------------------------------------------------------------------
# Defense-in-depth: fail if any ACTIVE peer's public key is revoked
# --------------------------------------------------------------------

.PHONY: wg-revoke-check
wg-revoke-check:
	@set -euo pipefail; \
	[ -f "$(REVOKED_PUBKEYS)" ] || exit 0; \
	BAD=0; \
	while IFS='\t' read -r name os iface mode lan enabled; do \
	    case "$$name" in ''|\#) continue;; esac; \
	    [ "$$enabled" = "1" ] || continue; \
	    if [ -f "$(WG_ROOT)/keys/clients/$$name.pub" ]; then \
	        KPUB="$$(cat "$(WG_ROOT)/keys/clients/$$name.pub")"; \
	        FP="$$(printf '%s' "$$KPUB" | sha256sum | cut -c1-16)"; \
	        if grep -qE "^$${FP}([[:space:]]|$$)" "$(REVOKED_PUBKEYS)"; then \
	            echo "❌ Active peer $$name uses a REVOKED key ($$FP)"; BAD=1; \
	        fi; \
	    fi; \
	done < "$(WG_ROOT)/input/clients.tsv"; \
	exit $$BAD

# --------------------------------------------------------------------
# List enrolled WireGuard peers from clients.tsv
# Usage: make wg-list-peers
# --------------------------------------------------------------------

.PHONY: wg-list-peers
wg-list-peers:
	@awk -F'\t' '$$1 !~ /^#/ && $$1 != "" && $$1 != "client" { printf "%-24s %-10s %-6s %-6s lan=%s enabled=%s\n", $$1, $$2, $$3, $$4, $$5, $$6 }' "$(WG_ROOT)/input/clients.tsv"

# --------------------------------------------------------------------
# Render WireGuard PSKs from SOPS
# SOPS is authoritative; /run/homelab/wireguard/psk is a generated runtime cache.
# --------------------------------------------------------------------

.PHONY: wg-render-psks
wg-render-psks: secrets-ready | $(run_as_root)
	@$(call WITH_SECRETS, bash -euo pipefail -c '\
		PSK_DIR="$(WG_PSK_DIR)"; \
		$(run_as_root) install -d -m 0700 -o $(ROOT_UID) -g $(ROOT_GID) "$$PSK_DIR"; \
		\
		while IFS=$$'\''\t'\'' read -r name os iface mode lan enabled; do \
			[ "$${name:-}" = "name" ] && continue; \
			case "$${name:-}" in ""|\#*) continue;; esac; \
			\
			key="wireguard_psk_$$(printf "%s" "$$name" | tr "-" "_")"; \
			value="$$(printenv "$$key" || true)"; \
			\
			[ -n "$$value" ] || { \
				echo "❌ Missing or empty SOPS key: $$key"; \
				exit 1; \
			}; \
			\
			tmp="$$(mktemp)"; \
			trap "rm -f \"$$tmp\"" EXIT; \
			printf "%s\n" "$$value" > "$$tmp"; \
			\
			$(run_as_root) install \
				-m 0600 \
				-o $(ROOT_UID) \
				-g $(ROOT_GID) \
				"$$tmp" \
				"$$PSK_DIR/$$name.psk"; \
			\
			rm -f "$$tmp"; \
		done < "$(WG_ROOT)/input/clients.tsv"; \
		\
		$(VLOG) "🟢 WireGuard PSKs rendered from SOPS"; \
	')

.PHONY: wg-generate
wg-generate: ensure-state-dirs ensure-wg-key-dirs \
		wg-psk-check \
		wg-render-psks \
		wg-revoke-check \
		$(WG_INTERFACE_LIST_STAMP) \
		wg-subnets router-bootstrap-wg-keys \
		$(INSTALL_PATH)/wg-generate-configs.sh | $(run_as_root)
	@ROUTER_OLD_HASH=$$(sha256sum $(WG_OUTPUT_ROUTER)/*.conf $(WG_OUTPUT_SERVER)/*.conf 2>/dev/null | sha256sum | awk '{print $$1}') || ROUTER_OLD_HASH=""; \
	$(run_as_root) env \
		RUNTIME_DIR="$(RUNTIME_DIR)" \
		DNS_TOPDOMAIN_NAME="$$( $(call WITH_SECRETS, sh -c 'echo "$$ddns_topdomain"') )" \
		NAS_LAN_IP="$(NAS_LAN_IP)" \
		NAS_LAN_IP6="$(NAS_LAN_IP6)" \
		LAN_ROUTER="$(LAN_ROUTER)" \
		WG_ROOT="$(WG_ROOT)" \
		WG_PSK_DIR="$(WG_PSK_DIR)" \
		USER_GID="$(USER_GID)" \
		ROUTER_WAN_IFACE="$(ROUTER_WAN_IFACE)" \
		INSTALL_FILE_IF_CHANGED="$(INSTALL_FILE_IF_CHANGED)" \
		LAN_NAS="$(LAN_NAS)" \
		LAN6_NAS="$(LAN6_NAS)" \
		WG_DOH_IPV4=$(WG_DOH_IPV4) \
		WG_DOH_IPV6=$(WG_DOH_IPV6) \
		WG_DNS_ROUTER_IPV4=$(WG_DNS_ROUTER_IPV4) \
		WG_DNS_NAS_IPV6=$(WG_DNS_NAS_IPV6) \
		LAN_NET=$(LAN_NET) \
		LAN6_NET=$(LAN6_NET) \
		ROUTER_IDENTITY=$(ROUTER_IDENTITY) \
		ROOT_UID=$(ROOT_UID) \
		REVOKED_PUBKEYS="$(REVOKED_PUBKEYS)" \
		$(INSTALL_PATH)/wg-generate-configs.sh; \
	ROUTER_NEW_HASH=$$(sha256sum $(WG_OUTPUT_ROUTER)/*.conf $(WG_OUTPUT_SERVER)/*.conf 2>/dev/null | sha256sum | awk '{print $$1}') || ROUTER_NEW_HASH=""; \
	if [ "$$ROUTER_OLD_HASH" != "$$ROUTER_NEW_HASH" ]; then \
		$(VLOG) "🔄 WireGuard configuration mutation caught — marking runtime topologies dirty"; \
		$(run_as_root) sh -c 'mkdir -p "$$(dirname "$(WG_ROUTER_DIRTY_STAMP)")" "$$(dirname "$(WG_NAS_DIRTY_STAMP)")" && touch "$(WG_ROUTER_DIRTY_STAMP)" "$(WG_NAS_DIRTY_STAMP)"'; \
	fi

.PHONY: wg-clean-state
wg-clean-state:
	@$(WG_SUDO) rm -f "$(WG_SUBNETS_MK)" "$(WG_ROUTER_DIRTY_STAMP)" "$(WG_NAS_DIRTY_STAMP)"

$(WG_INTERFACES_MK): $(WG_INTERFACES_TSV)
	@$(VLOG) "🔧 Writing WG interfaces mk file: $(WG_INTERFACES_MK)"
	@interfaces="$$(cut -f1 $(WG_INTERFACES_TSV) | tail -n +2)"; \
	echo "WG_INTERFACES := $$interfaces" | $(run_as_root) install -m 0644 /dev/stdin $(WG_INTERFACES_MK)
