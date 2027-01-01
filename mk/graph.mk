# graph.mk
# --------------------------------------------------------------------
# CONTRACT:
# - Includes mk/01_common.mk to set run_as_root.
# - Recipes call $(run_as_root) with argv tokens.
# - Escape operators (\>, \|, \&\&, \|\|).
#
# - The WireGuard graph must be evaluated exactly once per make invocation.
# --------------------------------------------------------------------

SHELL := /bin/bash
.SHELLFLAGS := -euo pipefail -c

HOMELAB_REPO := git@github.com:julienbardi/homelab.git

BUILDER_NAME := $(shell git config --get user.name)
BUILDER_EMAIL := $(shell git config --get user.email)
export BUILDER_NAME
export BUILDER_EMAIL

HEADSCALE_CONFIG := /etc/headscale/config.yaml
export HEADSCALE_CONFIG

INTERNAL_HOSTS := \
    router.bardi.ch \
    dns.bardi.ch \
    vpn.bardi.ch \
    derp.bardi.ch \
    qnap.bardi.ch \
    nas.bardi.ch \
    apt.bardi.ch

# --- Includes (order matters, therefore prefix) ---

# Step 1 — Core constants and prerequisites
# 10_stamps.mk must precede 00_prereqs.mk: prereqs-variables.mk and
# prereqs-knot.mk expand STAMP_PATH_FROM_KEY with := at parse time.
include $(REPO_ROOT)/mk/00_icons.mk
include $(REPO_ROOT)/mk/10_stamps_prompt.mk
include $(REPO_ROOT)/mk/10_stamps.mk
include $(REPO_ROOT)/mk/00_prereqs.mk
include $(REPO_ROOT)/mk/01_core.mk
include mk/common/core.mk
include mk/common/scripts.mk
include mk/common/macros.mk

# Step 2 — Secrets subsystem
include $(REPO_ROOT)/mk/07_secrets.mk

# Step 3 — SSH layer (router)
include $(REPO_ROOT)/mk/router/05_ssh.mk

# Step 4 — Host, Router modules
include $(REPO_ROOT)/mk/host/10_route.mk
include $(REPO_ROOT)/mk/router/10_bootstrap.mk
include $(REPO_ROOT)/mk/router/20_network_dhcp_dns.mk
include $(REPO_ROOT)/mk/router/21_network_ipv6_nvram.mk
include $(REPO_ROOT)/mk/router/40_control.mk

# Router-side Caddy retired: all reverse-proxy rules centralized on the NAS/PVE Caddy.

include $(REPO_ROOT)/mk/router/40_firewall.mk
include $(REPO_ROOT)/mk/router/90_health.mk
include $(REPO_ROOT)/mk/pve/network.mk

# Step 5 — Everything else
include $(REPO_ROOT)/mk/05_bootstrap_time.mk
include $(REPO_ROOT)/mk/05_bootstrap_acme.mk
include $(REPO_ROOT)/mk/05_host-sanity.mk
include $(REPO_ROOT)/mk/06_security.mk
include $(REPO_ROOT)/mk/10_bootstrap_security.mk
include $(REPO_ROOT)/mk/10_groups.mk
include $(REPO_ROOT)/mk/10_local-tools.mk
include $(REPO_ROOT)/mk/11_permissions.mk
include $(REPO_ROOT)/mk/15_local-python-env.mk
include $(REPO_ROOT)/mk/18_ipv6-invariants.mk
include $(REPO_ROOT)/mk/20_deps.mk
include $(REPO_ROOT)/mk/20_docker.mk
include $(REPO_ROOT)/mk/20_gitignore.mk
include $(REPO_ROOT)/mk/20_mcp.mk
include $(REPO_ROOT)/mk/20_host-maintenance.mk
include $(REPO_ROOT)/mk/23_fleet_automation.mk
include $(REPO_ROOT)/mk/20_local-python.mk
include $(REPO_ROOT)/mk/20_sysctl.mk
include $(REPO_ROOT)/mk/25_routing.mk
include $(REPO_ROOT)/mk/30_config_validation.mk
include $(REPO_ROOT)/mk/40_acme.mk
include $(REPO_ROOT)/mk/40_code-server.mk
include $(REPO_ROOT)/mk/40_iscsi-game-drive.mk
include $(REPO_ROOT)/mk/40_nas-caddy.mk
include $(REPO_ROOT)/mk/44_samba.mk
include $(REPO_ROOT)/mk/86_kopia.mk
include $(REPO_ROOT)/mk/42_bardi-web.mk
include $(REPO_ROOT)/mk/43_melina-web.mk
include $(REPO_ROOT)/mk/44_dohspeedtest.mk
include $(REPO_ROOT)/mk/85_netbird.mk
include $(REPO_ROOT)/mk/85_authentik.mk
include $(REPO_ROOT)/mk/85_librespeed.mk
# STAMP_DIR_ROOT must be defined before any WG DAG fragments are included
include $(REPO_ROOT)/mk/40_wireguard.mk
include $(REPO_ROOT)/mk/41_firewall-nas.mk
include $(REPO_ROOT)/mk/50_certs.mk
include $(REPO_ROOT)/mk/55_router-certs.mk
include $(REPO_ROOT)/mk/56_ac86u-certs.mk
include $(REPO_ROOT)/mk/60_unbound.mk
include $(REPO_ROOT)/mk/70_dnsdist.mk
include $(REPO_ROOT)/mk/71_dns-warm.mk
include $(REPO_ROOT)/mk/70_apt_proxy_auto.mk
include $(REPO_ROOT)/mk/80_openssh9_pi.mk
include $(REPO_ROOT)/mk/80_tailnet.mk
include $(REPO_ROOT)/mk/81_headscale.mk
include $(REPO_ROOT)/mk/83_headscale-users.mk
include $(REPO_ROOT)/mk/84_headscale-acls.mk
include $(REPO_ROOT)/mk/85_immich.mk
include $(REPO_ROOT)/mk/85_jellyfin.mk
include $(REPO_ROOT)/mk/85_monitoring.mk
include $(REPO_ROOT)/mk/85_tailscaled.mk
include $(REPO_ROOT)/mk/85_lmstudio-windows.mk
include $(REPO_ROOT)/mk/85_open-webui.mk
include $(REPO_ROOT)/mk/85_registry.mk
include $(REPO_ROOT)/mk/90_dns-health.mk
include $(REPO_ROOT)/mk/90_help.mk
include $(REPO_ROOT)/mk/90_converge.mk
include $(REPO_ROOT)/mk/90_systemd.mk
include $(REPO_ROOT)/mk/91_security-audit.mk
include $(REPO_ROOT)/mk/92_git-pr.mk
include $(REPO_ROOT)/mk/95_status.mk
include $(REPO_ROOT)/mk/96_deps_updates.mk
include $(REPO_ROOT)/mk/95_watchdog.mk
include $(REPO_ROOT)/mk/99_lint.mk

# ============================================================
# ORCHESTRATION: The Bootstrap Flow
# ============================================================
# This target converges the "Zero State" to a "Functional Identity"
# 1. security-bootstrap: Generate age.key identity
# 2. acme-bootstrap: Set up directory structures and acme.sh
# 3. ensure-known-hosts: Verify SSH trust for repo/router
# ============================================================
.PHONY: bootstrap
bootstrap: \
	sanity \
	time-bootstrap \
	security-bootstrap \
	acme-bootstrap \
	apt-proxy-auto-enable \
	install-pkg-sops \
	ensure-known-hosts \
	secrets-ready
	@echo "------------------------------------------------------------"
	@echo "✅ GLOBAL BOOTSTRAP COMPLETE"
	@echo " Next Step: make all"
	@echo "------------------------------------------------------------"

# ============================================================
# Makefile — homelab certificate orchestration
# ============================================================

# --------------------------------------------------------------------

.PHONY: all gen0 gen1 gen2 deps install-go remove-go install-checkmake remove-checkmake
.PHONY: logs clean-soft

.PHONY: test
test: logs | $(run_as_root)
	@$(VLOG) "🔧 Running run_as_root harness"
	@$(run_as_root) bash $(INSTALL_PATH)/test_run_as_root.sh

.PHONY: headscale-stack
headscale-stack: \
	headscale \
	headscale-users \
	headscale-acls
	@$(VLOG) "🔧 Headscale control plane ready"

.PHONY: tailscaled
tailscaled: \
	headscale-stack \
	tailscaled-lan \
	enable-tailscaled \
	start-tailscaled \
	tailscaled-status
	@COMMIT_HASH=$$(git -C $(REPO_ROOT) rev-parse --short HEAD); \
		$(VLOG) "🔧 Completed tailscaled orchestration at commit $$COMMIT_HASH"


.PHONY: housekeeping
housekeeping: \
	docker-prune-images-all \
	vscode-server-prune

# The root of the DAG
# apt-proxy-auto-enable: converges the APT cache toggle (timer + 01proxy);
# verify-e2scrub (in host-sanity) is read-only, this one heals drift, e.g.
# after apt-proxy-auto-uninstall leaves the script behind without units.
.PHONY: homelab-all
homelab-all: \
	sudo-auth \
	lint \
	prereqs-run \
	host-sanity \
	router-health \
	verify-ipv6-invariants \
	apt-proxy-auto-enable \
	docker-prune-images \
	samba-converge
	@echo "🎉 Homelab fully converged."

# Authentication barrier: sudo-auth as a normal prerequisite of
# homelab-all alone does NOT serialize under -j — make builds it in
# parallel with the other branches, so the first password prompt lands
# mid-stream and a bad attempt kills the flock batch. Depending on
# sudo-auth from every branch makes the warm timestamp cache a hard
# gate: no branch (hence no $(run_as_root) caller) starts until the
# single, flock-serialized sudo -v in sudo-auth has completed.
# homelab-all-lmstudio is added by mk/targets/homelab-all-extend.mk;
# it must be gated here too, or its subtree races the cache warm-up.
lint prereqs-run host-sanity router-health verify-ipv6-invariants \
	apt-proxy-auto-enable docker-prune-images samba-converge \
	homelab-all-lmstudio: sudo-auth

# Enforce strict DAG sequencing for parallel execution (-j)
# verify-ipv6-invariants is read-only; this order-only sequencing keeps
# service-phase first under -j without making it a prerequisite.
verify-ipv6-invariants: | service-phase
# router-health is a converge+inspect umbrella (see mk/router/90_health.mk);
# service-phase ordering is a normal prerequisite, not an inspect claim.
router-health: service-phase
service-phase: wg-network-phase
wg-network-phase: \
	enforce-groups \
	enforce-homelab-perms \
	enforce-wireguard-input \
	sanity \
	repo-preflight \
	mcp-preflight \
	nft-apply-phase \
	router-install-scripts \
	install-router-prefix-watchdog \
	install-nas-prefix-watchdog
# router-firewall-started pulls in router-nat-install (renders + deploys
# nat-start, then reloads firewall-start), so NAT/DNAT changes converge on
# every homelab-all run instead of only during full router bootstrap.
# It must complete BEFORE wg-install-router: both mutate router iptables,
# and parallel invocation triggers "iptables: Resource temporarily
# unavailable" lock contention on BusyBox.

# Phase 1: Security/Firewall (Foundational, must run sequentially)
.PHONY: nft-apply-phase
nft-apply-phase: nft-install nft-apply nft-confirm

# Phase 2: Network Infrastructure (Parallel branches)
.PHONY: wg-network-phase
wg-network-phase: enforce-wireguard-input
wg-network-phase: | nft-confirm
wg-network-phase: converge-network router-ra-policy tailscaled-dependencies-met wg-up
wg-network-phase: nft-apply-phase

# Phase 3: Services (Independent of each other)
# router-caddy \ removed before nas-caddy \
# Samba convergence: config deploy and mDNS advertisement run in parallel
# (independent services — smbd vs avahi-daemon), then samba-status verifies
# the pair as a unit: \\pve must be resolvable via mDNS before this phase
# passes. Grouping prevents treating a half-converged state as success.
# samba-status requires avahi-browse (avahi-utils) and testparm
# (samba-common-bin). Both are part of PREREQS_PACKAGES (mk/prereqs-variables.mk),
# so samba-converge waits for the prereqs-ok stamp before deploying.
.PHONY: samba-converge
samba-converge: prereqs-ok deploy-samba samba-permissions deploy-mdns samba-status
	@echo "✅ Samba + mDNS advertisement converged"

.PHONY: service-phase
service-phase: | nft-confirm
service-phase: install-systemd enable-systemd deploy-unbound monitoring \
			install-router-prefix-watchdog install-nas-prefix-watchdog \
			enable-unbound verify-internal-dns all-remote \
			router-certs-prepare \
			router-certs-deploy \
			dnsdist-converge \
			nas-caddy \
			samba-converge \
			websites \
			netbird-deploy \
			immich-deploy \
			jellyfin-deploy \
			open-webui-deploy \
			docker-daemon \
			registry-deploy \
			iscsi-game-drive \
			code-server-verify
service-phase: wg-network-phase
# code-server-verify (mk/40_code-server.mk) converges code-server, its
# authentik provider (authentik-code-server -> authentik-deploy) and
# nas-caddy, then proves the code.bardi.ch chain answers — healing a
# down code-server once. It must run only after docker-daemon (the
# authentik compose stack needs the daemon) and after nas-caddy, hence
# order-only, not a normal prerequisite, so -j cannot race it against
# the very deploys it verifies.
code-server-verify: | docker-daemon nas-caddy

# Unbound must be enabled and its configuration applied before DNS verification.
deploy-unbound: enable-unbound
# verify-internal-dns is read-only (mk/60_unbound.mk); service-phase
# already orders enable-unbound before it. No deploy prerequisite here.

# Sub-groupings
tailscaled-dependencies-met: headscale-stack tailscaled

# Force sequential order only where necessary using order-only prerequisites (|)
# Example: Ensure nft is confirmed BEFORE we touch WireGuard
wg-install-router: | nft-confirm
wg-up-nas: | nft-confirm
