# ------------------------------------------------------------
# mk/10_stamps.mk
# Deterministic, centralized, metadata-aware stamp system.
#
# Contract:
# - Every stamp lives under $(STAMP_DIR_ROOT), addressed via a
#   Kopia-style "2+3" hash of its key:
#       sha256(key) -> <h2>/<h3>/<full-hash>.stamp
# - Every stamp file has the unified line format (no timestamps,
#   no randomness, fully deterministic):
#       version=<VERSION or empty>
#       sha256=<sha256 of artifact, or of the key string for logical probes>
#       owner= group= perm= type=<regular|symlink|logical>
# - All macros are recipe fragments: they compose inside recipes,
#   escape every shell $ as $$, and never pass multi-line bodies
#   through nested $(call ...) expansion.
#
# Non-stamp state artifacts (hash files, generated .mk includes,
# downloaded tarballs, change flags like router-prefix.changed) are
# deliberately kept at flat paths under $(STAMP_DIR_ROOT): they are
# content artifacts, not convergence stamps.
# ------------------------------------------------------------

ifndef STAMP_DIR_ROOT
$(error STAMP_DIR_ROOT is not defined. It must be defined in mk/config.mk)
endif

# ------------------------------------------------------------
# 1. Stamp path derivation (Kopia-style "2+3" hashing)
# ------------------------------------------------------------
# $(call STAMP_PATH_FROM_KEY,KEY_STRING)
# Deterministic: sha256 of the key string selects the shard.
# Expands at parse time (:) or recipe time (=$), never at define time.
define STAMP_PATH_FROM_KEY
$(strip $(STAMP_DIR_ROOT)/$(shell printf '%s' '$(strip $(1))' | sha256sum | awk '{print substr($$1,1,2)"/"substr($$1,3,3)"/"$$1}')/$(strip $(1)).stamp)
endef

# Alias mandated by the stamp spec.
STAMP_PATH_FROM_FILE = $(call STAMP_PATH_FROM_KEY,$(1))

# Legacy flat-path derivation (kept only for the migration target below).
define STAMP_LEGACY_PATH
$(strip $(STAMP_DIR_ROOT)/$(1))
endef

# ------------------------------------------------------------
# 2. Validation
# ------------------------------------------------------------
# $(call STAMP_VALIDATE_EXPR,STAMP_PATH) — expression asserting the
# stamp file is well-formed (all six fields, no malformed lines).
define STAMP_VALIDATE_EXPR
[ -f "$(1)" ] && [ ! -L "$(1)" ] && \
[ "$$(grep -Ec '^(version|sha256|owner|group|perm|type)=[^[:space:]]*$$' "$(1)" 2>/dev/null)" -eq 6 ] && \
[ "$$(wc -l < "$(1)")" -eq 6 ]
endef

.PHONY: stamps-doctor
stamps-doctor:
	@set -euo pipefail; \
	fail=0; n=0; \
	while IFS= read -r f; do \
		n=$$((n+1)); \
		lines=$$(wc -l < "$$f"); \
		ok=$$(grep -Ec '^(version|sha256|owner|group|perm|type)=[^[:space:]]*$$' "$$f" || true); \
		if [ "$$lines" -ne 6 ] || [ "$$ok" -ne 6 ]; then \
			echo "❌ malformed stamp: $$f ($$ok/6 valid fields, $$lines lines)"; \
			fail=1; \
		fi; \
	done < <(find "$(STAMP_DIR_ROOT)" -type f -name '*.stamp' | sort); \
	$(VLOG) "🔍 stamps-doctor: validated $$n stamp file(s)"; \
	exit "$$fail"

# ------------------------------------------------------------
# 3. Stamp writers and fastpath
# ------------------------------------------------------------
# $(call STAMP_WRITE,STAMP_PATH,VERSION,ARTIFACT_PATH)
# ARTIFACT_PATH: existing file -> hash+metadata detected from disk;
#                anything else -> treated as a logical key (content hash
#                of the key string, root/root/0644/regular).
# Implemented by scripts/stamp-write.sh — keeping the field logic in a
# real shell script avoids multi-layer Make/$-expansion fragility and
# keeps the behavior deterministic and independently testable.
define STAMP_WRITE
$(REPO_ROOT)/scripts/stamp-write.sh "$(1)" '$(2)' '$(3)'
endef

# $(call STAMP_FASTPATH,STAMP_PATH,VERSION,ARTIFACT_PATH)
# Exit 0 iff every stamped field (version, sha256, owner, group, perm,
# type) matches the artifact on disk. O(1): one stat pass + one read.
define STAMP_FASTPATH
$(REPO_ROOT)/scripts/stamp-fastpath.sh "$(1)" '$(2)' '$(3)'
endef

# ------------------------------------------------------------
# 4. Stamped probes
# ------------------------------------------------------------
# $(eval $(call STAMPED_PROBE,TARGET,BODY_SNIPPET,KEY,VERSION[,EXTRA_PREREQS]))
# Emits a rule for TARGET that:
#   1. derives the sharded stamp path from KEY,
#   2. runs STAMP_FASTPATH and skips if converged,
#   3. otherwise runs BODY_SNIPPET and records a stamp via STAMP_WRITE.
# BODY_SNIPPET is expanded once, inline — never round-tripped through
# a nested $(call ...) of a multi-line define.
define STAMPED_PROBE
$(strip $(1)): $(5) | ensure-state-dirs
	@STAMP_PATH="$(call STAMP_PATH_FROM_FILE,$(3))"; \
	if $(call STAMP_FASTPATH,$(call STAMP_PATH_FROM_FILE,$(3)),$(strip $(4)),$(strip $(3))); then \
		$(VLOG) "⏩ $(strip $(1)) unchanged (fast-path OK)"; \
		exit 0; \
	fi; \
	if [ "$(VERBOSE)" -ge 1 ]; then $(VLOG) "🔍 Running probe $(strip $(1))..."; fi; \
	$(2) || { echo "❌ $(strip $(1)) failed"; exit 1; }; \
	$(call STAMP_WRITE,$(call STAMP_PATH_FROM_FILE,$(3)),$(strip $(4)),$(strip $(3))); \
	echo "✅ $(strip $(1)) complete"
endef

# ------------------------------------------------------------
# 5. One-time legacy migration
# ------------------------------------------------------------
# Old stamps were flat files under $(STAMP_DIR_ROOT) with identical
# key=value content, so mv is lossless. Re-run is a no-op once converged.
# "legacy_flat_name:key" pairs — key must match the call-site key.
LEGACY_STAMPS := \
	age.installed:age \
	sops.installed:sops \
	kopia.installed:kopia \
	checkmake.installed:checkmake \
	headscale.installed:headscale \
	pandoc.installed:pandoc \
	caddy.installed:caddy \
	dnsdist.stamp:dnsdist \
	kdig.stamp:kdig \
	prereqs-ok.stamp:prereqs-ok \
	docker-daemon.stamp:docker-daemon \
	prometheus_config_changed.stamp:prometheus-config-changed \
	prometheus_unit_changed.stamp:prometheus-unit-changed \
	wg_router_dirty.stamp:wg-router-dirty \
	wg_nas_dirty.stamp:wg-nas-dirty \
	wg-interfaces.stamp:wg-interfaces \
	wg-subnets.ok:wg-subnets-ok \
	unbound.restart:unbound-restart \
	prepare.stamp:prepare \
	tailscale.stamp:tailscale \
	watchdog-ok.stamp:watchdog-ok \
	vnstat-ok.stamp:vnstat-ok \
	deps-probes.stamp:deps-probes \
	installers-ok.stamp:installers-ok \
	deps-ok.stamp:deps-ok \
	host-route-ok.stamp:host-route-ok \
	gitleaks.stamp:gitleaks \
	dns-ok.stamp:dns-ok \
	tailscale-hygiene-ok.stamp:tailscale-hygiene-ok \
	caddy-build.stamp:caddy-build \
	go-$(GO_MODERN_VERSION).stamp:go-$(GO_MODERN_VERSION)

.PHONY: stamps-migrate
stamps-migrate: ensure-state-dirs | $(run_as_root)
	@set -euo pipefail; \
	moved=0; \
	for pair in $(LEGACY_STAMPS); do \
		old="$${pair%%:*}"; key="$${pair#*:}"; \
		oldp="$(STAMP_DIR_ROOT)/$$old"; \
		h="$$(printf '%s' "$$key" | sha256sum | awk '{print $$1}')"; \
		newp="$(STAMP_DIR_ROOT)/$${h:0:2}/$${h:2:3}/$$h.stamp"; \
		old_missing=0; [ -f "$$oldp" ] && [ ! -e "$$newp" ] && old_missing=1; \
		okv=6; \
		if [ -f "$$newp" ]; then \
			okv=$$(grep -Ec '^(version|sha256|owner|group|perm|type)=[^[:space:]]*$$' "$$newp" 2>/dev/null || true); \
		fi; \
		if [ "$$old_missing" -eq 1 ] || [ "$$okv" -ne 6 ]; then \
			$(call STAMP_WRITE,$(STAMP_DIR_ROOT)/$${h:0:2}/$${h:2:3}/$$h.stamp,migrate,$$key); \
			$(run_as_root) rm -f "$$oldp"; \
			if [ "$$old_missing" -eq 1 ]; then \
				$(VLOG) "➡️ migrated $$old -> $$newp"; \
			else \
				echo "♻️ rewrote legacy-content stamp at $$newp"; \
			fi; \
			moved=$$((moved+1)); \
		fi; \
	done; \
	echo "✅ stamps-migrate: $$moved stamp(s) rewritten"

.PHONY: stamps-reset
stamps-reset: | $(run_as_root)
	@echo "⚠️ Deleting all stamps under $(STAMP_DIR_ROOT) — every stamped target will reconverge."
	@$(run_as_root) find "$(STAMP_DIR_ROOT)" -type f -name '*.stamp' -delete
	@$(run_as_root) find "$(STAMP_DIR_ROOT)" -mindepth 1 -type d -empty -delete
	@echo "✅ stamps-reset: all stamps cleared"
