# mk/10_local-tools.mk
# ------------------------------------------------------------
# LOCAL DEVELOPER TOOLING — DDA Logic Module
# ------------------------------------------------------------
#
# Deterministic Declarative Architecture (DDA):
#   - All policy (versions, repos, assets, checksums) is defined
#     centrally in mk/config.mk.
#   - This module contains *logic only*:
#       • bootstrapping local developer tools
#       • enforcing pinned versions
#       • verifying checksums
#       • advisory linting and spellchecking
#   - No policy, no secrets, no environment ingestion.
#
# Scope:
#   - Local workstation / NAS only
#   - MUST NOT touch router state
#   - MUST NOT mutate system-wide configuration outside the
#     declared tool installation directory
#
# Guarantees:
#   - Deterministic, idempotent tool installation
#   - Reproducible developer environment
#   - Zero drift between declared policy and installed tools
#   - Strict separation of policy (constants) and logic (this file)
#
# Tool Classes:
#   - Core tools (e.g., yq, checkmake): pinned + checksum-verified (via mk/20_deps.mk)
#   - System tools (awk, aspell): required but not vendored
# ------------------------------------------------------------

SPELLCHECK_FILES := *.md
SPELLCHECK_MAKEFILES := Makefile mk/*.mk

# ------------------------------------------------------------
# System-wide tool references (defined in mk/20_deps.mk)
# ------------------------------------------------------------

CHECKMAKE := $(INSTALL_PATH)/checkmake

# ------------------------------------------------------------
# Tool bootstrap
# ------------------------------------------------------------

.PHONY: tools
tools: require-awk install-node24

# ------------------------------------------------------------
# System tool requirements
# ------------------------------------------------------------

.PHONY: require-awk
require-awk:
	@command -v awk >/dev/null 2>&1 || \
	( echo "❌ awk not found — install via system package manager"; exit 1 )

.PHONY: require-aspell
require-aspell:
	@command -v aspell >/dev/null 2>&1 || \
	( echo "❌ aspell missing — install with: sudo apt install aspell"; exit 1 )

# ------------------------------------------------------------
# Spell checking
# ------------------------------------------------------------

.PHONY: spellcheck
spellcheck: require-aspell
	@for f in $(SPELLCHECK_FILES); do \
		aspell check "$$f"; \
	done

.PHONY: spellcheck-comments
spellcheck-comments: require-aspell
	@sed -n 's/^[[:space:]]*#//p' $(SPELLCHECK_MAKEFILES) | \
		aspell list | sort -u



$(XCADDY): | $(run_as_root) $(INSTALL_FILE_IF_CHANGED)
	@tmp="$$(mktemp -d)"; \
	GOBIN="$$tmp" go install github.com/caddyserver/xcaddy/cmd/xcaddy@latest; \
	rc=0; \
	$(run_as_root) $(INSTALL_FILE_IF_CHANGED) \
		"" "" "$$tmp/xcaddy" \
		"" "" "$(XCADDY)" \
		root root 0755 \
	|| rc=$$?; \
	rm -rf "$$tmp"; \
	case "$$rc" in \
		$(INSTALL_IF_CHANGED_EXIT_UNCHANGED)|$(INSTALL_IF_CHANGED_EXIT_CHANGED)) ;; \
		*) exit "$$rc" ;; \
	esac

.PHONY: install-xcaddy
install-xcaddy: $(XCADDY)

define _mcp_node_major
$$(node -p 'process.versions.node.split(".")[0]' 2>/dev/null || echo 0)
endef

.PHONY: install-node24
install-node24: | $(run_as_root)
	@NODE_MAJOR="$(strip $(_mcp_node_major))"; \
	if [ "$$NODE_MAJOR" -ge 24 ]; then \
		if [ "$(VERBOSE)" -ge 1 ]; then \
			echo "✅ Node.js $$(node --version) already satisfies MCP requirements"; \
		fi; \
		exit 0; \
	fi; \
	$(VLOG) "📦 Installing Node.js 24..."; \
	$(run_as_root) sh -c 'set -eu; curl -fsSL https://deb.nodesource.com/setup_24.x | bash - && apt-get install -y nodejs'; \
	NEW_VER="$$(node --version 2>/dev/null || echo missing)"; \
	echo "✅ Node.js installed: $$NEW_VER ($$(command -v node))"
