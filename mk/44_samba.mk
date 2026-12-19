# mk/44_samba.mk — Included by top-level Makefile
# Managed Samba config for pve (see config/smb.conf header for contract).

SAMBA_CONF_SRC     := $(REPO_ROOT)/config/smb.conf
SAMBA_CONF_DEST    := /etc/samba/smb.conf
SAMBA_CONF_SHADOW  := $(STAMP_DIR_ROOT)/smb.conf.shadow

# mDNS advertisement so the host shows its lowercase hostname in Windows'
# Network sidebar (mDNS is case-preserving; the NetBIOS browse list is not —
# see config/avahi/smb.service header). UDP 5353 stays LAN-only per
# docs/nas-firewall-hardening.md.
AVAHI_SMB_SRC   := $(REPO_ROOT)/config/avahi/smb.service
AVAHI_SMB_DEST  := /etc/avahi/services/smb.service
AVAHI_CONF_SRC  := $(REPO_ROOT)/config/avahi/avahi-daemon.conf
AVAHI_CONF_DEST := /etc/avahi/avahi-daemon.conf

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

.PHONY: deploy-mdns
deploy-mdns: $(AVAHI_CONF_SRC) $(AVAHI_SMB_SRC) | $(run_as_root)
	@if ! dpkg -s avahi-daemon >/dev/null 2>&1; then \
		echo "📦 Installing avahi-daemon + avahi-utils..."; \
		$(run_as_root) apt-get install -y -qq avahi-daemon avahi-utils; \
	elif ! command -v avahi-browse >/dev/null 2>&1; then \
		echo "📦 Installing avahi-utils..."; \
		$(run_as_root) apt-get install -y -qq avahi-utils; \
	fi
	@$(run_as_root) install -m 0644 -o root -g root \
		"$(AVAHI_CONF_SRC)" "$(AVAHI_CONF_DEST)"
	@$(run_as_root) install -m 0644 -o root -g root \
		"$(AVAHI_SMB_SRC)" "$(AVAHI_SMB_DEST)"
	@$(run_as_root) systemctl enable --now avahi-daemon
	@$(run_as_root) systemctl restart avahi-daemon
	@echo "✅ mDNS deployed — 'pve' advertised via _smb._tcp on vmbr0 only"

.PHONY: samba-status
samba-status:
	@if ! command -v avahi-browse >/dev/null 2>&1; then \
		echo "ℹ️ avahi-browse not installed — verify with: avahi-browse -rt _smb._tcp"; \
		exit 0; \
	fi
	@if [ "$${VERBOSE:-0}" = "1" ]; then \
		testparm -s 2>/dev/null | grep -E '^\[' || true; \
		echo "---"; \
		$(run_as_root) net usershare list 2>/dev/null || true; \
		echo "---"; \
		avahi-browse -rt _smb._tcp 2>/dev/null || true; \
	else \
		if avahi-browse -rpt _smb._tcp 2>/dev/null \
			| awk -F';' '$$4=="pve" {found=1} END {exit !found}'; then \
			echo "✅ \\\\pve reachable via mDNS (VERBOSE=1 to list all)"; \
		elif [ "$${MDNS_DEBUG:-0}" = "1" ]; then \
			echo "--- debug: raw avahi-browse -rpt _smb._tcp ---"; \
			avahi-browse -rpt _smb._tcp 2>/dev/null || true; \
		else \
			echo "❌ \\\\pve not found in mDNS browse"; \
			echo "   retry in ~60s (registration propagates), then check:"; \
			echo "     MDNS_DEBUG=1 make samba-status"; \
		fi; \
	fi
