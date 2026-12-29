# ============================================================
# mk/20_mcp.mk
# Developer MCP tooling invariants
# ============================================================

# MCP support is a developer tooling invariant.
# Installation logic belongs in mk/10_local_tools.mk.
# This module validates that the required MCP runtime
# contract is satisfied without mutating host state.

.PHONY: validate-mcp-node mcp-preflight

validate-mcp-node:
	@NODE_MAJOR="$(strip $(_mcp_node_major))"; \
	if [ "$$NODE_MAJOR" -lt 24 ]; then \
		echo "❌ MCP filesystem server requires Node.js >= 24"; \
		echo "   Installed: $$(node --version 2>/dev/null || echo missing)"; \
		echo "   Run: make install-node24"; \
		exit 1; \
	fi; \
	if [ "$${VERBOSE:-0}" -ge 1 ]; then \
		echo "✅ Node.js $$(node --version) satisfies MCP requirements"; \
	fi

mcp-preflight: validate-mcp-node
	@if [ "$${VERBOSE:-0}" -ge 1 ]; then \
		echo "✅ MCP runtime prerequisites satisfied"; \
	fi
