# ============================================================
# mk/99_lint.mk — lint orchestration
# ============================================================
# CONTRACT:
# - lint targets never mutate system state
# - install-* targets must either:
#   - have a corresponding verify-* target, or
#   - perform an explicit sentinel check
# - apt_install must not appear without post-install verification
# - lint-ci enforces all semantic invariants

# Tools (allow override)
SHELLCHECK ?= shellcheck
SHELLCHECK_OPTS ?= -s bash -x --external-sources --source-path=$(REPO_ROOT)
CODESPELL ?= codespell
CHECKMAKE ?= checkmake

# Files to lint
# Prefer git-tracked files; fallback to find for non-git contexts
SH_FILES := $(shell git -C $(REPO_ROOT) ls-files '*.sh' 2>/dev/null || true)
ifeq ($(strip $(SH_FILES)),)
SH_FILES := $(shell find $(REPO_ROOT) -type f -name '*.sh' -print)
endif

# Exclude archived scripts from linting
SH_FILES := $(filter-out archive/%,$(SH_FILES))


MK_FILES := $(shell git -C $(REPO_ROOT) ls-files 'mk/*.mk' 2>/dev/null || true)
ifeq ($(strip $(MK_FILES)),)
MK_FILES := $(wildcard $(REPO_ROOT)/mk/*.mk)
endif

MAKEFILES := $(REPO_ROOT)/Makefile $(MK_FILES)

define require_tool
@if ! command -v $(1) >/dev/null 2>&1; then \
	echo "❌ $(1) not installed"; \
	$(VLOG) "➡️ Run 'make deps' to install all lint dependencies"; \
	exit 2; \
fi
endef

.PHONY: lint-semantic lint-semantic-strict
lint-semantic:
	@$(VLOG) "🔍 Checking semantic invariants (permissive)..."; \
	bad=$$(grep -R "^[[:alnum:]_.-]*install-pkg-[[:alnum:]_.-]*:" mk/*.mk \
		| sed 's/:.*//' | sort -u \
		| while read f; do \
			grep -q "verify-pkg-" "$$f" || echo "$$f"; \
		  done); \
	if [ -n "$$bad" ]; then \
		echo "⚠️  Install targets without verify targets:"; \
		echo "$$bad"; \
	fi

lint-semantic-strict:
	@$(VLOG) "🚨 Enforcing semantic invariants..."; \
	bad=$$(grep -R "^[[:alnum:]_.-]*install-pkg-[[:alnum:]_.-]*:" mk/*.mk \
		| sed 's/:.*//' | sort -u \
		| while read f; do \
			grep -q "verify-pkg-" "$$f" || echo "$$f"; \
		  done); \
	if [ -n "$$bad" ]; then \
		echo "❌ install targets missing verification:"; \
		echo "$$bad"; \
		exit 1; \
	fi


.PHONY: lint lint-all lint-fast lint-ci lint-scripts-partial lint-scripts \
		lint-shellcheck \
		lint-shellcheck-strict \
		lint-makefile lint-makefile-strict lint-headscale lint-spell lint-spell-strict

# Default lint target: permissive full suite
lint: lint-all

# Fast lint: shell syntax + shellcheck + checkmake (permissive)
lint-fast: lint-gitignore lint-scripts lint-makefile \
	check-control-plane-reasoning \
	check-exec-surface \
	check-run-as-root-order \
	check-read-only \
	check-verbose

# cspell:ignore alnum checkmake headscale shellcheck
# Full lint: fast + spell checks + headscale config test (permissive)
lint-all: lint-fast lint-spell lint-headscale lint-no-recursive-make lint-sensitive
	@echo "✅ Lint passed"

# Strict CI lint: fail on any issue (ShellCheck warnings, checkmake errors, codespell)
lint-ci: lint-shellcheck-strict lint-makefile-strict lint-spell-strict lint-semantic-strict \
	check-control-plane-reasoning \
	check-exec-surface \
	check-run-as-root-order \
	check-read-only \
	check-verbose \
	lint-sensitive \
	lint-paths \
	secrets-identity-check \
	wireguard-exposed-fingerprints-verify
	@echo "✅ All checks passed (strict mode)."; \

# Run shell syntax check and ShellCheck across all tracked .sh files (permissive)
lint-scripts-partial:
	@$(VLOG) "🔍 Checking shell syntax for tracked .sh files..."; \
	command -v bash >/dev/null 2>&1 || { \
		echo "❌ bash not found (required for syntax check)"; exit 2; }; \
	if [ -z "$(SH_FILES)" ]; then \
		$(VLOG) "🔍 No shell files found to lint"; \
	else \
		rc=0; \
		for f in $(SH_FILES); do \
			[ -f "$$f" ] || { $(VLOG) "🔍 Skipping missing file: $$f"; continue; }; \
			$(VLOG) "🔍 bash -n $$f"; \
			bash -n "$$f" || { echo "❌ Syntax error in $$f"; rc=1; }; \
		done; \
		if [ $$rc -eq 0 ]; then \
			echo "✅ Shell syntax OK"; \
		fi; \
		exit $$rc; \
	fi

lint-scripts: lint-scripts-partial lint-shellcheck

# ShellCheck permissive: never fails the whole run (useful for local dev)
lint-shellcheck:
	@$(VLOG) "🔍 Scanning tracked shell files (permissive)"; \
	if ! command -v $(SHELLCHECK) >/dev/null 2>&1; then \
		$(VLOG) "🔍 shellcheck not installed; install with 'make deps' or set SHELLCHECK=..."; \
	else \
		if [ -z "$(SH_FILES)" ]; then \
			$(VLOG) "🔍 No shell files to check"; \
		else \
			for f in $(SH_FILES); do \
				[ -f "$$f" ] || { $(VLOG) "🔍 Skipping missing file: $$f"; continue; }; \
			$(VLOG) "🔍 $$f"; \
				if [ "$(VERBOSE)" -ge 1 ]; then \
					$(SHELLCHECK) $(SHELLCHECK_OPTS) "$$f" || true; \
				else \
					$(SHELLCHECK) $(SHELLCHECK_OPTS) "$$f" >/dev/null 2>&1 || true; \
				fi; \
			done; \
		fi; \
		echo "✅ ShellCheck scan complete"; \
	fi


# ShellCheck strict: fail on any ShellCheck non-zero exit
lint-shellcheck-strict:
	@$(call require_tool,$(SHELLCHECK))
	@$(VLOG) "🔍 Scanning tracked shell files (strict)"; \
	rc=0; \
	for f in $(SH_FILES); do \
		[ -f "$$f" ] || { $(VLOG) "🔍 Skipping missing file: $$f"; continue; }; \
		$(VLOG) "🔍 $$f"; \
		$(SHELLCHECK) $(SHELLCHECK_OPTS) "$$f" || rc=$$?; \
	done; \
	if [ $$rc -ne 0 ]; then \
		echo "❌ ShellCheck violations detected"; \
		exit $$rc; \
	fi; \
	echo "✅ ShellCheck OK"; \

# Spell checks: codespell (permissive)
lint-spell:
	@if command -v $(CODESPELL) >/dev/null 2>&1; then \
		$(VLOG) "🔍 Running codespell"; \
		$(CODESPELL) --ignore-words=.codespell-ignore scripts mk || true; \
		echo "✅ Spellcheck OK"; \
	else \
		$(VLOG) "🔍 codespell not installed"; \
	fi

# Spell checks strict: fail on any codespell issue
lint-spell-strict:
	@$(call require_tool,$(CODESPELL))
	@$(CODESPELL) --ignore-words=.codespell-ignore scripts mk; \
	echo "✅ Spellcheck OK"; \

# Lint Makefile using checkmake when available (permissive)
.PHONY: lint-makefile

lint-makefile:
	@if command -v "$(CHECKMAKE)" >/dev/null 2>&1; then \
		if [ -f "$(REPO_ROOT)/Makefile" ]; then \
			$(VLOG) "🔍 Linting Makefile (permissive)..."; \
			$(VLOG) "🔍 NOTE: checkmake warnings are advisory only"; \
			$(CHECKMAKE) "$(REPO_ROOT)/Makefile" 2>&1 \
				| grep -v '^[[:space:]]*minphony' \
				| grep -v '^[[:space:]]*"all"' \
				| grep -v '^[[:space:]]*"clean"' \
				| grep -v '^[[:space:]]*"test"' \
				|| true; \
			$(VLOG) "✅ Makefile lint completed (advisory only)"; \
		else \
			echo "⚠️ Makefile not found: $(REPO_ROOT)/Makefile; skipping lint"; \
		fi; \
	else \
		$(VLOG) "🔍 checkmake not installed; skipping Makefile lint"; \
	fi

.PHONY: lint-makefile-strict
lint-makefile-strict: $(REPO_ROOT)/Makefile
	@$(call require_tool,$(CHECKMAKE))
	@$(VLOG) "🚨 Linting Makefile (strict)..."
	@$(CHECKMAKE) "$<"
	@$(VLOG) "✅ Makefile lint OK"

# cspell:ignore configtest
# Headscale config test (use run_as_root helper).
# headscale installs to /usr/local/bin, which is NOT in run-as-root's
# hardened PATH (/usr/sbin:/usr/bin:/sbin:/bin) — resolve the absolute
# path up front instead of relying on command lookup after escalation.
# Always display warnings/errors; suppress informational logs on success.
# On failure, display complete diagnostics and preserve the exit status.
# /etc/headscale/config.yaml is 0640 headscale:headscale, so configtest
# needs privilege. run-as-root.sh exits 77 when sudo needs a password
# but there is no controlling terminal (CI, non-interactive make);
# report the skipped check explicitly. The
# `|| rc=$$?` guard is required: under .SHELLFLAGS -euo pipefail a
# failing output="$(...)" assignment would otherwise kill the shell
# before rc is captured.
lint-headscale: | $(run_as_root)
	@$(VLOG) "🔍 Linting /etc/headscale/config.yaml"; \
	if [ -z "$(run_as_root)" ]; then \
		$(VLOG) "🔍 run_as_root helper not defined; skipping headscale configtest"; \
		exit 0; \
	fi; \
	if command -v headscale >/dev/null 2>&1; then \
		hs_bin="$$(command -v headscale)"; \
	elif [ -x /usr/local/bin/headscale ]; then \
		hs_bin="/usr/local/bin/headscale"; \
	else \
		$(VLOG) "🔍 headscale binary not found; skipping headscale configtest"; \
		exit 0; \
	fi; \
	rc=0; \
	output="$$( $(run_as_root) "$$hs_bin" configtest --config /etc/headscale/config.yaml 2>&1 )" || rc=$$?; \
	if [ "$$rc" -eq 77 ] && printf '%s\n' "$$output" | grep -Fq "run-as-root: sudo authentication required but no controlling terminal"; then \
		echo "⚠️ SKIP: headscale configtest needs an authenticated terminal or root (lint incomplete)"; \
		exit 0; \
	fi; \
	if [ "$$rc" -ne 0 ]; then \
		if [ -n "$$output" ]; then \
			printf '%s\n' "$$output"; \
		fi; \
		echo "❌ Headscale config validation failed (exit $$rc)"; \
		exit "$$rc"; \
	fi; \
	if [ -n "$$output" ]; then \
		printf '%s\n' "$$output" | grep -E '(^|[[:space:]])(WRN|ERR|FTL)([[:space:]]|$$)' || true; \
	fi; \
	if [ "$(VERBOSE)" -ge 1 ]; then \
		echo "✅ Headscale config OK"; \
	fi

# Headscale config validation (strict)
lint-headscale-strict: | $(run_as_root)
	@$(VLOG) "🔍 Linting /etc/headscale/config.yaml (strict)..."; \
	if [ -z "$(run_as_root)" ]; then \
		echo "❌ run_as_root helper not defined"; exit 2; \
	elif command -v headscale >/dev/null 2>&1; then \
		hs_bin="$$(command -v headscale)"; \
	elif [ -x /usr/local/bin/headscale ]; then \
		hs_bin="/usr/local/bin/headscale"; \
	else \
		$(VLOG) "🔍 headscale binary not found; skipping headscale configtest"; \
		exit 0; \
	fi; \
	$(run_as_root) "$$hs_bin" configtest --config /etc/headscale/config.yaml >/dev/null 2>&1 || { echo "❌ Headscale config invalid"; exit 1; }; \
	echo "✅ Headscale config OK"; \

.PHONY: check-control-plane-reasoning
check-control-plane-reasoning:
	@$(call require_tool,rg)
	@$(VLOG) "🔍 Checking for forbidden intent-level semantic reasoning in router shell scripts..."; \
	set -eu; \
	if rg -n --hidden --no-ignore-vcs \
		-e '\|\s*uniq\s+-[cd]' \
		-e 'sort\s*\|\s*uniq' \
		-e 'awk.*(count|seen|found|dup|duplicate)' \
		-e 'awk.*exit\(' \
		scripts/; then \
		echo "❌ intent-level semantic reasoning detected in router shell scripts"; \
		exit 1; \
	else \
		echo "✅ No forbidden semantic reasoning detected"; \
	fi

.PHONY: check-run-as-root-order
check-run-as-root-order:
	@$(VLOG) "🔍 Checking run_as_root order-only dependencies..."; \
	python3 "$(REPO_ROOT)/scripts/check-run-as-root-order.py"

.PHONY: check-read-only
check-read-only:
	@$(VLOG) "🔍 Checking read-only boundary..."; \
	python3 "$(REPO_ROOT)/scripts/check-read-only.py"

.PHONY: check-verbose
check-verbose:
	@$(VLOG) "🔍 Checking VERBOSE canonical usage..."; \
	python3 "$(REPO_ROOT)/scripts/check-verbose.py"

.PHONY: check-exec-surface
check-exec-surface:
	@$(VLOG) "🔍 Checking executable surface..."; \
	violations=$$( \
		find scripts -type f -perm -111 \
			! -path 'scripts/legacy/*' \
			! -path 'scripts/helpers/*' \
			! -path 'scripts/systemd/*' \
			! -name '*.service' \
			! -name '*.path' \
			! -name '*.conf' \
			! -name '*.nft' \
			! -name '*.html' \
			! -name '*.c' \
			! -name '*.sh' \
	); \
	if [ -n "$$violations" ]; then \
		echo "❌ Unexpected executable files detected:"; \
		echo "$$violations" | sed 's/^/  - /'; \
		exit 1; \
	else \
		echo "✅ Executable surface is clean"; \
	fi

lint-dda:
	@$(VLOG) "🔍 Checking for DDA violations..."; \
	bad=$$(grep -RIn "/home/" scripts mk Makefile 2>/dev/null | grep -v "nolint" || true); \
	if [ -n "$$bad" ]; then \
		echo "❌ Found hardcoded home paths!"; \
		echo "$$bad"; \
		exit 1; \
	fi; \
	echo "✅ No DDA violations detected"; \

.PHONY: lint-no-recursive-make
lint-no-recursive-make:
	@$(VLOG) "🔍 Scanning for recursive make misuse"; \
	bad=$$( \
		grep -RIn "^[[:space:]]*@\s*\$$(MAKE)[[:space:]]" mk --include="*.mk" --color=never 2>/dev/null || true \
	); \
	if [ -n "$$bad" ]; then \
		echo "❌ Recursive make detected:"; \
		echo "$$bad"; \
		exit 1; \
	fi; \
	echo "✅ No recursive make misuse detected"; \

.PHONY: lint-sensitive
lint-sensitive:
	@bash "$(REPO_ROOT)/scripts/secrets-check.sh"

.PHONY: lint-paths
lint-paths:
	@$(VLOG) "🔍 Lint: checking for double slashes in filesystem paths..."; \
	if grep -R --exclude-dir=.git -nE '(^|[^:])/(/{2,})' Makefile mk \
		| grep -vE 'https?://|http://|https://'; then \
		echo "❌ Double slash detected in filesystem path"; \
		exit 1; \
	fi; \
	echo "✅ No double slashes in filesystem paths"; \
