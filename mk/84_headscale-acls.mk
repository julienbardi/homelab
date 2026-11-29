# --------------------------------------------------------------------
# mk/84_headscale-acls.mk — Headscale ACL management
# --------------------------------------------------------------------
# CONTRACT:
# Requires namespaces and users to already exist.
# Installs ACL file atomically with safe permissions.
# Restarts headscale only if ACL file is updated.
# No secrets written to disk.
# --------------------------------------------------------------------

# VERSION: 2026.11.28-ifc-converged

ACL_SRC ?= $(REPO_ROOT)/config/headscale/acl.json
ACL_DST ?= /etc/headscale/acl.json

.PHONY: headscale-acls

headscale-acls: headscale-user headscale-dirs $(ACL_SRC) $(run_as_root) $(INSTALL_FILE_IF_CHANGED)

	@if [ "$(VERBOSE)" -ge 1 ]; then \
		echo "🛡️ Ensuring Headscale daemon is running and socket is ready..."; \
	fi; \
	$(run_as_root) systemctl start headscale || true; \
	\
	if [ "$(VERBOSE)" -ge 1 ]; then \
		echo "🛡️ Validating Headscale ACL policy..."; \
		$(run_as_root) headscale policy check --file "$(ACL_SRC)"; \
	else \
		$(run_as_root) headscale policy check --file "$(ACL_SRC)" >/dev/null; \
	fi || { \
		echo "❌ ACL validation failed"; \
		exit 1; \
	}; \
	\
	rc=0; \
	$(run_as_root) $(INSTALL_FILE_IF_CHANGED) -q \
		"" "" "$(ACL_SRC)" \
		"" "" "$(ACL_DST)" \
		$(HEADSCALE_USER) $(HEADSCALE_GROUP) 0640 \
		|| rc=$$?; \
	case "$$rc" in \
	$(INSTALL_IF_CHANGED_EXIT_UNCHANGED)) \
		;; \
	$(INSTALL_IF_CHANGED_EXIT_CHANGED)) \
		echo "🔄 ACL policy changed — flagging restart"; \
		touch "$(HEADSCALE_CHANGED_STAMP)"; \
		;; \
	*) \
		echo "❌ ACL installation failed (exit $$rc)"; \
		exit "$$rc"; \
		;; \
	esac; \
	\
	if [ "$(VERBOSE)" -ge 1 ]; then \
		echo "✅ Headscale ACL policy processed and validated"; \
	fi