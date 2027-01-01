# ============================================================
# mk/96_deps_updates.mk — Pinned-dependency version hints (read-only)
# ============================================================
# CONTRACT:
# - No mutation
# - No recursion
# - No installs
# - No restarts
# - Fails soft: network errors produce a warning, not a failure
#
# Hints only — this file never mutates pins. Upgrading a dependency
# is a deliberate, human-driven change via scripts/deps_update.sh
# (dry-run by default; apply gated by DEPS_UPDATE_APPLY=1 and
# DEPS_UPDATE_CONFIRM=<dep>). See docs/deps-updates.md.
#
# Inventory (verified against the repository; see each check for
# the pin's source file). A pin is only checked when a stable,
# unauthenticated "latest" source exists. Unpinned / apt-managed /
# floating-tag dependencies are listed under "Not checked" below
# and are intentionally NOT given a check: there is no pin to
# compare against.
#
#   Checked (GitHub releases.atom, no auth, no REST rate-limit
#   pressure; household NAT shares one unauthenticated quota of
#   60 req/h):
#     go, age, sops, kopia, checkmake, pandoc, yq, gitleaks,
#     caddy, headscale, acme.sh, rclone, authentik, immich,
#     crowdsec, jellyfin
#   Checked (other stable sources):
#     openssh (OpenBSD portable tarball listing)
#   Not checked (no pin — floating / apt / major-only):
#     librespeed (:latest), netbird dashboard/server (:latest),
#     open-webui (no tag), pangolin site-agent (/latest/),
#     xcaddy (@latest), Node.js (24.x line), python qrcode
#     (>=8.2, TTL-refreshed), dnsdist, unbound, prometheus,
#     tailscale, knot-dnsutils (apt, unpinned), immich
#     postgres/valkey (digest-pinned, no version tag to compare)
#
# Version lookup: GitHub releases.atom feeds. First <entry><title>
# after the feed title is the latest release tag. The atom_latest
# helper extracts the first vX.Y.Z token so titles with suffix
# text (e.g. "age v1.4.0: post-quantum by default") still yield
# a clean tag. All comparisons are v-normalized (leading v
# stripped from both sides) so pins stored with or without a
# leading v compare correctly.
# ============================================================

.PHONY: deps-updates deps-update \
	go-version-check \
	age-version-check \
	sops-version-check \
	kopia-version-check \
	checkmake-version-check \
	pandoc-version-check \
	yq-version-check \
	gitleaks-version-check \
	caddy-version-check \
	headscale-version-check \
	acme-version-check \
	rclone-version-check \
	openssh-version-check \
	authentik-version-check \
	immich-version-check \
	crowdsec-version-check \
	jellyfin-version-check

# --- helpers ------------------------------------------------

# latest tag of owner/repo from its releases.atom feed
# usage: $(call atom_latest,caddyserver/caddy)
atom_latest = $(shell curl -fsSL --max-time 15 https://github.com/$(1)/releases.atom 2>/dev/null | grep -oE '<title>[^<]+</title>' | sed -n '2p' | grep -oE 'v[0-9][0-9A-Za-z.+-]*' | head -n 1)

# latest stable vX.Y.Z tag: first <title> that is exactly vX.Y.Z
# (no -beta/-rc/-alpha suffix), mirroring atom_stable_v in
# scripts/deps_update.sh so hints never advertise a pre-release
# that deps-update would refuse to apply.
# usage: $(call atom_stable,juanfont/headscale)
atom_stable = $(shell curl -fsSL --max-time 15 https://github.com/$(1)/releases.atom 2>/dev/null | grep -oE '<title>[^<]+</title>' | sed -E 's/^<title>([^<]*)<\/title>$$/\1/' | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$$' | head -n 1)

# latest bare version (no v prefix) from its releases.atom feed,
# for upstreams whose titles are e.g. "pandoc 3.15" or "3.1.8"
# usage: $(call atom_latest_bare,jgm/pandoc)
atom_latest_bare = $(shell curl -fsSL --max-time 15 https://github.com/$(1)/releases.atom 2>/dev/null | grep -oE '<title>[^<]+</title>' | sed -n '2p' | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -n 1)

# latest stable go release: the feed's first entry may be a
# pre-release (e.g. go1.28rc1); take the first goX.Y.Z title
# with no rc/beta suffix.
GO_LATEST = $(shell curl -fsSL --max-time 15 https://github.com/golang/go/releases.atom 2>/dev/null | grep -oE '<title>[^<]+</title>' | grep -oE 'go[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 | sed 's/^go//')

# latest OpenSSH portable tarball version from the OpenBSD
# listing (e.g. 10.6p2); sort -Vu orders p-suffixes numerically.
OPENSSH_LATEST = $(shell curl -fsSL --max-time 15 https://cdn.openbsd.org/pub/OpenBSD/OpenSSH/portable/ 2>/dev/null | grep -oE 'openssh-[0-9]+\.[0-9]+p[0-9]+\.tar\.gz' | sort -Vu | tail -n 1 | sed -e 's/^openssh-//' -e 's/\.tar\.gz$$//')

# latest authentik release: feed titles are "Release 2026.11.1"
# (no v prefix, no token for atom_latest to extract).
AUTHENTIK_LATEST = $(shell curl -fsSL --max-time 15 https://github.com/goauthentik/authentik/releases.atom 2>/dev/null | grep -oE '<title>[^<]+</title>' | sed -n '2p' | grep -oE '[0-9]{4}\.[0-9]+\.[0-9]+' | head -n 1)

# latest jellyfin release: feed titles are bare "12.4" (no v).
JELLYFIN_LATEST = $(shell curl -fsSL --max-time 15 https://github.com/jellyfin/jellyfin/releases.atom 2>/dev/null | grep -oE '<title>[^<]+</title>' | sed -n '2p' | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -n 1)

IMMICH_LATEST = $(call atom_latest,immich-app/immich)

AGE_LATEST = $(call atom_latest_bare,FiloSottile/age)

# --- aggregate ----------------------------------------------

# Update ONE pinned dependency (dry-run by default). Usage:
#   make deps-update DEP=go
#   make deps-update DEP=go DEPS_UPDATE_APPLY=1 DEPS_UPDATE_CONFIRM=go
# Delegates to scripts/deps_update.sh; see docs/deps-updates.md.
#   Supported: go kopia headscale gitleaks pandoc yq openssh age
# sops checkmake caddy acme.sh rclone authentik crowdsec immich
# jellyfin.
deps-update:
	@if [ -z "$(DEP)" ]; then \
		echo "usage: make deps-update DEP=<dep> [DEPS_UPDATE_APPLY=1 DEPS_UPDATE_CONFIRM=<dep>]" >&2; \
		echo "DEP must be one of: go kopia headscale gitleaks pandoc yq openssh age sops checkmake caddy acme.sh rclone authentik crowdsec immich jellyfin" >&2; \
		exit 2; \
	fi
	@DEPS_UPDATE_APPLY="$(DEPS_UPDATE_APPLY)" DEPS_UPDATE_CONFIRM="$(DEPS_UPDATE_CONFIRM)" \
		$(REPO_ROOT)/scripts/deps_update.sh "$(DEP)"

deps-updates: \
	go-version-check \
	age-version-check \
	sops-version-check \
	kopia-version-check \
	checkmake-version-check \
	pandoc-version-check \
	yq-version-check \
	gitleaks-version-check \
	caddy-version-check \
	headscale-version-check \
	acme-version-check \
	rclone-version-check \
	openssh-version-check \
	authentik-version-check \
	immich-version-check \
	crowdsec-version-check \
	jellyfin-version-check

# --- generic GitHub-atom check -------------------------------
# usage: $(call version_check,LABEL,PIN,LATEST,NOTE)
# PIN and LATEST are v-normalized before comparison.
define version_check
	@if [ -z "$(3)" ]; then \
		echo "⚠️  $(1): could not determine latest version (network?)"; \
	elif [ "$$(echo "$(3)" | sed 's/^v//')" = "$$(echo "$(2)" | sed 's/^v//')" ]; then \
		echo "✅ $(1): up to date ($(2))"; \
	else \
		$(VLOG) "⬆️  $(1): update available — $(2) -> $(3)"; \
		echo "    NOTE: $(4)"; \
	fi
endef

# --- go ------------------------------------------------------
# Pin: mk/20_deps.mk  GO_MODERN_VERSION

go-version-check:
	@$(call version_check,go,$(GO_MODERN_VERSION),$(GO_LATEST),update mk/20_deps.mk (GO_MODERN_VERSION) and GO_SHA256)

# --- age -----------------------------------------------------
# Pin: mk/20_deps.mk  AGE_VERSION

age-version-check:
	@$(call version_check,age,$(AGE_VERSION),$(AGE_LATEST),update mk/20_deps.mk (AGE_VERSION))

# --- sops ----------------------------------------------------
# Pin: mk/20_deps.mk  SOPS_VERSION

sops-version-check:
	@$(call version_check,sops,$(SOPS_VERSION),$(call atom_latest,getsops/sops),update mk/20_deps.mk (SOPS_VERSION))

# --- kopia ---------------------------------------------------
# Pin: mk/20_deps.mk  KOPIA_VERSION

kopia-version-check:
	@$(call version_check,kopia,$(KOPIA_VERSION),$(call atom_latest,kopia/kopia),update mk/20_deps.mk (KOPIA_VERSION) and KOPIA_SHA256)

# --- checkmake -----------------------------------------------
# Pin: mk/20_deps.mk  CHECKMAKE_VERSION

checkmake-version-check:
	@$(call version_check,checkmake,$(CHECKMAKE_VERSION),$(call atom_latest,checkmake/checkmake),update mk/20_deps.mk (CHECKMAKE_VERSION))

# --- pandoc --------------------------------------------------
# Pin: mk/20_deps.mk  PANDOC_VERSION

pandoc-version-check:
	@$(call version_check,pandoc,$(PANDOC_VERSION),$(call atom_latest_bare,jgm/pandoc),update mk/20_deps.mk (PANDOC_VERSION) and PANDOC_SHA256)

# --- yq ------------------------------------------------------
# Pin: mk/config.mk  YQ_VERSION (YQ_GITHUB_REPO=mikefarah/yq)

yq-version-check:
	@$(call version_check,yq,$(YQ_VERSION),$(call atom_latest,$(YQ_GITHUB_REPO)),update mk/config.mk (YQ_VERSION) and YQ_SHA256)

# --- gitleaks ------------------------------------------------
# Pin: mk/config.mk  GITLEAKS_VERSION

gitleaks-version-check:
	@$(call version_check,gitleaks,$(GITLEAKS_VERSION),$(call atom_latest,gitleaks/gitleaks),update mk/config.mk (GITLEAKS_VERSION) and GITLEAKS_SHA256)

# --- caddy ---------------------------------------------------
# Pin: mk/40_nas-caddy.mk  CADDY_VERSION (NAS xcaddy build)

caddy-version-check:
	@$(call version_check,caddy,$(CADDY_VERSION),$(call atom_latest,caddyserver/caddy),update mk/40_nas-caddy.mk (CADDY_VERSION))

# --- headscale -----------------------------------------------
# Pin: mk/81_headscale.mk  HEADSCALE_VERSION (mk/20_deps.mk
# carries a stale ?= fallback; mk/81_headscale.mk is included
# later and wins — verified via `make print`).

headscale-version-check:
	@$(call version_check,headscale,$(HEADSCALE_VERSION),$(call atom_stable,juanfont/headscale),update mk/81_headscale.mk (HEADSCALE_VERSION) and HEADSCALE_SHA256)

# --- acme.sh -------------------------------------------------
# Pin: mk/05_bootstrap_acme.mk  ACME_VERSION

acme-version-check:
	@$(call version_check,acme.sh,$(ACME_VERSION),$(call atom_latest_bare,acmesh-official/acme.sh),update mk/05_bootstrap_acme.mk (ACME_VERSION))

# --- rclone --------------------------------------------------
# Pin: mk/86_kopia.mk  RCLONE_VERSION

rclone-version-check:
	@$(call version_check,rclone,$(RCLONE_VERSION),$(call atom_latest,rclone/rclone),update mk/86_kopia.mk (RCLONE_VERSION))

# --- openssh -------------------------------------------------
# Pin: mk/80_openssh9_pi.mk  OPENSSH9_VERSION

openssh-version-check:
	@$(call version_check,openssh,$(OPENSSH9_VERSION),$(OPENSSH_LATEST),update mk/80_openssh9_pi.mk (OPENSSH9_VERSION) and OPENSSH9_SHA256)

# --- authentik -----------------------------------------------
# Pin: authentik/docker-compose.yml  ghcr.io/goauthentik/server:<tag>
# (read from the repo file, not the deployed copy)

AUTHENTIK_PIN := $(shell grep -oE 'ghcr\.io/goauthentik/server:[^ ]+' $(REPO_ROOT)/authentik/docker-compose.yml 2>/dev/null | head -n 1 | cut -d: -f2-)

authentik-version-check:
	@$(call version_check,authentik,$(AUTHENTIK_PIN),$(AUTHENTIK_LATEST),update authentik/docker-compose.yml (ghcr.io/goauthentik/server tag))

# --- immich --------------------------------------------------
# Pin: immich/.env.in  IMMICH_VERSION (major-only, e.g. v3;
# compose uses ${IMMICH_VERSION:-release}). Only a major
# bump is reported; patch releases within the pinned major
# are intentionally not flagged.

IMMICH_PIN := $(shell grep -E '^IMMICH_VERSION=' $(REPO_ROOT)/immich/.env.in 2>/dev/null | head -n 1 | cut -d= -f2-)

immich-version-check:
	@if [ -z "$(IMMICH_PIN)" ]; then \
		echo "⚠️  immich: could not determine pinned version"; \
	elif [ -z "$(IMMICH_LATEST)" ]; then \
		echo "⚠️  immich: could not determine latest version (network?)"; \
	elif [ "$$(echo "$(IMMICH_PIN)" | sed 's/^v//;s/\..*//')" = "$$(echo "$(IMMICH_LATEST)" | sed 's/^v//;s/\..*//')" ]; then \
		echo "✅ immich: up to date ($(IMMICH_PIN) major)"; \
	else \
		$(VLOG) "⬆️  immich: major update available — $(IMMICH_PIN) -> $(IMMICH_LATEST)"; \
		echo "    NOTE: update immich/.env.in (IMMICH_VERSION)"; \
	fi

# --- crowdsec ------------------------------------------------
# Pin: netbird/docker-compose.yml  crowdsecurity/crowdsec:<tag>

CROWDSEC_PIN := $(shell grep -oE 'crowdsecurity/crowdsec:[^ ]+' $(REPO_ROOT)/netbird/docker-compose.yml 2>/dev/null | head -n 1 | cut -d: -f2-)

crowdsec-version-check:
	@$(call version_check,crowdsec,$(CROWDSEC_PIN),$(call atom_latest,crowdsecurity/crowdsec),update netbird/docker-compose.yml (crowdsecurity/crowdsec tag))

# --- jellyfin ------------------------------------------------
# Pin: mk/85_jellyfin.mk  JELLYFIN_VERSION (rendered into
# jellyfin/docker-compose.yml.in as @JELLYFIN_IMAGE@).

jellyfin-version-check:
	@$(call version_check,jellyfin,$(JELLYFIN_VERSION),$(JELLYFIN_LATEST),update mk/85_jellyfin.mk (JELLYFIN_VERSION) via make deps-update DEP=jellyfin)
