# --------------------------------------------------------------------
# mk/83_headscale-users.mk — Headscale user management
# --------------------------------------------------------------------
# CONTRACT:
# - Headscale >= 0.28 (no namespaces).
# - Users are global; segmentation is enforced via ACLs.
# - Uses $(run_as_root) from mk/01_common.mk.
# - Idempotent and safe under parallel make.
# - No secrets written to disk.
# --------------------------------------------------------------------

HS_BIN := $(HEADSCALE_BIN)

HEADSCALE_USERS := \
	lan \
	wan

.PHONY: headscale-users
headscale-users: headscale-user headscale-dirs
	@for user in $(HEADSCALE_USERS); do \
		$(run_as_root) "$(HS_BIN)" users create "$$user" >/dev/null 2>&1 || true; \
	done

.PHONY: headscale-users-list
headscale-users-list: headscale-user headscale-dirs
	@$(run_as_root) "$(HS_BIN)" users list
