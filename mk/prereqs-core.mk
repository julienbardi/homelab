# mk/prereqs-core.mk
# ------------------------------------------------------------
# prereqs-run, prereqs-ok, stamping, apt group install
# ------------------------------------------------------------

.PHONY: prereqs-run prereqs-ok reset-prereqs
.PHONY: prereqs-network-deps prereqs-system-deps

# Shared prerequisite execution body.
# Used by explicit execution and source-aware stamp generation.
# Each recipe line retains its own shell to preserve exit semantics.
define PREREQS_RUN_RECIPE
	@if [ "$(VERBOSE)" -ge 1 ]; then $(VLOG) "🔍 Running prereqs checks"; fi
	@if [ "$(VERBOSE)" -ge 1 ]; then $(VLOG) "📦 Installing prerequisite tools"; fi
	@$(call apt_install_group,$(PREREQS_PACKAGES))
	@sh -c '\
	NFT_BIN=""; \
	for candidate in /usr/sbin/nft /sbin/nft $$(command -v nft 2>/dev/null); do \
		if [ -x "$$candidate" ]; then \
			NFT_BIN="$$candidate"; \
			break; \
		fi; \
	done; \
	if [ -n "$$NFT_BIN" ] && "$$NFT_BIN" --version >/dev/null 2>&1; then \
		if [ "$(VERBOSE)" -ge 1 ]; then echo "✅ nft present ($$("$$NFT_BIN" --version))"; fi; \
	else \
		echo "❌ nft missing or invalid version"; \
		exit 1; \
	fi \
	'
endef

prereqs-run: $(PREREQS_SOURCES) | prereqs-ok
	@$(PREREQS_RUN_RECIPE)

prereqs-ok: $(STAMP_PREREQS_OK)

.DELETE_ON_ERROR: $(STAMP_PREREQS_OK)
$(STAMP_PREREQS_OK): $(PREREQS_SOURCES) | ensure-state-dirs
	@$(run_as_root) rm -f "$@"
	@$(PREREQS_RUN_RECIPE)
	@$(run_as_root) mkdir -p "$(dir $(STAMP_PREREQS_OK))"
	@printf 'ok\n' | $(run_as_root) tee "$@" >/dev/null
	@if [ "$(VERBOSE)" -ge 1 ]; then \
		echo "✅ prereqs-ok complete"; \
	fi

reset-prereqs: | $(run_as_root)
	@$(run_as_root) rm -f "$(STAMP_PREREQS_OK)"
	@$(VLOG) "🗑️ prereqs-ok reset"

prereqs-network-deps: ensure-host-default-route ensure-bootstrap-dns prereqs-tailscale-repo-verify prereqs-dns-warm
prereqs-system-deps: prereqs-helper-scripts install-ssh-config
