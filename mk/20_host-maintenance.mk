# 20_host-maintenance.mk

define update_ct
	@set -eu; \
	ctid="$(1)"; \
	name="$(2)"; \
	started_by_us=0; \
	upgrade_active=0; \
	upgrade_completed=0; \
	cleanup() { \
		rc="$$1"; \
		trap - 0 HUP INT TERM; \
		if [ "$$started_by_us" -eq 1 ]; then \
			if [ "$$upgrade_active" -eq 1 ]; then \
				echo "⚠️ CT $$ctid left running: upgrade interrupted or failed"; \
			else \
				echo "⏹️ Restoring stopped state for CT $$ctid"; \
				if ! $(run_as_root) pct shutdown "$$ctid" --timeout 120; then \
					echo "❌ CT $$ctid graceful shutdown failed"; \
					[ "$$rc" -ne 0 ] || rc=1; \
				fi; \
				status="$$( $(run_as_root) pct status "$$ctid" )" || { \
					echo "❌ Cannot verify CT $$ctid status"; \
					[ "$$rc" -ne 0 ] || rc=1; \
					status=""; \
				}; \
				if [ "$$status" != "status: stopped" ]; then \
					echo "❌ CT $$ctid is not stopped: $$status"; \
					[ "$$rc" -ne 0 ] || rc=1; \
				fi; \
				if [ "$$rc" -eq 0 ] && [ "$$upgrade_completed" -eq 1 ]; then \
					echo "✅ CT $$ctid ($$name) updated"; \
				fi; \
			fi; \
		fi; \
		exit "$$rc"; \
	}; \
	trap 'cleanup $$?' 0; \
	trap 'exit 129' HUP; \
	trap 'exit 130' INT; \
	trap 'exit 143' TERM; \
	status="$$( $(run_as_root) pct status "$$ctid" )" || { \
		echo "❌ Cannot determine CT $$ctid status"; \
		exit 1; \
	}; \
	case "$$status" in \
		"status: running") ;; \
		"status: stopped") \
			echo "▶️ Starting CT $$ctid ($$name)"; \
			started_by_us=1; \
			$(run_as_root) pct start "$$ctid"; \
			sleep 5; \
			;; \
		*) \
			echo "❌ Unexpected CT $$ctid status: $$status"; \
			exit 1; \
			;; \
	esac; \
	$(VLOG) "🚀 Updating CT $$ctid ($$name)"; \
	upgrade_active=1; \
	if $(run_as_root) pct exec "$$ctid" -- sh -eu -c '\
		export DEBIAN_FRONTEND=noninteractive; \
		apt-get update; \
		apt-get -y full-upgrade; \
		apt-get -y autoremove; \
		apt-get clean; \
		if [ -f /var/run/reboot-required ]; then \
			echo "⚠️ CT $(1) requires restart"; \
		fi'; then \
		upgrade_active=0; \
		upgrade_completed=1; \
		if [ "$$started_by_us" -eq 0 ]; then \
			echo "✅ CT $$ctid ($$name) updated"; \
		fi; \
	else \
		rc="$$?"; \
		echo "❌ CT $$ctid ($$name) upgrade failed (exit $$rc)"; \
		exit "$$rc"; \
	fi
endef

.PHONY: update-pve
update-pve:
	@$(update_pve)

.PHONY: update-ct227
update-ct227:
	@$(call update_ct,227,netbird-exit)

.PHONY: update-ct224
update-ct224:
	@$(call update_ct,224,jellyfin)

.PHONY: update-ct225
update-ct225:
	@$(call update_ct,225,immich)

.PHONY: update-ct226
update-ct226:
	@$(call update_ct,226,open-webui)

.PHONY: update-vm106
update-vm106: | $(run_as_root)
	@set -eu; \
	vmid=106; \
	name="debian"; \
	started_by_us=0; \
	upgrade_active=0; \
	upgrade_completed=0; \
	cleanup() { \
		rc="$$1"; \
		trap - 0 HUP INT TERM; \
		if [ "$$started_by_us" -eq 1 ]; then \
			if [ "$$upgrade_active" -eq 1 ]; then \
				echo "⚠️ VM $$vmid left running: upgrade interrupted or failed"; \
			else \
				echo "⏹️ Restoring stopped state for VM $$vmid"; \
				if ! $(run_as_root) qm shutdown "$$vmid" --timeout 120; then \
					echo "❌ VM $$vmid graceful shutdown failed"; \
					[ "$$rc" -ne 0 ] || rc=1; \
				fi; \
				status="$$( $(run_as_root) qm status "$$vmid" )" || { \
					echo "❌ Cannot verify VM $$vmid status"; \
					[ "$$rc" -ne 0 ] || rc=1; \
					status=""; \
				}; \
				if [ "$$status" != "status: stopped" ]; then \
					echo "❌ VM $$vmid is not stopped: $$status"; \
					[ "$$rc" -ne 0 ] || rc=1; \
				fi; \
			fi; \
		fi; \
		if [ "$$rc" -eq 0 ] && [ "$$upgrade_completed" -eq 1 ]; then \
			echo "✅ VM $$vmid ($$name) updated"; \
		fi; \
		exit "$$rc"; \
	}; \
	trap 'cleanup $$?' 0; \
	trap 'exit 129' HUP; \
	trap 'exit 130' INT; \
	trap 'exit 143' TERM; \
	$(VLOG) "🚀 Updating VM $$vmid ($$name)"; \
	status="$$( $(run_as_root) qm status "$$vmid" )" || { \
		echo "❌ Cannot determine VM $$vmid status"; \
		exit 1; \
	}; \
	case "$$status" in \
		"status: running") ;; \
		"status: stopped") \
			echo "▶️ Starting VM $$vmid"; \
			started_by_us=1; \
			$(run_as_root) qm start "$$vmid"; \
			;; \
		*) \
			echo "❌ Unexpected VM $$vmid status: $$status"; \
			exit 1; \
			;; \
	esac; \
	ready=0; \
	attempt=0; \
	while [ "$$attempt" -lt 30 ]; do \
		attempt=$$((attempt + 1)); \
		if ssh -o BatchMode=yes -o ConnectTimeout=3 debian \
			'sudo -n true' >/dev/null 2>&1; then \
			ready=1; \
			break; \
		fi; \
		sleep 2; \
	done; \
	if [ "$$ready" -ne 1 ]; then \
		echo "❌ VM $$vmid SSH/sudo unavailable"; \
		exit 1; \
	fi; \
	upgrade_active=1; \
	if ssh -o BatchMode=yes -o ConnectTimeout=10 debian \
		"sudo -n sh -eu -c ' \
			export DEBIAN_FRONTEND=noninteractive; \
			apt-get update; \
			apt-get -y full-upgrade; \
			apt-get -y autoremove; \
			apt-get clean; \
			if [ -f /var/run/reboot-required ]; then \
				echo \"⚠️ VM reboot required\"; \
			else \
				echo \"✅ No reboot required\"; \
			fi'"; then \
		upgrade_active=0; \
		upgrade_completed=1; \
	else \
		rc="$$?"; \
		echo "❌ VM $$vmid ($$name) upgrade failed (exit $$rc)"; \
		exit "$$rc"; \
	fi

define update_pve
	@$(VLOG) "🚀 Updating Proxmox OS packages"
	@$(run_as_root) sh -eu -c '\
		export DEBIAN_FRONTEND=noninteractive; \
		apt-get update; \
		apt-get -y full-upgrade; \
		apt-get -y autoremove; \
		apt-get clean; \
		if [ -f /var/run/reboot-required ]; then \
			echo "⚠️ Proxmox reboot required"; \
		else \
			echo "✅ No reboot required"; \
		fi'
endef

.PHONY: update-linux-guests
.NOTPARALLEL: update-linux-guests
update-linux-guests: \
	update-ct224 \
	update-ct225 \
	update-ct226 \
	update-ct227 \
	update-vm106
	@echo "✅ Linux guests updated"

.PHONY: update-linux-fleet-pve
update-linux-fleet-pve: update-linux-guests
	@$(update_pve)

# HC-004
# Online ext4 scrubbing: root LV (ext4 on LVM) must be checked periodically;
# a July-only fsck cadence let inconsistencies accumulate unnoticed.
E2SCRUB_TIMER := e2scrub_all.timer

.PHONY: e2scrub-configure
e2scrub-configure: | $(run_as_root)
	@$(run_as_root) systemctl enable --now $(E2SCRUB_TIMER) || { \
		echo "❌ Failed to enable $(E2SCRUB_TIMER)"; \
		exit 1; \
	}
	@echo "✅ $(E2SCRUB_TIMER) enabled (periodic online ext4 scrub)"

.PHONY: verify-e2scrub
verify-e2scrub: | $(run_as_root)
	@$(run_as_root) systemctl is-enabled --quiet $(E2SCRUB_TIMER) || { \
		echo "❌ $(E2SCRUB_TIMER) not enabled — ext4 filesystems are never checked"; \
		echo "Recovery: make e2scrub-configure"; \
		exit 1; \
	}
	@$(run_as_root) systemctl is-active --quiet $(E2SCRUB_TIMER) || { \
		echo "❌ $(E2SCRUB_TIMER) not active"; \
		echo "Recovery: make e2scrub-configure"; \
		exit 1; \
	}
	@echo "✅ Periodic ext4 scrub scheduled"

.PHONY: update-linux-fleet
update-linux-fleet: update-linux-fleet-pve
	@echo "✅ Linux fleet updated"

.PHONY: upgrade upgrade-plan upgrade-preflight
.NOTPARALLEL: upgrade
upgrade: upgrade-preflight \
	update-linux-fleet \
	netbird-upgrade \
	immich-upgrade \
	open-webui-upgrade \
	librespeed-upgrade \
	jellyfin-upgrade
	@echo "✅ Supported homelab system and service upgrades completed"
	@if [ -f /var/run/reboot-required ]; then \
		echo "⚠️ A reboot is required; it is not performed automatically"; \
	else \
		echo "✅ No reboot is currently required"; \
	fi

upgrade-preflight:
	@set -eu; \
	if [ -n "$$(git -C "$(REPO_ROOT)" status --porcelain)" ]; then \
		echo "❌ Refusing upgrade with uncommitted repository changes; commit or stash them first" >&2; \
		exit 1; \
	fi; \
	echo "✅ Upgrade preflight passed (clean repository)"

upgrade-plan:
	@echo "Upgrade plan (sequential; no automatic reboot):"
	@echo "  1. update-linux-fleet: CTs 224/225/226/227, VM 106, then the PVE host"
	@echo "  2. netbird-upgrade"
	@echo "  3. immich-upgrade"
	@echo "  4. open-webui-upgrade"
	@echo "  5. librespeed-upgrade"
	@echo "  6. jellyfin-upgrade"
	@echo "Repository sync stays separate: make repo-update (clean main branch only)."
	@echo "Registry image has no aggregate force-pull target yet; pinned dependencies and developer tools remain separate."
