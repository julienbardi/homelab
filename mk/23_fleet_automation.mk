# ============================================================
# mk/23_fleet_automation.mk — scheduled fleet maintenance
# ============================================================
# CONTRACT:
# - The weekly timer NEVER reboots automatically. Reboots are
#   gated behind an explicit operator-installed opt-in unit.
# - verify targets are read-only.
# - Converge targets are idempotent.
# ============================================================

FLEET_AUTOMAINT_SERVICE_SRC := $(REPO_ROOT)/config/systemd/homelab-fleet-update.service.in
FLEET_AUTOMAINT_SERVICE_DST := /etc/systemd/system/homelab-fleet-update.service
FLEET_AUTOMAINT_TIMER_SRC   := $(REPO_ROOT)/config/systemd/homelab-fleet-update.timer
FLEET_AUTOMAINT_TIMER_DST   := /etc/systemd/system/homelab-fleet-update.timer

FLEET_REBOOT_SERVICE_SRC := $(REPO_ROOT)/config/systemd/homelab-fleet-reboot.service.in
FLEET_REBOOT_SERVICE_DST := /etc/systemd/system/homelab-fleet-reboot.service
FLEET_REBOOT_TIMER_SRC   := $(REPO_ROOT)/config/systemd/homelab-fleet-reboot.timer
FLEET_REBOOT_TIMER_DST   := /etc/systemd/system/homelab-fleet-reboot.timer
# Reboot opt-in flag: reboot timer stays inert until this file exists.
FLEET_REBOOT_OPTIN_FILE  := /etc/homelab/fleet-reboot.enabled

ifndef INSTALL_FILE_IF_CHANGED
$(error INSTALL_FILE_IF_CHANGED not defined)
endif
ifndef run_as_root
$(error run_as_root not defined)
endif

.PHONY: \
	fleet-automaint-install \
	fleet-automaint-uninstall \
	fleet-reboot-optin \
	fleet-reboot-optout \
	fleet-reboot-install \
	reboot-if-required \
	verify-fleet-automaint

# Weekly maintenance: update fleet, then converge + sanity.
.PHONY: fleet-automaint-install
fleet-automaint-install: ensure-state-dirs $(BOOTSTRAP_CORE)
	@set -eu; \
	changed=0; \
	$(call install_file,$(FLEET_AUTOMAINT_SERVICE_SRC),$(FLEET_AUTOMAINT_SERVICE_DST),root,root,0644) || \
		{ [ $$? -eq $(INSTALL_IF_CHANGED_EXIT_CHANGED) ] && changed=1 || exit $$?; }; \
	$(call install_file,$(FLEET_AUTOMAINT_TIMER_SRC),$(FLEET_AUTOMAINT_TIMER_DST),root,root,0644) || \
		{ [ $$? -eq $(INSTALL_IF_CHANGED_EXIT_CHANGED) ] && changed=1 || exit $$?; }; \
	$(call install_file,$(FLEET_REBOOT_SERVICE_SRC),$(FLEET_REBOOT_SERVICE_DST),root,root,0644) || \
		{ [ $$? -eq $(INSTALL_IF_CHANGED_EXIT_CHANGED) ] && changed=1 || exit $$?; }; \
	$(call install_file,$(FLEET_REBOOT_TIMER_SRC),$(FLEET_REBOOT_TIMER_DST),root,root,0644) || \
		{ [ $$? -eq $(INSTALL_IF_CHANGED_EXIT_CHANGED) ] && changed=1 || exit $$?; }; \
	if [ "$$changed" -eq 1 ]; then \
		$(run_as_root) systemctl daemon-reload; \
	fi; \
	$(run_as_root) sh -c '\
		systemctl enable --now homelab-fleet-update.timer; \
		systemctl enable --now homelab-fleet-reboot.timer; \
	'; \
	$(run_as_root) systemctl disable --now homelab-fleet-reboot.service 2>/dev/null || true; \
	echo "✅ fleet automation installed (update weekly Sun 04:30, reboot opt-in)"

fleet-automaint-uninstall: | $(run_as_root)
	@$(run_as_root) sh -eu -c '\
		systemctl disable --now homelab-fleet-update.timer homelab-fleet-reboot.timer \
			homelab-fleet-update.service homelab-fleet-reboot.service 2>/dev/null || true; \
		rm -f "$(FLEET_AUTOMAINT_SERVICE_DST)" "$(FLEET_AUTOMAINT_TIMER_DST)" \
			"$(FLEET_REBOOT_SERVICE_DST)" "$(FLEET_REBOOT_TIMER_DST)"; \
		systemctl daemon-reload'
	@echo "✅ fleet automation uninstalled (opt-in flag preserved: $(FLEET_REBOOT_OPTIN_FILE))"

# Opt-in: the ONLY way an automatic reboot can ever happen.
fleet-reboot-optin: | $(run_as_root)
	@$(run_as_root) sh -eu -c '\
		mkdir -p /etc/homelab; \
		touch "$(FLEET_REBOOT_OPTIN_FILE)"; \
		systemctl enable --now homelab-fleet-reboot.timer 2>/dev/null || true'
	@echo "✅ Automatic reboots OPTED IN ($(FLEET_REBOOT_OPTIN_FILE))"
	@echo "   Reboots only occur if /var/run/reboot-required exists,"
	@echo "   only within the reboot window (monthly, Sunday 04:45),"
	@echo "   and only after fleet-update converged successfully."

fleet-reboot-optout: | $(run_as_root)
	@$(run_as_root) sh -eu -c '\
		rm -f "$(FLEET_REBOOT_OPTIN_FILE)"; \
		systemctl stop homelab-fleet-reboot.timer 2>/dev/null || true'
	@echo "✅ Automatic reboots OPTED OUT (flag removed)"

fleet-reboot-install: fleet-automaint-install

# Manual controlled reboot path (also what the opt-in timer calls).
reboot-if-required: | $(run_as_root)
	@if [ ! -f /var/run/reboot-required ]; then \
		echo "✅ No reboot required"; \
		exit 0; \
	fi; \
	echo "⚠️ /var/run/reboot-required present — kernel/userspace updates pending"; \
	cat /var/run/reboot-required.pkgs 2>/dev/null || true; \
	if [ "$(FLEET_FORCE_REBOOT)" != "1" ]; then \
		$(VLOG) "➡️ Reboot refused. Explicitly run: sudo make reboot-if-required FLEET_FORCE_REBOOT=1"; \
		exit 1; \
	fi; \
	$(VLOG) "🔄 Controlled reboot in 60s (cancel with: sudo shutdown -c)"; \
	$(run_as_root) shutdown -r +1 "homelab: scheduled reboot after fleet update"

# HC-005: fleet automation must be present and armed.
.PHONY: verify-fleet-automaint
verify-fleet-automaint: | $(run_as_root)
	@$(run_as_root) systemctl is-enabled --quiet homelab-fleet-update.timer || { \
		echo "❌ homelab-fleet-update.timer not enabled — fleet never updates automatically"; \
		echo "Recovery: make fleet-automaint-install"; \
		exit 1; \
	}
	@$(run_as_root) systemctl is-active --quiet homelab-fleet-update.timer || { \
		echo "❌ homelab-fleet-update.timer not active"; \
		echo "Recovery: make fleet-automaint-install"; \
		exit 1; \
	}
	@if [ -f "$(FLEET_REBOOT_OPTIN_FILE)" ]; then \
		echo "⚠️ Automatic reboots are OPTED IN ($(FLEET_REBOOT_OPTIN_FILE))"; \
	else \
		echo "✅ Automatic reboots disabled (opt-in only)"; \
	fi
	@echo "✅ Weekly fleet maintenance scheduled"
