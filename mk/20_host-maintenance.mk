###############################################################################
# Host maintenance
###############################################################################

.PHONY: update-os

define update_ct
	@was_running=1; \
	if ! $(run_as_root) pct status $(1) | grep -q '^status: running$$'; then \
		was_running=0; \
		echo "▶️ Starting CT $(1) ($(2))"; \
		$(run_as_root) pct start $(1); \
		sleep 5; \
	fi; \
	echo "🚀 Updating CT $(1) ($(2))"; \
	$(run_as_root) pct exec $(1) -- apt update; \
	$(run_as_root) pct exec $(1) -- env DEBIAN_FRONTEND=noninteractive apt full-upgrade -y; \
	$(run_as_root) pct exec $(1) -- apt autoremove -y; \
	$(run_as_root) pct exec $(1) -- apt clean; \
	if [ "$$was_running" = 0 ]; then \
		echo "⏹️ Restoring stopped state for CT $(1)"; \
		$(run_as_root) pct shutdown $(1); \
	fi
endef

update-os:
	@echo "🚀 Updating OS packages"
	@$(run_as_root) apt update
	@$(run_as_root) env DEBIAN_FRONTEND=noninteractive apt full-upgrade -y
	@$(run_as_root) apt autoremove -y
	@$(run_as_root) apt clean
	@if [ -f /var/run/reboot-required ]; then \
		echo "⚠️ Reboot required"; \
		echo "   Run: sudo reboot"; \
	else \
		echo "✅ No reboot required"; \
	fi

.PHONY: update-ct220
update-ct220:
	$(call update_ct,220,netbird-exit)

.PHONY: update-ct225
update-ct225:
	$(call update_ct,225,immich)

.PHONY: update-vm106

update-vm106:
	@echo "🚀 Updating VM 106 (debian)"
	@ssh debian '\
		sudo apt update && \
		sudo DEBIAN_FRONTEND=noninteractive apt full-upgrade -y && \
		sudo apt autoremove -y && \
		sudo apt clean'

.PHONY: update-linux-fleet
update-linux-fleet: \
	update-os \
	update-ct220 \
	update-ct225 \
	update-vm106
	@echo "✅ Linux fleet updated"