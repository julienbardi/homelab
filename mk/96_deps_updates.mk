# ============================================================
# mk/96_deps_updates.mk — Pinned-tool version hints (read-only)
# ============================================================
# CONTRACT:
# - No mutation
# - No recursion
# - No installs
# - No restarts
# - Fails soft: network errors produce a warning, not a failure
#
# Hints only — pins are NEVER updated automatically. Upgrading a
# tool remains a deliberate, human-driven change.
#
# Version lookup: GitHub releases.atom feeds (no auth, no REST
# rate-limit pressure; household NAT shares one unauthenticated
# quota of 60 req/h). First <entry><title> after the feed title is
# the latest release tag.
# ============================================================

.PHONY: deps-updates \
	caddy-version-check \
	headscale-version-check \
	age-version-check

# --- helpers ------------------------------------------------

# latest tag of owner/repo from its releases.atom feed
# usage: $(call atom_latest,caddyserver/caddy)
# Extracts the first vX.Y.Z token so titles with suffix text (e.g. "age v1.4.0: post-quantum by default") still yield a clean tag
atom_latest = $(shell curl -fsSL --max-time 15 https://github.com/$(1)/releases.atom 2>/dev/null | grep -oE '<title>[^<]+</title>' | sed -n '2p' | grep -oE 'v[0-9][0-9A-Za-z.+-]*' | head -n 1)

CADDY_LATEST        = $(call atom_latest,caddyserver/caddy)
HEADSCALE_LATEST    = $(call atom_latest,juanfont/headscale)
AGE_LATEST          = $(call atom_latest,FiloSottile/age)

# --- aggregate ----------------------------------------------

deps-updates: caddy-version-check headscale-version-check age-version-check

# --- caddy ----------------------------------------------------
# TWO pins must move together on any upgrade:
#   mk/40_nas-caddy.mk  CADDY_VERSION         (NAS xcaddy build)
#   mk/config.mk        ROUTER_CADDY_VERSION  (router binary) + ROUTER_CADDY_SHA256

caddy-version-check:
	@if [ -z "$(CADDY_LATEST)" ]; then \
		echo "⚠️  caddy: could not determine latest version (network?)"; \
	elif [ "$(CADDY_LATEST)" = "$(CADDY_VERSION:v%=%)" ] && [ "$(CADDY_LATEST)" = "$(ROUTER_CADDY_VERSION)" ]; then \
		echo "✅ caddy: up to date ($(CADDY_VERSION))"; \
	else \
		echo "⬆️  caddy: update available — NAS $(CADDY_VERSION) / router $(ROUTER_CADDY_VERSION) -> latest $(CADDY_LATEST)"; \
		echo "    NOTE: update BOTH mk/40_nas-caddy.mk (CADDY_VERSION) and mk/config.mk (ROUTER_CADDY_VERSION + ROUTER_CADDY_SHA256)"; \
	fi

# --- headscale ----------------------------------------------

headscale-version-check:
	@if [ -z "$(HEADSCALE_LATEST)" ]; then \
		echo "⚠️  headscale: could not determine latest version (network?)"; \
	elif [ "$(HEADSCALE_LATEST)" = "$(HEADSCALE_VERSION)" ]; then \
		echo "✅ headscale: up to date ($(HEADSCALE_VERSION))"; \
	else \
		echo "⬆️  headscale: update available — $(HEADSCALE_VERSION) -> $(HEADSCALE_LATEST)"; \
	fi

# --- age ------------------------------------------------------

age-version-check:
	@if [ -z "$(AGE_LATEST)" ]; then \
		echo "⚠️  age: could not determine latest version (network?)"; \
	elif [ "$(AGE_LATEST)" = "$(AGE_VERSION)" ]; then \
		echo "✅ age: up to date ($(AGE_VERSION))"; \
	else \
		echo "⬆️  age: update available — $(AGE_VERSION) -> $(AGE_LATEST)"; \
	fi
