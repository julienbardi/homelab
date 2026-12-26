# mk/40_iscsi-game-drive.mk
# ------------------------------------------------------------
# Proxmox iSCSI game drive management
#
# CONTRACT:
# - Privileged commands use $(run_as_root).
# - Deployment uses the installed script.
# - Verification must not mutate storage.
# - Removal is destructive and must be explicit.
# ------------------------------------------------------------

.PHONY: iscsi-game-drive iscsi-remove iscsi-status iscsi-check

iscsi-game-drive: install-all
	@$(run_as_root) $(INSTALL_PATH)/deploy_iscsi.sh

iscsi-check: $(INSTALL_PATH)/deploy_iscsi.sh | $(run_as_root)
	@$(run_as_root) $(INSTALL_PATH)/deploy_iscsi.sh --check

iscsi-remove: | $(run_as_root)
	@test "$(CONFIRM)" = "DESTROY-GAME-LUN" || { \
		echo "❌ Destructive operation refused."; \
		echo "Usage: make iscsi-remove CONFIRM=DESTROY-GAME-LUN"; \
		exit 1; \
	}
	@$(run_as_root) sh -eu -c '\
		echo "⚠️ Removing iSCSI game drive..."; \
		targetcli /iscsi delete iqn.2026-09.ch.bardi:pve.game; \
		targetcli /backstores/block delete gamebackend; \
		zfs destroy tank/game-lun; \
		targetcli saveconfig; \
		echo "✅ iSCSI game drive removed."; \
	'

iscsi-status: | $(run_as_root)
	@$(run_as_root) sh -c '\
		echo "=== iSCSI Game Drive Status ==="; \
		echo "ZFS Zvol:"; \
		zfs list tank/game-lun || echo " -> Not found"; \
		echo ""; \
		echo "Targetcli Backstores:"; \
		targetcli /backstores/block ls || echo " -> Not found"; \
		echo ""; \
		echo "Targetcli iSCSI Tree:"; \
		targetcli /iscsi ls || echo " -> Not found"; \
	'
