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
# No static gw6: the router's LAN GUA follows the ISP-delegated prefix
# (dhcp6c-state sets ${ipv6_prefix}::1 on br0); use RA instead.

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

export JELLYFIN_CONTAINER := jellyfin
# Pinned image tag (bare version, e.g. 12.4). Bump via
# `make deps-update DEP=jellyfin`, deploy via `make jellyfin-upgrade`.
export JELLYFIN_VERSION := 12.4
export JELLYFIN_IMAGE := jellyfin/jellyfin:$(JELLYFIN_VERSION)

export JELLYFIN_COMPOSE_DIR := /srv/jellyfin
export JELLYFIN_COMPOSE_FILE := $(JELLYFIN_COMPOSE_DIR)/docker-compose.yml
export JELLYFIN_CONFIG_DIR := /srv/jellyfin/config
export JELLYFIN_CACHE_DIR := /srv/jellyfin/cache

export JELLYFIN_HTTP_PORT := 8096
# Jellyfin's web server can take ~30s to start accepting connections after
# container start; service-verify retries against this URL before failing.
export JELLYFIN_PROBE_URL := http://$(JELLYFIN_IPV4:%/24=%):$(JELLYFIN_HTTP_PORT)

export JELLYFIN_DIR := jellyfin

export JELLYFIN_COMPOSE_TEMPLATE := $(JELLYFIN_DIR)/docker-compose.yml.in

export JELLYFIN_COMPOSE_SHADOW := $(STAMP_DIR_USER)/jellyfin_compose.shadow
export JELLYFIN_DAEMON_JSON_SHADOW := $(STAMP_DIR_USER)/jellyfin_daemon_json.shadow

# Boot guard: docker restart=unless-stopped can start the container before
# the ULA address is assigned, failing the published ULA port bind (exit
# 128). The guard waits for the ULA on eth0, then starts via compose.
export JELLYFIN_GUARD_TEMPLATE := $(REPO_ROOT)/scripts/ct-docker-ula-guard.sh.in
export JELLYFIN_GUARD_UNIT := $(REPO_ROOT)/config/systemd/ct-docker-ula-guard.service
export JELLYFIN_GUARD_SHADOW := $(STAMP_DIR_USER)/jellyfin_ula_guard.shadow

export JELLYFIN_VIDEO_GID := 44
export JELLYFIN_RENDER_GID := 993

export JELLYFIN_LXC_CONF := /etc/pve/lxc/$(JELLYFIN_CT).conf

.PHONY: jellyfin-bootstrap
jellyfin-bootstrap: jellyfin-verify

.PHONY: jellyfin-ct-create
jellyfin-ct-create: jellyfin-template-verify jellyfin-storage-create | $(run_as_root)
	@$(VLOG) "📦 Creating Jellyfin CT $(JELLYFIN_CT)..."
	@if $(run_as_root) pct config $(JELLYFIN_CT) >/dev/null 2>&1; then \
		$(VLOG) "ℹ️ CT $(JELLYFIN_CT) already exists"; \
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
			--net0 name=eth0,bridge=vmbr0,ip=$(JELLYFIN_IPV4),gw=$(JELLYFIN_GATEWAY4),ip6=$(JELLYFIN_IPV6); \
		echo "✅ CT $(JELLYFIN_CT) created"; \
	fi
	@$(VLOG) "✅ CT $(JELLYFIN_CT) ready"

.PHONY: jellyfin-storage-create
jellyfin-storage-create: | $(run_as_root)
	@$(VLOG) "📁 Creating Jellyfin storage..."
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
	@$(VLOG) "✅ Jellyfin storage ready"

.PHONY: jellyfin-ct-configure
jellyfin-ct-configure: jellyfin-mounts-configure
	@$(VLOG) "⚙️ Configuring Jellyfin CT..."
	@$(run_as_root) pct config $(JELLYFIN_CT) >/dev/null 2>&1 || { \
	echo "❌ CT $(JELLYFIN_CT) does not exist"; \
	$(VLOG) "💡 Fix: make jellyfin-ct-create"; \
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
	$(VLOG) "💡 Fix: add at least one operator to $(JELLYFIN_ADMIN_GROUP)"; \
	exit 1; \
	}; \
	$(run_as_root) pct exec $(JELLYFIN_CT) -- sh -eu -c '\
	getent group $(JELLYFIN_ADMIN_GROUP) >/dev/null || \
	groupadd $(JELLYFIN_ADMIN_GROUP); \
	for user in '"$$admins_members"'; do \
		id "$$user" >/dev/null 2>&1 || \
		useradd -N -m -s /bin/bash -G $(JELLYFIN_ADMIN_GROUP) "$$user" < /dev/null; \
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
		echo "✅ SSH key installed for $$user"; \
	else \
		$(VLOG) "ℹ️ No SSH public key found for $$user"; \
	fi; \
	done
	@printf '%%%s ALL=(ALL) NOPASSWD:ALL\n' "$(JELLYFIN_ADMIN_GROUP)" | \
	$(run_as_root) pct exec $(JELLYFIN_CT) -- sh -eu -c '\
	tee /etc/sudoers.d/$(JELLYFIN_ADMIN_GROUP) >/dev/null; \
	chmod 440 /etc/sudoers.d/$(JELLYFIN_ADMIN_GROUP)'
	@$(VLOG) "✅ Jellyfin CT configured"

.PHONY: jellyfin-ct-verify
jellyfin-ct-verify: | $(run_as_root)
	@$(VLOG) "🔍 Verifying Jellyfin CT..."
	@$(run_as_root) pct config $(JELLYFIN_CT) >/dev/null 2>&1 || { \
		echo "❌ CT $(JELLYFIN_CT) does not exist"; \
		$(VLOG) "💡 Fix: make jellyfin-ct-create"; \
		exit 1; \
	}
	@$(VLOG) "✅ CT $(JELLYFIN_CT) exists"

.PHONY: jellyfin-deploy
jellyfin-deploy: jellyfin-gpu-host-configure jellyfin-service-verify jellyfin-gpu-verify jellyfin-gpu-qsv-verify jellyfin-transcode-verify
	@$(VLOG) "✅ Jellyfin deployed (service + GPU/QSV)"

.PHONY: jellyfin-status
jellyfin-status: | $(run_as_root)
	@$(VLOG) "📺 Jellyfin status"
	@$(run_as_root) pct config $(JELLYFIN_CT) >/dev/null 2>&1 || { \
		echo "❌ CT $(JELLYFIN_CT) does not exist"; \
		exit 1; \
	}
	@$(run_as_root) pct status $(JELLYFIN_CT)

.PHONY: jellyfin-logs
jellyfin-logs: jellyfin-ct-verify | $(run_as_root)
	@$(run_as_root) pct exec $(JELLYFIN_CT) -- \
		docker logs --tail 200 $(JELLYFIN_CONTAINER)

.PHONY: jellyfin-follow
jellyfin-follow: jellyfin-ct-verify | $(run_as_root)
	@$(run_as_root) pct exec $(JELLYFIN_CT) -- \
		docker logs -f --tail 100 $(JELLYFIN_CONTAINER)

# Host-side existence check runs as root: /tank/share/Backup subdirs are
# root-only by design (mk/44_samba.mk, config/smb.conf); the CT-side
# check_read below verifies readability for the CT UID via ACLs.
.PHONY: jellyfin-verify
jellyfin-verify: jellyfin-ct-configure | $(run_as_root)
	@$(VLOG) "🔍 Verifying Jellyfin deployment..."
	@for d in \
		"$(JELLYFIN_MP_MOVIES)" \
		"$(JELLYFIN_MP_JAM)" \
		"$(JELLYFIN_MP_MP3S)" \
		"$(JELLYFIN_MP_STATE)"; do \
		$(run_as_root) test -d "$$d" || { \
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
	@$(VLOG) "✅ Jellyfin verification complete"

.PHONY: jellyfin-template-verify
jellyfin-template-verify:
	@test -f "$(JELLYFIN_TEMPLATE_DIR)/$(JELLYFIN_TEMPLATE)" || { \
		echo "❌ Missing template $(JELLYFIN_TEMPLATE)"; \
		exit 1; \
	}
	@$(VLOG) "✅ Template available"

.PHONY: jellyfin-mounts-configure
jellyfin-mounts-configure: jellyfin-gpu-configure
	@$(VLOG) "📎 Configuring Jellyfin mounts..."
	@cfg="$$($(run_as_root) pct config $(JELLYFIN_CT))"; \
	echo "$$cfg" | grep -Fqx "mp0: $(JELLYFIN_MP0)" || \
		$(run_as_root) pct set $(JELLYFIN_CT) -mp0 "$(JELLYFIN_MP0)"; \
	echo "$$cfg" | grep -Fqx "mp1: $(JELLYFIN_MP1)" || \
		$(run_as_root) pct set $(JELLYFIN_CT) -mp1 "$(JELLYFIN_MP1)"; \
	echo "$$cfg" | grep -Fqx "mp2: $(JELLYFIN_MP2)" || \
		$(run_as_root) pct set $(JELLYFIN_CT) -mp2 "$(JELLYFIN_MP2)"; \
	echo "$$cfg" | grep -Fqx "mp3: $(JELLYFIN_MP3)" || \
		$(run_as_root) pct set $(JELLYFIN_CT) -mp3 "$(JELLYFIN_MP3)"
	@$(VLOG) "✅ Jellyfin mounts configured"

.PHONY: jellyfin-docker-install
jellyfin-docker-install: jellyfin-bootstrap
	@$(VLOG) "🐳 Installing Docker in Jellyfin CT..."
	@$(run_as_root) pct exec $(JELLYFIN_CT) -- sh -eu -c '\
			if ! command -v docker >/dev/null 2>&1; then \
			apt-get update; \
			apt-get install -y docker.io curl; \
			systemctl enable docker; \
			systemctl start docker; \
		fi; \
		if ! command -v curl >/dev/null 2>&1; then \
			apt-get update; \
			apt-get install -y curl; \
		fi'
	@$(VLOG) "✅ Docker available"

# Converge the CT-side /etc/docker/daemon.json so pulls go through the
# LAN pull-through cache (registry.bardi.ch, mk/85_registry.mk) instead
# of Docker Hub directly. The host daemon.json (mk/20_docker.mk) does
# not propagate into the CT. Host-side shadow gates the push, mirroring
# jellyfin-compose-render; the CT daemon is restarted only when the
# file actually changed (a restart drops the running container).
.PHONY: jellyfin-docker-daemon
jellyfin-docker-daemon: jellyfin-docker-install ensure-state-dirs | $(run_as_root)
	@tmp_json="$$(mktemp)"; \
	trap 'rm -f "$$tmp_json"' EXIT; \
	printf '%s\n' \
		'{' \
		'  "dns": ["$(LAN_ROUTER)"],' \
		'  "registry-mirrors": ["https://registry.bardi.ch"]' \
		'}' > "$$tmp_json"; \
	if cmp -s "$$tmp_json" "$(JELLYFIN_DAEMON_JSON_SHADOW)" 2>/dev/null; then \
		$(VLOG) "⏩ Jellyfin CT daemon.json unchanged (fast-path OK)"; \
	else \
		$(VLOG) "🔄 Installing Jellyfin CT daemon.json (registry mirror)"; \
		$(run_as_root) pct push $(JELLYFIN_CT) "$$tmp_json" /etc/docker/daemon.json.new; \
		$(run_as_root) pct exec $(JELLYFIN_CT) -- sh -eu -c '\
			mv /etc/docker/daemon.json.new /etc/docker/daemon.json && \
			chmod 0644 /etc/docker/daemon.json && \
			systemctl restart docker'; \
		cp "$$tmp_json" "$(JELLYFIN_DAEMON_JSON_SHADOW).new"; \
		mv "$(JELLYFIN_DAEMON_JSON_SHADOW).new" "$(JELLYFIN_DAEMON_JSON_SHADOW)"; \
	fi


.PHONY: jellyfin-compose-render
jellyfin-compose-render: jellyfin-docker-daemon ensure-state-dirs
	@$(call require_file,$(JELLYFIN_COMPOSE_TEMPLATE))
	@tmp_compose="$$(mktemp)"; \
	trap 'rm -f "$$tmp_compose"' EXIT; \
	sed -e 's|@JELLYFIN_IMAGE@|$(JELLYFIN_IMAGE)|' \
		"$(JELLYFIN_COMPOSE_TEMPLATE)" > "$$tmp_compose"; \
	changed=0; \
	if ! cmp -s "$$tmp_compose" "$(JELLYFIN_COMPOSE_SHADOW)" 2>/dev/null; then \
			$(VLOG) "🔄 docker-compose.yml changed"; \
		changed=1; \
	fi; \
	if [ $$changed -eq 1 ]; then \
			$(VLOG) "🔄 Jellyfin configuration changed"; \
		$(run_as_root) pct push $(JELLYFIN_CT) \
			"$$tmp_compose" \
			"$(JELLYFIN_COMPOSE_DIR)/.docker-compose.yml.new"; \
		$(run_as_root) pct exec $(JELLYFIN_CT) -- sh -eu -c '\
			cd "$(JELLYFIN_COMPOSE_DIR)" && \
			mv .docker-compose.yml.new docker-compose.yml'; \
		cp "$$tmp_compose" "$(JELLYFIN_COMPOSE_SHADOW).new"; \
		mv "$(JELLYFIN_COMPOSE_SHADOW).new" "$(JELLYFIN_COMPOSE_SHADOW)"; \
	fi


# Install the ULA boot guard (script + oneshot unit) into the CT. The
# rendered script is compared against a host-side shadow; the unit is
# installed only when the rendered script changed, then enabled.
.PHONY: jellyfin-ula-guard-install
jellyfin-ula-guard-install: ensure-state-dirs | $(run_as_root)
	@$(call require_file,$(JELLYFIN_GUARD_TEMPLATE))
	@$(call require_file,$(JELLYFIN_GUARD_UNIT))
	@tmp_guard="$$(mktemp)"; \
	trap 'rm -f "$$tmp_guard"' EXIT; \
	sed -e 's|@CT_ULA_ADDR@|$(JELLYFIN_IPV6:%/64=%)|' \
	    -e 's|@CT_CONTAINER@|$(JELLYFIN_CONTAINER)|' \
	    -e 's|@CT_COMPOSE_DIR@|$(JELLYFIN_COMPOSE_DIR)|' \
	    -e 's|@CT_COMPOSE_CMD@|docker-compose|' \
	    "$(JELLYFIN_GUARD_TEMPLATE)" > "$$tmp_guard"; \
	if cmp -s "$$tmp_guard" "$(JELLYFIN_GUARD_SHADOW)" 2>/dev/null; then \
		$(VLOG) "🟢 Jellyfin ULA guard already up-to-date"; \
	else \
		$(VLOG) "🔄 Installing Jellyfin ULA guard into CT $(JELLYFIN_CT)"; \
		$(run_as_root) pct push $(JELLYFIN_CT) "$$tmp_guard" /usr/local/bin/ct-docker-ula-guard.sh.new; \
		$(run_as_root) pct push $(JELLYFIN_CT) "$(JELLYFIN_GUARD_UNIT)" /etc/systemd/system/ct-docker-ula-guard.service.new; \
		$(run_as_root) pct exec $(JELLYFIN_CT) -- sh -eu -c '\
			mv /usr/local/bin/ct-docker-ula-guard.sh.new /usr/local/bin/ct-docker-ula-guard.sh && \
			chmod 0755 /usr/local/bin/ct-docker-ula-guard.sh && \
			mv /etc/systemd/system/ct-docker-ula-guard.service.new /etc/systemd/system/ct-docker-ula-guard.service && \
			systemctl daemon-reload && \
			systemctl enable ct-docker-ula-guard.service'; \
		cp "$$tmp_guard" "$(JELLYFIN_GUARD_SHADOW).new"; \
		mv "$(JELLYFIN_GUARD_SHADOW).new" "$(JELLYFIN_GUARD_SHADOW)"; \
	fi

.PHONY: jellyfin-compose-up
jellyfin-compose-up: jellyfin-compose-render jellyfin-media-acl-converge jellyfin-ula-guard-install
	@$(VLOG) "🚀 Starting Jellyfin..."
	@$(run_as_root) pct exec $(JELLYFIN_CT) -- sh -eu -c '\
		cd "$(JELLYFIN_COMPOSE_DIR)" && \
		docker-compose config -q && \
		docker-compose up -d'
	@$(VLOG) "✅ Jellyfin running"

# Upgrade the pinned Jellyfin image: re-render the compose file from the
# template (picks up a JELLYFIN_VERSION bump), pull the new image, and
# recreate the container. Config/media live on host bind mounts, so a
# rollback is just pinning the previous version and re-running this.
# .NOTPARALLEL: pull-recreate must finish before jellyfin-service-verify
# probes the container — under -j make would otherwise run the two
# prerequisites concurrently and verify the OLD image.
.PHONY: jellyfin-upgrade
.NOTPARALLEL: jellyfin-upgrade
jellyfin-upgrade: jellyfin-compose-pull-recreate jellyfin-service-verify

.PHONY: jellyfin-compose-pull-recreate
jellyfin-compose-pull-recreate: jellyfin-compose-render jellyfin-media-acl-converge jellyfin-ula-guard-install | $(run_as_root)
	@$(VLOG) "⬇️ Pulling Jellyfin $(JELLYFIN_IMAGE)..."
	@$(run_as_root) pct exec $(JELLYFIN_CT) -- sh -eu -c '\
		cd "$(JELLYFIN_COMPOSE_DIR)" && \
		docker-compose config -q && \
		docker-compose pull && \
		docker-compose up -d --force-recreate'
	@$(VLOG) "✅ Jellyfin $(JELLYFIN_IMAGE) deployed"


.PHONY: jellyfin-service-verify
jellyfin-service-verify: jellyfin-compose-up
	@$(VLOG) "🔍 Verifying Jellyfin service..."

	@$(run_as_root) pct exec $(JELLYFIN_CT) -- sh -eu -c '\
		command -v docker >/dev/null 2>&1 || { \
			echo "❌ Docker not installed"; \
			exit 1; \
		}; \
		command -v docker-compose >/dev/null 2>&1 || { \
			echo "❌ docker-compose not installed"; \
			exit 1; \
		}; \
		systemctl is-active --quiet docker || { \
			echo "❌ Docker daemon not running"; \
			exit 1; \
		}; \
		test -f "$(JELLYFIN_COMPOSE_FILE)" || { \
			echo "❌ Missing $(JELLYFIN_COMPOSE_FILE)"; \
			exit 1; \
		}; \
		docker inspect \
			--format '{{.State.Running}}' \
			$(JELLYFIN_CONTAINER) | \
		grep -qx true || { \
			echo "❌ Jellyfin container not running"; \
			exit 1; \
		}'

	@probe="$(JELLYFIN_PROBE_URL)"; \
	ok=0; \
	for i in 1 2 3 4 5 6; do \
		if curl -fsSI "$$probe" >/dev/null 2>&1; then \
			ok=1; \
			break; \
		fi; \
		[ "$$i" -eq 6 ] || sleep 10; \
	done; \
	[ "$$ok" -eq 1 ] || { \
		echo "❌ Jellyfin HTTP endpoint unavailable after retries: $$probe"; \
		exit 1; \
	}

	@$(VLOG) "✅ Jellyfin service verified"

# ------------------------------------------------------------
# GPU passthrough (QSV)
# ------------------------------------------------------------

# Converges HOST-side prerequisites: i915, device ownership (udev-persistent),
# subgid delegation. Run before the CT is configured to consume the devices.
.PHONY: jellyfin-gpu-host-configure
jellyfin-gpu-host-configure: $(INSTALL_PATH)/jellyfin-gpu-host.sh | $(run_as_root)
	@$(run_as_root) $(INSTALL_PATH)/jellyfin-gpu-host.sh configure

.PHONY: jellyfin-gpu-host-verify
jellyfin-gpu-host-verify: $(INSTALL_PATH)/jellyfin-gpu-host.sh | $(run_as_root)
	@$(run_as_root) $(INSTALL_PATH)/jellyfin-gpu-host.sh verify

# True QSV capability proof inside the container (vainfo via jellyfin-ffmpeg).
# Depends on jellyfin-service-verify (which runs jellyfin-compose-up and
# waits for the HTTP probe) so the docker exec below never races a
# container restart under -j.
.PHONY: jellyfin-gpu-qsv-verify
jellyfin-gpu-qsv-verify: $(INSTALL_PATH)/jellyfin-gpu-qsv-verify.sh jellyfin-ct-verify jellyfin-service-verify | $(run_as_root)
	@$(run_as_root) sh -eu -c '\
		for attempt in 1 2 3; do \
			rc=0; \
			if ! { pct push $(JELLYFIN_CT) "$(INSTALL_PATH)/jellyfin-gpu-qsv-verify.sh" /usr/local/bin/jellyfin-gpu-qsv-verify.sh && pct exec $(JELLYFIN_CT) -- chmod 0755 /usr/local/bin/jellyfin-gpu-qsv-verify.sh; }; then \
				rc=$$?; \
			fi; \
			if [ "$$rc" -eq 0 ]; then exit 0; fi; \
			if [ "$$rc" -ne 129 ] || [ "$$attempt" -eq 3 ]; then exit "$$rc"; fi; \
			echo "⏳ pct push/chmod killed (129) during parallel churn — retrying ($$attempt/3)"; \
			sleep 5; \
		done'
	@$(run_as_root) sh -eu -c '\
		for attempt in 1 2 3; do \
			rc=0; \
			if ! pct exec $(JELLYFIN_CT) -- /usr/local/bin/jellyfin-gpu-qsv-verify.sh; then \
				rc=$$?; \
			fi; \
			if [ "$$rc" -eq 0 ]; then exit 0; fi; \
			if [ "$$rc" -ne 129 ] || [ "$$attempt" -eq 3 ]; then exit "$$rc"; fi; \
			echo "⏳ pct exec killed (129) during parallel churn — retrying ($$attempt/3)"; \
			sleep 5; \
		done'
	@$(run_as_root) pct exec $(JELLYFIN_CT) -- \
		docker exec $(JELLYFIN_CONTAINER) \
		test -c /dev/dri/renderD128
	@$(VLOG) "✅ Jellyfin GPU verified"

# End-to-end QSV transcode proof: h264_qsv + hevc_qsv encode a test pattern
# via jellyfin-ffmpeg inside the container.
.PHONY: jellyfin-transcode-verify
jellyfin-transcode-verify: $(INSTALL_PATH)/jellyfin-transcode-verify.sh jellyfin-gpu-qsv-verify | $(run_as_root)
	@$(run_as_root) sh -eu -c '\
		for attempt in 1 2 3; do \
			rc=0; \
			if ! { pct push $(JELLYFIN_CT) "$(INSTALL_PATH)/jellyfin-transcode-verify.sh" /usr/local/bin/jellyfin-transcode-verify.sh && pct exec $(JELLYFIN_CT) -- chmod 0755 /usr/local/bin/jellyfin-transcode-verify.sh; }; then \
				rc=$$?; \
			fi; \
			if [ "$$rc" -eq 0 ]; then exit 0; fi; \
			if [ "$$rc" -ne 129 ] || [ "$$attempt" -eq 3 ]; then exit "$$rc"; fi; \
			echo "⏳ pct push/chmod killed (129) during parallel churn — retrying ($$attempt/3)"; \
			sleep 5; \
		done'
	@$(run_as_root) sh -eu -c '\
		for attempt in 1 2 3; do \
			rc=0; \
			if ! pct exec $(JELLYFIN_CT) -- /usr/local/bin/jellyfin-transcode-verify.sh; then \
				rc=$$?; \
			fi; \
			if [ "$$rc" -eq 0 ]; then exit 0; fi; \
			if [ "$$rc" -ne 129 ] || [ "$$attempt" -eq 3 ]; then exit "$$rc"; fi; \
			echo "⏳ pct exec killed (129) during parallel churn — retrying ($$attempt/3)"; \
			sleep 5; \
		done'
	@$(VLOG) "✅ Jellyfin transcode verified"

.PHONY: jellyfin-gpu-configure
jellyfin-gpu-configure: jellyfin-ct-create $(INSTALL_PATH)/jellyfin-gpu-configure.sh | $(run_as_root)
	@$(VLOG) "🎮 Configuring Jellyfin GPU passthrough..."
	@$(run_as_root) $(INSTALL_PATH)/jellyfin-gpu-configure.sh configure $(JELLYFIN_CT)
	@$(VLOG) "✅ Jellyfin GPU configured"

.PHONY: jellyfin-gpu-verify
jellyfin-gpu-verify: $(INSTALL_PATH)/jellyfin-gpu-configure.sh | $(run_as_root)
	@$(VLOG) "🎮 Verifying Jellyfin GPU..."
	@$(run_as_root) $(INSTALL_PATH)/jellyfin-gpu-configure.sh verify $(JELLYFIN_CT)
	@$(run_as_root) pct exec $(JELLYFIN_CT) -- \
		docker exec $(JELLYFIN_CONTAINER) \
		test -c /dev/dri/renderD128
	@$(VLOG) "✅ Jellyfin GPU verified"

.PHONY: jellyfin-media-acl-configure
jellyfin-media-acl-configure: $(INSTALL_PATH)/jellyfin-media-acl.sh | $(run_as_root)
	@$(VLOG) "ℹ️ Configuring Jellyfin media ACLs..."
	@VERBOSE=$(VERBOSE) $(run_as_root) $(INSTALL_PATH)/jellyfin-media-acl.sh configure \
		--uid 100000 \
		--dataset tank/share \
		--movies "$(JELLYFIN_MP_MOVIES)" \
		--jam "$(JELLYFIN_MP_JAM)" \
		--mp3s "$(JELLYFIN_MP_MP3S)"

.PHONY: jellyfin-media-acl-verify
jellyfin-media-acl-verify: $(INSTALL_PATH)/jellyfin-media-acl.sh | $(run_as_root)
	@$(VLOG) "ℹ️ Verifying Jellyfin media ACLs..."
	@VERBOSE=$(VERBOSE) $(run_as_root) $(INSTALL_PATH)/jellyfin-media-acl.sh verify \
		--uid 100000 \
		--dataset tank/share \
		--movies "$(JELLYFIN_MP_MOVIES)" \
		--jam "$(JELLYFIN_MP_JAM)" \
		--mp3s "$(JELLYFIN_MP_MP3S)"

.PHONY: jellyfin-media-acl-converge
jellyfin-media-acl-converge: jellyfin-media-acl-configure
	@VERBOSE=$(VERBOSE) $(run_as_root) $(INSTALL_PATH)/jellyfin-media-acl.sh verify \
		--uid 100000 \
		--dataset tank/share \
		--movies "$(JELLYFIN_MP_MOVIES)" \
		--jam "$(JELLYFIN_MP_JAM)" \
		--mp3s "$(JELLYFIN_MP_MP3S)"
