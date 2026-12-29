# mk/86_kopia.mk — Included by top-level Makefile
# Off-site backups: Kopia (pve) joins the EXISTING repository at
# jottacloud:KOPIA01 (same repo as the PC client) via rclone + the
# Jottacloud personal login token.

KOPIA_SNAPSHOT_DIR := /tank/backups
KOPIA_UNIT         := $(REPO_ROOT)/config/systemd/homelab-kopia-snapshot.service
KOPIA_TIMER        := $(REPO_ROOT)/config/systemd/homelab-kopia-snapshot.timer
# NOTE: no jottacloud_login_token — auth flows through root's interactive
# rclone config (kopia-repo-init embeds it); the script never uses it.
KOPIA_REQUIRED_SECRETS := kopia_repo_password
# secrets.enc.yaml editing hint: leave kopia_repo_password UNQUOTED.
# The value contains backslashes/apostrophes — double-quoted YAML treats \
# as an escape (parse error), single-quoted requires '' doubling. A bare
# scalar passes through literally, which is exactly what yq/KOPIA_PASSWORD
# expects.

###############################################################################
# Install (packages)
###############################################################################
# Debian's rclone is ancient (1.60) and rejects modern Jottacloud configs;
# use the official static binary instead.
RCLONE_VERSION := v1.76.1
RCLONE_BIN     := /usr/local/bin/rclone

.PHONY: kopia-install
kopia-install: | $(run_as_root)
	@if ! command -v kopia >/dev/null 2>&1; then \
		$(VLOG) "📦 Installing Kopia apt repository + package..."; \
		$(run_as_root) install -d -m 0755 /etc/apt/keyrings; \
		curl -fsSL https://packages.kopia.io/key.gpg \
			| $(run_as_root) tee /etc/apt/keyrings/kopia.gpg >/dev/null; \
		echo "deb [signed-by=/etc/apt/keyrings/kopia.gpg] http://packages.kopia.io/apt/ stable main" \
			| $(run_as_root) tee /etc/apt/sources.list.d/kopia.list >/dev/null; \
		$(run_as_root) apt-get update -qq; \
		$(run_as_root) apt-get install -y -qq kopia; \
	else \
		$(VLOG) "🟢 kopia already installed: $$(kopia --version 2>/dev/null | head -1)"; \
	fi
	@if ! [ -x "$(RCLONE_BIN)" ] || ! "$(RCLONE_BIN)" version 2>/dev/null | grep -q "$(RCLONE_VERSION)"; then \
		$(VLOG) "📦 Installing rclone $(RCLONE_VERSION) to $(RCLONE_BIN)..."; \
		curl -fsSL "https://downloads.rclone.org/$(RCLONE_VERSION)/rclone-$(RCLONE_VERSION)-linux-amd64.zip" -o /tmp/rclone.zip; \
		$(run_as_root) unzip -o -q /tmp/rclone.zip -d /tmp/rclone-unzip; \
		$(run_as_root) install -m 0755 "/tmp/rclone-unzip/rclone-$(RCLONE_VERSION)-linux-amd64/rclone" "$(RCLONE_BIN)"; \
		rm -rf /tmp/rclone.zip /tmp/rclone-unzip; \
	else \
		$(VLOG) "🟢 rclone already installed: $$($(RCLONE_BIN) version 2>/dev/null | head -1 | awk '{print $$2}')"; \
	fi
	@echo "✅ kopia ($$(kopia --version 2>/dev/null | awk '{print $$2}' | head -1)) + rclone ($$($(RCLONE_BIN) version 2>/dev/null | head -1 | awk '{print $$2}')) ready"

###############################################################################
# Secret preflight
###############################################################################
.PHONY: kopia-secret-check
kopia-secret-check:
	@$(call WITH_SECRETS, \
		for var in $(KOPIA_REQUIRED_SECRETS); do \
			val=$$(printf '%s' "$${!var:-}"); \
			case "$$val" in ""|null) \
				echo "❌ Missing SOPS key: $$var"; \
				echo "   Add with: make secrets-edit  (key: $$var)"; \
				exit 1; \
			esac; \
		done; \
		echo "✅ Kopia secrets present ($(KOPIA_REQUIRED_SECRETS))"; \
	)

###############################################################################
# One-time repository init (idempotent — refuses if already connected)
###############################################################################
.PHONY: kopia-repo-init
kopia-repo-init: kopia-install kopia-secret-check | $(run_as_root)
	@$(call WITH_SECRETS, \
		if $(run_as_root) kopia repository status >/dev/null 2>&1; then \
			$(VLOG) "🟢 Kopia repository already connected"; \
			exit 0; \
		fi; \
		echo "🔗 Connecting Kopia repository at jottacloud:KOPIA01..."; \
		KOPIA_BIN=$$(command -v kopia || echo /usr/local/bin/kopia); \
		$(run_as_root) "$$KOPIA_BIN" --help >/dev/null 2>&1 || \
			KOPIA_BIN=/usr/bin/kopia; \
		tmp=$$(mktemp); \
		rconf=$$(mktemp); \
		trap 'rm -f "$$tmp" "$$rconf" "$$pwfile"' EXIT; \
		pwfile=$$(mktemp); \
		printf '%s' "$$kopia_repo_password" > "$$pwfile"; \
		chmod 0600 "$$pwfile"; \
		$(VLOG) "🔑 Using root's rclone config (rclone config / validate with: rclone lsd jottacloud:KOPIA01)..."; \
		rconf=$$(mktemp); \
		if [ ! -f /root/.config/rclone/rclone.conf ]; then \
			echo "❌ /root/.config/rclone/rclone.conf not found."; \
			echo "   Create it once with: sudo rclone config  (remote name: jottacloud)"; \
			echo "   then verify: sudo rclone lsd jottacloud:KOPIA01"; \
			exit 1; \
		fi; \
		cp /root/.config/rclone/rclone.conf "$$rconf"; \
		chmod 0600 "$$rconf"; \
		$(run_as_root) env KOPIA_PASSWORD="$$kopia_repo_password" \
			"$$KOPIA_BIN" repository connect rclone \
			--remote-path "jottacloud:KOPIA01" \
			--embed-rclone-config "$$rconf" \
			--rclone-exe "$(RCLONE_BIN)" \
			--override-username pve \
			--config-file /root/.config/kopia/repository.config; \
		rm -f "$$pwfile"; \
		$(VLOG) "🔧 Setting default policy..."; \
		$(run_as_root) env KOPIA_PASSWORD="$$kopia_repo_password" \
			"$$KOPIA_BIN" --config-file /root/.config/kopia/repository.config \
			policy set $(KOPIA_SNAPSHOT_DIR) \
			--keep-daily 14 --keep-weekly 8 --keep-monthly 6 \
			--compression none; \
		echo "✅ Kopia repository connected and policy set"; \
	)

###############################################################################
# Snapshot (fresh netbird-backup + kopia upload)
#
# CONTRACT (Recursive Make is strictly forbidden): the NetBird backup is a
# make-level prerequisite of this target, not a shell-out from the script.
# Both targets already run via $(run_as_root) (order-only) and forward
# SOPS_AGE_KEY_FILE to the netbird-backup.sh script, so kopia-snapshot's
# recipe only needs HOMELAB_ROOT.
###############################################################################
.PHONY: kopia-snapshot
kopia-snapshot: netbird-backup $(INSTALL_PATH)/kopia-snapshot.sh
	@$(run_as_root) env \
		HOMELAB_ROOT="$(REPO_ROOT)" \
		SOPS_AGE_KEY_FILE="$(SOPS_AGE_KEY_FILE)" \
		$(INSTALL_PATH)/kopia-snapshot.sh

###############################################################################
# Snapshot in background (non-blocking trigger of the systemd unit)
# Initial full snapshots upload tens of GB and take hours; the nightly
# timer already runs detached, this target gives the same behavior for
# manual runs instead of blocking a shell. Follow with:
#   journalctl -u homelab-kopia-snapshot.service -f
###############################################################################
.PHONY: kopia-snapshot-bg
kopia-snapshot-bg: kopia-install-units | $(run_as_root)
	@$(run_as_root) systemctl start --no-block homelab-kopia-snapshot.service
	@$(VLOG) "🚀 Snapshot dispatched in background — follow with:"
	@echo "   journalctl -u homelab-kopia-snapshot.service -f"

###############################################################################
# Units
###############################################################################
.PHONY: kopia-install-units
kopia-install-units: install-systemd | $(run_as_root)
	@$(run_as_root) install -m 0644 -o root -g root \
		"$(KOPIA_UNIT)" "$(KOPIA_TIMER)" /etc/systemd/system/
	@$(run_as_root) systemctl daemon-reload
	@$(run_as_root) systemctl enable --now homelab-kopia-snapshot.timer
	@echo "✅ homelab-kopia-snapshot.timer enabled"

.PHONY: kopia-status
kopia-status: | $(run_as_root)
	@$(run_as_root) systemctl list-timers homelab-kopia-snapshot.timer --no-pager || true
	@if [ -f /root/.config/kopia/repository.config ]; then \
		KOPIA_BIN=$$(command -v kopia || echo /usr/local/bin/kopia); \
		$(run_as_root) "$$KOPIA_BIN" --config-file /root/.config/kopia/repository.config \
			repository status >/dev/null 2>&1 \
		&& echo "✅ Repository connected" \
		|| echo "⚠️ Repository config exists but status check failed — run: sudo make kopia-repo-init"; \
		$(VLOG) "ℹ️ For snapshot list: sudo kopia --config-file /root/.config/kopia/repository.config snapshot list (provide password when prompted)"; \
	else \
		$(VLOG) "ℹ️ Repository not connected yet — run: make kopia-repo-init"; \
	fi
