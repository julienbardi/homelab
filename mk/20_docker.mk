# mk/20_docker.mk
DOCKER_DAEMON_JSON := /etc/docker/daemon.json
DOCKER_DAEMON_STAMP := $(call STAMP_PATH_FROM_KEY,docker-daemon)

.PHONY: docker-daemon

docker-daemon: ensure-state-dirs | $(run_as_root)
	@tmp="$$(mktemp)"; \
	trap 'rm -f "$$tmp"' EXIT; \
	printf '%s\n' \
	'{' \
	'  "data-root": "/tank/docker",' \
	'  "dns": ["$(LAN_ROUTER)"]' \
	'}' > "$$tmp"; \
	rc=0; changed=0; \
	$(call install_file,$$tmp,$(DOCKER_DAEMON_JSON),$(ROOT_UID),$(ROOT_GID),0644) || rc=$$?; \
	case "$${rc:-0}" in \
		0) ;; \
		$(INSTALL_IF_CHANGED_EXIT_CHANGED)) changed=1 ;; \
		*) exit "$$rc" ;; \
	esac; \
	if [ $$changed -eq 1 ]; then \
		$(VLOG) "🔄 Docker daemon configuration changed"; \
		$($(run_as_root)) systemctl restart docker; \
	fi; \
	tmp_stamp="$$(mktemp)"; \
	printf 'dns=%s\n' "$(LAN_ROUTER)" > "$$tmp_stamp"; \
	rc=0; \
	$(call install_file,$$tmp_stamp,$(DOCKER_DAEMON_STAMP),$(ROOT_UID),$(ROOT_GID),0644) || rc=$$?; \
	rm -f "$$tmp_stamp"; \
	case "$${rc:-0}" in \
		0|$(INSTALL_IF_CHANGED_EXIT_CHANGED)) ;; \
		*) exit "$$rc" ;; \
	esac

.PHONY: docker-prune-images
docker-prune-images:
	@if [ "$${VERBOSE:-0}" -ge 1 ]; then \
		echo " Removing dangling Docker images..."; \
	fi
	@docker image prune -f
	@[ "$${VERBOSE:-0}" -ge 1 ] && docker system df || true

.PHONY: docker-prune-images-all
docker-prune-images-all:
	@echo " Removing unused Docker images..."
	@docker image prune -a -f
	@[ "$${VERBOSE:-0}" -ge 1 ] && docker system df || true
