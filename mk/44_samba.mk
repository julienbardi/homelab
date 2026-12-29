# mk/44_samba.mk — Included by top-level Makefile
# Managed Samba config for pve (see config/smb.conf header for contract).

SAMBA_CONF_SRC     := $(REPO_ROOT)/config/smb.conf
SAMBA_CONF_DEST    := /etc/samba/smb.conf
SAMBA_CONF_SHADOW  := $(STAMP_DIR_ROOT)/smb.conf.shadow

# Filesystem side of the [share] contract (config/smb.conf): /tank/share is
# group-writable via sambashare (julie + leona); subdirs (Backup, KopiaPVE,
# ...) stay root-only. /home/leona must be writable by leona for [homes].
SAMBA_SHARE_DIR    := /tank/share
SAMBA_SHARE_GROUP  := sambashare
SAMBA_SHARE_USERS  := julie leona

# mDNS advertisement so the host shows its lowercase hostname in Windows'
# Network sidebar (mDNS is case-preserving; the NetBIOS browse list is not —
# see config/avahi/smb.service header). UDP 5353 stays LAN-only per
# docs/nas-firewall-hardening.md.
AVAHI_SMB_SRC   := $(REPO_ROOT)/config/avahi/smb.service
AVAHI_SMB_DEST  := /etc/avahi/services/smb.service
AVAHI_CONF_SRC  := $(REPO_ROOT)/config/avahi/avahi-daemon.conf
AVAHI_CONF_DEST := /etc/avahi/avahi-daemon.conf
AVAHI_CONF_SHADOW := $(STAMP_DIR_ROOT)/avahi-daemon.conf.shadow
AVAHI_SMB_SHADOW := $(STAMP_DIR_ROOT)/smb.service.shadow

.PHONY: deploy-samba
deploy-samba: $(SAMBA_CONF_SRC) ensure-state-dirs | $(run_as_root)
	@$(call require_file,$(SAMBA_CONF_SRC))
	@if ! command -v testparm >/dev/null 2>&1; then \
		echo "❌ Missing required tool: testparm (install samba-common-bin)"; \
		exit 1; \
	fi
	@$(VLOG) "🔍 Validating Samba config..."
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
		$(VLOG) "🔄 smb.conf changed — installing and reloading smbd"; \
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
		$(VLOG) "🟢 smb.conf already up-to-date"; \
	fi

# Converge the filesystem side of the [share] contract. Idempotent:
# group membership, /tank/share 2770 root:sambashare, and /home/leona
# ownership are only changed when they drift. Subdirs of /tank/share are
# deliberately untouched (root-only: Kopia repo, jellyfin media).
.PHONY: samba-permissions
samba-permissions: | $(run_as_root)
	@for u in $(SAMBA_SHARE_USERS); do \
		if ! id -nG "$$u" 2>/dev/null | tr ' ' '\n' | grep -qx "$(SAMBA_SHARE_GROUP)"; then \
			echo "➕ Adding $$u to $(SAMBA_SHARE_GROUP)"; \
			$(run_as_root) usermod -aG "$(SAMBA_SHARE_GROUP)" "$$u"; \
		fi; \
	done
	@if [ ! -d "$(SAMBA_SHARE_DIR)" ]; then \
		echo "❌ $(SAMBA_SHARE_DIR) missing — refusing to create it"; \
		exit 1; \
	fi
	@if [ "$$(stat -c '%U:%G %a' "$(SAMBA_SHARE_DIR)")" != "root:$(SAMBA_SHARE_GROUP) 2770" ]; then \
		$(VLOG) "🔄 Converging $(SAMBA_SHARE_DIR) to root:$(SAMBA_SHARE_GROUP) 2770"; \
		$(run_as_root) chown root:$(SAMBA_SHARE_GROUP) "$(SAMBA_SHARE_DIR)"; \
		$(run_as_root) chmod 2770 "$(SAMBA_SHARE_DIR)"; \
	fi
	@if [ "$$(stat -c '%U:%G %a' /home/leona)" != "leona:leona 755" ]; then \
		$(VLOG) "🔄 Converging /home/leona to leona:leona 755"; \
		$(run_as_root) chown leona:leona /home/leona; \
		$(run_as_root) chmod 755 /home/leona; \
	fi
	@$(VLOG) "🟢 Samba permissions converged"

# prereqs-ok guarantees avahi-daemon/avahi-utils are installed (PREREQS_PACKAGES);
# deploy-mdns only converges config + service state. Files install via the
# IFC-v3 engine (shadow + change detection) like deploy-samba; restart only
# fires when something actually changed.
.PHONY: deploy-mdns
deploy-mdns: $(AVAHI_CONF_SRC) $(AVAHI_SMB_SRC) prereqs-ok | $(run_as_root)
	@changed=0; rc=0; \
	$(call install_file,$(AVAHI_CONF_SRC),$(AVAHI_CONF_SHADOW),0,0,0644) || rc=$$?; \
	case "$${rc:-0}" in \
		0) ;; \
		$(INSTALL_IF_CHANGED_EXIT_CHANGED)) changed=1 ;; \
		*) exit "$$rc" ;; \
	esac; \
	$(call install_file,$(AVAHI_SMB_SRC),$(AVAHI_SMB_SHADOW),0,0,0644) || rc=$$?; \
	case "$${rc:-0}" in \
		0) ;; \
		$(INSTALL_IF_CHANGED_EXIT_CHANGED)) changed=1 ;; \
		*) exit "$$rc" ;; \
	esac; \
	if [ $$changed -eq 1 ]; then \
		$(VLOG) "🔄 avahi config changed — installing and restarting avahi-daemon"; \
		$(run_as_root) install -m 0644 -o root -g root \
			"$(AVAHI_CONF_SHADOW)" "$(AVAHI_CONF_DEST)"; \
		$(run_as_root) install -m 0644 -o root -g root \
			"$(AVAHI_SMB_SHADOW)" "$(AVAHI_SMB_DEST)"; \
		$(run_as_root) systemctl enable --now avahi-daemon; \
		$(run_as_root) systemctl restart avahi-daemon; \
	else \
		$(VLOG) "🟢 avahi config already up-to-date"; \
	fi
	@echo "✅ mDNS deployed — 'pve' advertised via _smb._tcp on vmbr0 only"

.PHONY: samba-status
samba-status: | $(run_as_root)
	@if ! command -v avahi-browse >/dev/null 2>&1; then \
		$(VLOG) "ℹ️ avahi-browse not installed — verify with: avahi-browse -rt _smb._tcp"; \
		exit 0; \
	fi
	@if [ "$${VERBOSE:-0}" -ge 1 ]; then \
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
