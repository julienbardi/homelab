# mk/44_samba.mk — Included by top-level Makefile
# Managed Samba config for pve (see config/smb.conf header for contract).

SAMBA_CONF_SRC     := $(REPO_ROOT)/config/smb.conf
SAMBA_CONF_DEST    := /etc/samba/smb.conf
SAMBA_CONF_SHADOW  := $(STAMP_DIR_ROOT)/smb.conf.shadow

.PHONY: deploy-samba
deploy-samba: $(SAMBA_CONF_SRC) ensure-state-dirs | $(run_as_root)
	@$(call require_file,$(SAMBA_CONF_SRC))
	@if ! command -v testparm >/dev/null 2>&1; then \
		echo "❌ Missing required tool: testparm (install samba-common-bin)"; \
		exit 1; \
	fi
	@echo "🔎 Validating Samba config..."
	@testparm -s --suppress-prompt "$(SAMBA_CONF_SRC)" >/dev/null || { \
		echo "❌ smb.conf failed validation — refusing to deploy"; \
		exit 1; \
	}
	@changed=0; rc=0; \
	$(call install_file,$(SAMBA_CONF_SRC),$(SAMBA_CONF_SHADOW),0,0,0644) || rc=$$?; \
	case "$${rc:-0}" in \
		0) ;; \
		$(INSTALL_IF_CHANGED_EXIT_CHANGED)) changed=1 ;; \
		*) exit "$$rc" ;; \
	esac; \
	if [ $$changed -eq 1 ]; then \
		echo "🔄 smb.conf changed — installing and reloading smbd"; \
		$(run_as_root) install -m 0644 -o root -g root \
			"$(SAMBA_CONF_SHADOW)" "$(SAMBA_CONF_DEST)"; \
		if systemctl is-active --quiet smbd 2>/dev/null || \
		   systemctl is-active --quiet samba 2>/dev/null; then \
			$(run_as_root) smbcontrol smbd reload-config; \
			echo "✅ smbd reloaded"; \
		else \
			echo "⚠️ smbd not running — start it: systemctl enable --now smbd"; \
		fi; \
	else \
		echo "🟢 smb.conf already up-to-date"; \
	fi

.PHONY: samba-status
samba-status:
	@testparm -s 2>/dev/null | grep -E '^\[' || true
	@echo "---"
	@$(run_as_root) net usershare list 2>/dev/null || true
