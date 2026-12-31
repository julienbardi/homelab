# mk/20_docker.mk
DOCKER_DAEMON_JSON := /etc/docker/daemon.json
DOCKER_DAEMON_STAMP := $(call STAMP_PATH_FROM_KEY,docker-daemon)

.PHONY: docker-daemon

# Converge /etc/docker/daemon.json (data-root, LAN DNS, registry mirror).
# Stamp is the unified 6-field record over daemon.json itself
# (mk/10_stamps.mk): fast-path skips when the installed file matches.
# On the slow path the daemon is restarted unconditionally — a missing
# or stale stamp means it may never have applied daemon.json, so
# "file unchanged" does not imply "daemon converged".
docker-daemon: ensure-state-dirs | $(run_as_root)
	@if $(call STAMP_FASTPATH,$(DOCKER_DAEMON_STAMP),1,$(DOCKER_DAEMON_JSON)) && \
		$(run_as_root) systemctl is-active --quiet docker; then \
		$(VLOG) "⏩ docker daemon.json unchanged (fast-path OK)"; \
	else \
		tmp="$$(mktemp)"; \
		trap 'rm -f "$$tmp"' EXIT; \
		printf '%s\n' \
		'{' \
		'  "data-root": "/tank/docker",' \
		'  "dns": ["$(LAN_ROUTER)"],' \
		'  "registry-mirrors": ["https://registry.bardi.ch"]' \
		'}' > "$$tmp"; \
		rc=0; \
		$(call install_file,$$tmp,$(DOCKER_DAEMON_JSON),$(ROOT_UID),$(ROOT_GID),0644) || rc=$$?; \
		case "$${rc:-0}" in \
			0|$(INSTALL_IF_CHANGED_EXIT_CHANGED)) ;; \
			*) exit "$$rc" ;; \
		esac; \
		$(VLOG) "🔄 Restarting Docker to apply daemon.json"; \
		$(run_as_root) systemctl restart docker; \
		$(call STAMP_WRITE,$(DOCKER_DAEMON_STAMP),1,$(DOCKER_DAEMON_JSON)); \
		echo "✅ docker daemon.json converged"; \
	fi

.PHONY: docker-prune-images
docker-prune-images:
	@$(VLOG) " Removing dangling Docker images..."
	@docker image prune -f
	@[ "$${VERBOSE:-0}" -ge 1 ] && docker system df || true

.PHONY: docker-prune-images-all
docker-prune-images-all:
	@$(VLOG) " Removing unused Docker images..."
	@docker image prune -a -f
	@[ "$${VERBOSE:-0}" -ge 1 ] && docker system df || true
