###############################################################################
# Host maintenance
###############################################################################

.PHONY: update-os

define update_ct
	@was_running=1; \
	if ! $(run_as_root) pct status $(1) | grep -q '^status: running$$'; then \
		was_running=0; \
		[ "$${VERBOSE:-0}" -ge 1 ] && echo "▶️ Starting CT $(1) ($(2))"; \
		$(run_as_root) pct start $(1); \
		sleep 5; \
	fi; \
	echo "🚀 Updating CT $(1) ($(2))"; \
	$(run_as_root) pct exec $(1) -- sh -eu -c '\
		export DEBIAN_FRONTEND=noninteractive; \
		apt-get update; \
		apt-get -y full-upgrade; \
		apt-get -y autoremove; \
		apt-get clean'; \
	if [ "$$was_running" = 0 ]; then \
		[ "$${VERBOSE:-0}" -ge 1 ] && echo "⏹️ Restoring stopped state for CT $(1)"; \
		$(run_as_root) pct shutdown $(1); \
	fi
endef

update-os:
	@echo "🚀 Updating OS packages"
	@$(run_as_root) sh -eu -c '\
		export DEBIAN_FRONTEND=noninteractive; \
		apt-get update; \
		apt-get -y full-upgrade; \
		apt-get -y autoremove; \
		apt-get clean; \
		if [ -f /var/run/reboot-required ]; then \
			echo "⚠️ Reboot required"; \
			echo "  Run: sudo reboot"; \
		else \
			echo "✅ No reboot required"; \
		fi'

.PHONY: update-ct220
update-ct220:
	$(call update_ct,220,netbird-exit)

.PHONY: update-ct225
update-ct225:
	$(call update_ct,225,immich)

.PHONY: update-vm106

update-vm106:
	@echo "🚀 Updating VM 106 (debian)"
	@ssh debian "\
		sudo sh -eu -c '\
			export DEBIAN_FRONTEND=noninteractive; \
			apt-get update; \
			apt-get -y full-upgrade; \
			apt-get -y autoremove; \
			apt-get clean; \
			if [ -f /var/run/reboot-required ]; then \
				echo \"⚠️ Reboot required\"; \
			else \
				echo \"✅ No reboot required\"; \
			fi'"

.PHONY: update-linux-fleet
update-linux-fleet: \
	update-os \
	update-ct220 \
	update-ct225 \
	update-vm106
	@echo "✅ Linux fleet updated"