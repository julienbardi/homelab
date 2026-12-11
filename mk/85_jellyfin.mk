# mk/85_jellyfin.mk
###############################################################################
# Jellyfin
###############################################################################

export JELLYFIN_CT := 224
export JELLYFIN_TEMPLATE := debian-13-standard_13.6-1_amd64.tar.zst
export JELLYFIN_TEMPLATE_DIR := /tank/templates/template/cache

export JELLYFIN_HOSTNAME := jellyfin

export JELLYFIN_IPV4 := 10.89.12.24/24
export JELLYFIN_GATEWAY4 := 10.89.12.1

export JELLYFIN_IPV6 := fd89:7a3b:42c0::24/64
export JELLYFIN_GATEWAY6 := fd89:7a3b:42c0::1

export JELLYFIN_CORES := 4
export JELLYFIN_MEMORY_MB := 8192
export JELLYFIN_SWAP_MB := 8192

export JELLYFIN_STORAGE := vmdata
export JELLYFIN_ONBOOT := 1

export JELLYFIN_MP_MOVIES := /tank/share/Backup/Movies
export JELLYFIN_MP_JAM := /tank/share/Backup/JAM
export JELLYFIN_MP_MP3S := /tank/share/Backup/MP3s
export JELLYFIN_MP_STATE := /tank/jellyfin

export JELLYFIN_MP0 := $(JELLYFIN_MP_MOVIES),mp=/media/Movies,ro=1
export JELLYFIN_MP1 := $(JELLYFIN_MP_JAM),mp=/media/JAM,ro=1
export JELLYFIN_MP2 := $(JELLYFIN_MP_MP3S),mp=/media/MP3s,ro=1
export JELLYFIN_MP3 := $(JELLYFIN_MP_STATE),mp=/srv/jellyfin

# Used by future GPU passthrough implementation.
export JELLYFIN_RENDER_DEVICE := /dev/dri/renderD128
export JELLYFIN_DRI_DIR := /dev/dri

export JELLYFIN_ROOTFS_GB := 32
export JELLYFIN_UNPRIVILEGED := 1
export JELLYFIN_FEATURES := nesting=1,keyctl=1
export JELLYFIN_TAGS := media,jellyfin

export JELLYFIN_ADMIN_GROUP := admins

.PHONY: jellyfin-bootstrap
jellyfin-bootstrap: jellyfin-verify

.PHONY: jellyfin-ct-create
jellyfin-ct-create: jellyfin-template-verify jellyfin-storage-create
	@[ "$(VERBOSE)" -lt "1" ] || echo "📦 Creating Jellyfin CT $(JELLYFIN_CT)..."
	@if $(run_as_root) pct config $(JELLYFIN_CT) >/dev/null 2>&1; then \
		[ "$(VERBOSE)" -lt "1" ] || \
			echo "ℹ️ CT $(JELLYFIN_CT) already exists"; \
	else \
		$(run_as_root) pct create $(JELLYFIN_CT) \
			$(JELLYFIN_TEMPLATE_DIR)/$(JELLYFIN_TEMPLATE) \
			--hostname $(JELLYFIN_HOSTNAME) \
			--ostype debian \
			--unprivileged $(JELLYFIN_UNPRIVILEGED) \
			--features $(JELLYFIN_FEATURES) \
			--cores $(JELLYFIN_CORES) \
			--memory $(JELLYFIN_MEMORY_MB) \
			--swap $(JELLYFIN_SWAP_MB) \
			--rootfs $(JELLYFIN_STORAGE):$(JELLYFIN_ROOTFS_GB) \
			--onboot $(JELLYFIN_ONBOOT) \
			--tags $(JELLYFIN_TAGS) \
			--net0 name=eth0,bridge=vmbr0,ip=$(JELLYFIN_IPV4),gw=$(JELLYFIN_GATEWAY4),ip6=$(JELLYFIN_IPV6),gw6=$(JELLYFIN_GATEWAY6); \
		echo "✅ CT $(JELLYFIN_CT) created"; \
	fi
	@[ "$(VERBOSE)" -lt "1" ] || echo "✅ CT $(JELLYFIN_CT) ready"

.PHONY: jellyfin-storage-create
jellyfin-storage-create:
	@[ "$(VERBOSE)" -lt "1" ] || echo "📁 Creating Jellyfin storage..."
	@$(run_as_root) sh -eu -c '\
	install -d \
		"$(JELLYFIN_MP_STATE)" \
		"$(JELLYFIN_MP_STATE)/config" \
		"$(JELLYFIN_MP_STATE)/cache" \
		"$(JELLYFIN_MP_STATE)/metadata"; \
	chmod 0777 \
		"$(JELLYFIN_MP_STATE)" \
		"$(JELLYFIN_MP_STATE)/config" \
		"$(JELLYFIN_MP_STATE)/cache" \
		"$(JELLYFIN_MP_STATE)/metadata"'
	@[ "$(VERBOSE)" -lt "1" ] || echo "✅ Jellyfin storage ready"

.PHONY: jellyfin-ct-configure
jellyfin-ct-configure: jellyfin-mounts-configure
	@[ "$(VERBOSE)" -lt "1" ] || echo "⚙️ Configuring Jellyfin CT..."
	@$(run_as_root) pct config $(JELLYFIN_CT) >/dev/null 2>&1 || { \
	echo "❌ CT $(JELLYFIN_CT) does not exist"; \
	echo "💡 Fix: make jellyfin-ct-create"; \
	exit 1; \
	}
	@$(run_as_root) pct start $(JELLYFIN_CT) >/dev/null 2>&1 || true
	@$(run_as_root) pct exec $(JELLYFIN_CT) -- which sudo >/dev/null 2>&1 || { \
	$(run_as_root) pct exec $(JELLYFIN_CT) -- apt-get update; \
	$(run_as_root) pct exec $(JELLYFIN_CT) -- apt-get install -y sudo locales; \
	}
	@admins_members="$$(getent group $(JELLYFIN_ADMIN_GROUP) | cut -d: -f4 | tr ',' ' ')"; \
	test -n "$$admins_members" || { \
	echo "❌ Group $(JELLYFIN_ADMIN_GROUP) has no members"; \
	echo "💡 Fix: add at least one operator to $(JELLYFIN_ADMIN_GROUP)"; \
	exit 1; \
	}; \
	$(run_as_root) pct exec $(JELLYFIN_CT) -- sh -eu -c '\
	getent group $(JELLYFIN_ADMIN_GROUP) >/dev/null || \
	groupadd $(JELLYFIN_ADMIN_GROUP); \
	for user in '"$$admins_members"'; do \
		id "$$user" >/dev/null 2>&1 || \
		useradd -m -s /bin/bash -G $(JELLYFIN_ADMIN_GROUP) "$$user"; \
	done'
	@$(run_as_root) pct exec $(JELLYFIN_CT) -- sh -eu -c '\
	if ! locale -a | grep -qi "^en_US\.utf8$$"; then \
		grep -q "^en_US.UTF-8 UTF-8$$" /etc/locale.gen || \
		echo "en_US.UTF-8 UTF-8" >> /etc/locale.gen; \
		locale-gen; \
		update-locale LANG=en_US.UTF-8; \
	fi'
	@for user in $$(getent group $(JELLYFIN_ADMIN_GROUP) | cut -d: -f4 | tr ',' ' '); do \
	pubkey="/home/$$user/.ssh/id_ed25519.pub"; \
	if [ -f "$$pubkey" ]; then \
		cat "$$pubkey" | \
		$(run_as_root) pct exec $(JELLYFIN_CT) -- sh -eu -c '\
		user="$$1"; \
		install -d -o "$$user" -g "$$user" "/home/$$user/.ssh"; \
		tee "/home/$$user/.ssh/authorized_keys" >/dev/null; \
		chown "$$user:$$user" "/home/$$user/.ssh/authorized_keys"; \
		chmod 700 "/home/$$user/.ssh"; \
		chmod 600 "/home/$$user/.ssh/authorized_keys"' sh "$$user"; \
		[ "$(VERBOSE)" -lt "1" ] || \
		echo "✅ SSH key installed for $$user"; \
	else \
		[ "$(VERBOSE)" -lt "1" ] || \
		echo "ℹ️ No SSH public key found for $$user"; \
	fi; \
	done
	@printf '%%%s ALL=(ALL) NOPASSWD:ALL\n' "$(JELLYFIN_ADMIN_GROUP)" | \
	$(run_as_root) pct exec $(JELLYFIN_CT) -- sh -eu -c '\
	tee /etc/sudoers.d/$(JELLYFIN_ADMIN_GROUP) >/dev/null; \
	chmod 440 /etc/sudoers.d/$(JELLYFIN_ADMIN_GROUP)'
	@[ "$(VERBOSE)" -lt "1" ] || echo "✅ Jellyfin CT configured"

.PHONY: jellyfin-ct-verify
jellyfin-ct-verify:
	@echo "🔍 Verifying Jellyfin CT..."
	@$(run_as_root) pct config $(JELLYFIN_CT) >/dev/null 2>&1 || { \
		echo "❌ CT $(JELLYFIN_CT) does not exist"; \
		echo "💡 Fix: make jellyfin-ct-create"; \
		exit 1; \
	}
	@echo "✅ CT $(JELLYFIN_CT) exists"

.PHONY: jellyfin-deploy
jellyfin-deploy:
	@echo "❌ Jellyfin deployment not implemented yet" >&2
	@exit 1

.PHONY: jellyfin-status
jellyfin-status:
	@echo "📺 Jellyfin status"
	@$(run_as_root) pct config $(JELLYFIN_CT) >/dev/null 2>&1 || { \
		echo "❌ CT $(JELLYFIN_CT) does not exist"; \
		exit 1; \
	}
	@$(run_as_root) pct status $(JELLYFIN_CT)

.PHONY: jellyfin-logs
jellyfin-logs:
	@echo "🚧 Jellyfin container logs not implemented yet"; \
	exit 1;

.PHONY: jellyfin-follow
jellyfin-follow:
	@echo "🚧 Jellyfin log follow not implemented yet"; \
	exit 1;

.PHONY: jellyfin-gpu-verify
jellyfin-gpu-verify:
	@echo "❌ Jellyfin GPU verification not implemented yet" >&2
	@exit 1

.PHONY: jellyfin-verify
jellyfin-verify: jellyfin-ct-configure
	@[ "$(VERBOSE)" -lt "1" ] || \
		echo "🔍 Verifying Jellyfin deployment..."
	@for d in \
		"$(JELLYFIN_MP_MOVIES)" \
		"$(JELLYFIN_MP_JAM)" \
		"$(JELLYFIN_MP_MP3S)" \
		"$(JELLYFIN_MP_STATE)"; do \
		test -d "$$d" || { \
			echo "❌ Missing $$d"; \
			exit 1; \
		}; \
	done
	@cfg="$$($(run_as_root) pct config $(JELLYFIN_CT))"; \
	echo "$$cfg" | grep -Fqx "mp0: $(JELLYFIN_MP0)" || { \
		echo "❌ mp0 mismatch"; \
		exit 1; \
	}; \
	echo "$$cfg" | grep -Fqx "mp1: $(JELLYFIN_MP1)" || { \
		echo "❌ mp1 mismatch"; \
		exit 1; \
	}; \
	echo "$$cfg" | grep -Fqx "mp2: $(JELLYFIN_MP2)" || { \
		echo "❌ mp2 mismatch"; \
		exit 1; \
	}; \
	echo "$$cfg" | grep -Fqx "mp3: $(JELLYFIN_MP3)" || { \
		echo "❌ mp3 mismatch"; \
		exit 1; \
	}
	@$(run_as_root) pct status $(JELLYFIN_CT) | grep -q '^status: running$$' || { \
		echo "❌ CT $(JELLYFIN_CT) is not running"; \
		exit 1; \
	}
	@verbose="$${VERBOSE:-0}"; \
	$(run_as_root) pct exec $(JELLYFIN_CT) -- sh -eu -c '\
		v="$${1:-0}"; \
		check_read() { \
			path="$$1"; \
			label="$$2"; \
			test -d "$$path" || { \
				echo "❌ $$label missing"; \
				exit 1; \
			}; \
			ls "$$path" >/dev/null 2>&1 || { \
				echo "❌ $$label unreadable"; \
				exit 1; \
			}; \
			[ "$$v" -lt 1 ] || echo "✅ $$label readable"; \
		}; \
		check_read /media/Movies "Movies"; \
		check_read /media/JAM "JAM"; \
		check_read /media/MP3s "MP3s"; \
		probe="$$(mktemp /srv/jellyfin/.verify.XXXXXX)"; \
		rm -f "$$probe" || { \
			echo "❌ State not writable"; \
			exit 1; \
		}; \
		[ "$$v" -lt 1 ] || echo "✅ State writable"' sh "$$verbose"
	@[ "$(VERBOSE)" -lt "1" ] || \
		echo "✅ Jellyfin verification complete"

.PHONY: jellyfin-template-verify
jellyfin-template-verify:
	@test -f "$(JELLYFIN_TEMPLATE_DIR)/$(JELLYFIN_TEMPLATE)" || { \
		echo "❌ Missing template $(JELLYFIN_TEMPLATE)"; \
		exit 1; \
	}
	@[ "$(VERBOSE)" -lt "1" ] || echo "✅ Template available"

.PHONY: jellyfin-mounts-configure
jellyfin-mounts-configure: jellyfin-ct-create
	@[ "$(VERBOSE)" -lt "1" ] || echo "📎 Configuring Jellyfin mounts..."
	@cfg="$$($(run_as_root) pct config $(JELLYFIN_CT))"; \
	echo "$$cfg" | grep -Fqx "mp0: $(JELLYFIN_MP0)" || \
		$(run_as_root) pct set $(JELLYFIN_CT) -mp0 "$(JELLYFIN_MP0)"; \
	echo "$$cfg" | grep -Fqx "mp1: $(JELLYFIN_MP1)" || \
		$(run_as_root) pct set $(JELLYFIN_CT) -mp1 "$(JELLYFIN_MP1)"; \
	echo "$$cfg" | grep -Fqx "mp2: $(JELLYFIN_MP2)" || \
		$(run_as_root) pct set $(JELLYFIN_CT) -mp2 "$(JELLYFIN_MP2)"; \
	echo "$$cfg" | grep -Fqx "mp3: $(JELLYFIN_MP3)" || \
		$(run_as_root) pct set $(JELLYFIN_CT) -mp3 "$(JELLYFIN_MP3)"
	@[ "$(VERBOSE)" -lt "1" ] || echo "✅ Jellyfin mounts configured"