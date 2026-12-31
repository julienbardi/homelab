# ============================================================
# Docker pull-through cache (registry:2 proxy)
# ============================================================
# Design (see docs/docker-registry-cache.md):
# - The registry's own blob store is already digest-sharded
#   (repositories/<name>/_layers/sha256/<aa>/<bb..>/). The homelab
#   stamp layout (mk/10_stamps.mk, 2+3 hash shards) is for
#   convergence stamps only — it must NOT be reused for blobs:
#   stamps are 6-field metadata, blobs are immutable content.
# - Stamps ARE used here for what they are good at: proving the
#   compose file / daemon.json converged before (re)starting.
# - Exposure: loopback 127.0.0.1:5000 only. Caddy fronts it as
#   registry.bardi.ch with rate limiting and GET/HEAD-only
#   (config/caddy/Caddyfile). Public pulls are read-only cache
#   hits/misses; pushes are impossible by construction.
# - Local pulls go through the Docker daemon mirror
#   (registry-mirrors: https://registry.bardi.ch) in mk/20_docker.mk,
#   so `docker pull` on this host is a cache hit after first pull.

REGISTRY_DIR         := $(REPO_ROOT)/registry
REGISTRY_COMPOSE_FILE := $(REGISTRY_DIR)/docker-compose.yml
REGISTRY_DATA_DIR    := /tank/cache/registry
REGISTRY_REPOSITORIES_DIR := $(REGISTRY_DATA_DIR)/docker/registry/v2/repositories
REGISTRY_DATASET     := tank/registry-cache
REGISTRY_DATA_QUOTA  := 1000000000000
COMPOSE_REGISTRY     := docker compose -p registry-cache -f $(REGISTRY_COMPOSE_FILE)

REGISTRY_STAMP := $(call STAMP_PATH_FROM_KEY,registry-cache)

.PHONY: \
	registry-deploy registry-up registry-down registry-restart \
	registry-logs registry-status registry-cache-list registry-gc registry-prune \
	registry-cache-dir

# The registry data path is a dedicated ZFS dataset on the large tank.
# Refuse to cover existing data when bootstrapping a missing dataset.
registry-cache-dir: | $(run_as_root)
	@$(run_as_root) sh -eu -c '\
		dataset="$(REGISTRY_DATASET)"; \
		mountpoint="$(REGISTRY_DATA_DIR)"; \
		quota="$(REGISTRY_DATA_QUOTA)"; \
		if zfs list -H -o name "$$dataset" >/dev/null 2>&1; then \
			actual_mountpoint=$$(zfs get -H -o value mountpoint "$$dataset"); \
			if [ "$$actual_mountpoint" != "$$mountpoint" ]; then \
				echo "❌ $$dataset is mounted at $$actual_mountpoint, expected $$mountpoint" >&2; \
				exit 1; \
			fi; \
		else \
			if [ -e "$$mountpoint" ] && [ ! -d "$$mountpoint" ]; then \
				echo "❌ $$mountpoint exists and is not a directory" >&2; \
				exit 1; \
			fi; \
			if [ -d "$$mountpoint" ] && ! rmdir "$$mountpoint" 2>/dev/null; then \
				echo "❌ $$mountpoint contains data; migrate it before creating $$dataset" >&2; \
				exit 1; \
			fi; \
			mkdir -p "$$(dirname "$$mountpoint")"; \
			zfs create -o mountpoint="$$mountpoint" -o quota="$$quota" "$$dataset"; \
		fi; \
		zfs set quota="$$quota" "$$dataset"; \
		actual_quota=$$(zfs get -Hp -o value quota "$$dataset"); \
		actual_mounted=$$(zfs get -H -o value mounted "$$dataset"); \
		if [ "$$actual_quota" != "$$quota" ] || [ "$$actual_mounted" != yes ]; then \
			echo "❌ ZFS cache dataset verification failed: quota=$$actual_quota mounted=$$actual_mounted" >&2; \
			exit 1; \
		fi; \
		install -d -m 0755 -o root -g root "$$mountpoint"; \
		$(VLOG) "✅ Registry cache on $$dataset ($$mountpoint), quota=$$quota bytes"'

# docker-daemon first: the registry-mirror entry in daemon.json must be
# converged before the cache is (re)started, so local pulls hit it.
registry-deploy: docker-daemon registry-cache-dir ensure-state-dirs
	@$(call require_file,$(REGISTRY_COMPOSE_FILE))
	@compose_unchanged=0; \
	if $(call STAMP_FASTPATH,$(REGISTRY_STAMP),2,$(REGISTRY_COMPOSE_FILE)); then \
		compose_unchanged=1; \
	fi; \
	running="$$(docker inspect --format '{{.State.Running}}' registry-cache 2>/dev/null || true)"; \
	health="$$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{end}}' registry-cache 2>/dev/null || true)"; \
	if [ "$$compose_unchanged" -eq 1 ] && \
		[ "$$running" = true ] && [ "$$health" = healthy ] && \
		curl -fsS https://registry.bardi.ch/v2/ >/dev/null 2>&1; then \
		$(VLOG) "⏩ registry-cache compose unchanged (fast-path OK)"; \
	else \
		if [ "$$compose_unchanged" -eq 1 ] && \
			[ "$$running" = true ] && [ "$$health" != healthy ]; then \
			$(COMPOSE_REGISTRY) restart registry; \
		else \
			$(COMPOSE_REGISTRY) up -d; \
		fi; \
		$(call STAMP_WRITE,$(REGISTRY_STAMP),2,$(REGISTRY_COMPOSE_FILE)); \
		$(VLOG) "✅ registry-cache up (loopback 127.0.0.1:5000, via Caddy: registry.bardi.ch)"; \
	fi; \
	ready=0; \
	for attempt in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do \
		running="$$(docker inspect --format '{{.State.Running}}' registry-cache 2>/dev/null || true)"; \
		health="$$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{end}}' registry-cache 2>/dev/null || true)"; \
		if [ "$$running" = true ] && [ "$$health" = healthy ] && \
			curl -fsS https://registry.bardi.ch/v2/ >/dev/null 2>&1; then \
			ready=1; \
			break; \
		fi; \
		sleep 2; \
	done; \
	if [ "$$ready" -ne 1 ]; then \
		echo "❌ Registry did not become healthy through https://registry.bardi.ch/v2/ within 60s" >&2; \
		exit 1; \
	fi

registry-up: registry-deploy

registry-down:
	@$(COMPOSE_REGISTRY) down

registry-restart:
	@$(COMPOSE_REGISTRY) restart

registry-logs:
	@$(COMPOSE_REGISTRY) logs -f

registry-status:
	@echo "Checking registry container and both API paths..."
	@for i in 1 2 3 4 5 6 7 8 9 10; do \
		running="$$(docker inspect --format '{{.State.Running}}' registry-cache 2>/dev/null || true)"; \
		health="$$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{end}}' registry-cache 2>/dev/null || true)"; \
		if [ "$$running" = true ] && [ "$$health" = healthy ] && \
			curl -fsS http://127.0.0.1:5000/v2/ >/dev/null 2>&1 && \
			curl -fsS https://registry.bardi.ch/v2/ >/dev/null 2>&1; then \
			printf '%s\n' \
				"  Container: running; Docker health check passed" \
				"  Local registry API: responding at http://127.0.0.1:5000/v2/" \
				"  Public HTTPS API: responding through Caddy at https://registry.bardi.ch/v2/" \
				"  Cache storage: /tank/cache/registry on tank/registry-cache (1 TB ZFS quota)" \
				"✅ Ready to serve Docker Hub pulls."; \
			echo "   This checks service reachability; it does not mean a particular image is already cached."; \
			exit 0; \
		fi; \
		sleep 2; \
	done; \
	echo "❌ Registry did not pass its health and local/public API checks within 20s." >&2; \
	echo "   Inspect with: make registry-logs" >&2; \
	exit 1

# List manifest tags recorded locally; this does not imply all image layers
# are present, since the pull-through cache fetches missing blobs on demand.
registry-cache-list:
	@set -eu; \
	repositories="$(REGISTRY_REPOSITORIES_DIR)"; \
	if [ ! -d "$$repositories" ]; then \
		echo "No cached image manifests yet."; \
		exit 0; \
	fi; \
	tags="$$(find "$$repositories" -type f -path '*/_manifests/tags/*/current/link' -print | \
		sed -e 's|^.*repositories/||' -e 's|/_manifests/tags/|:|' -e 's|/current/link$$||' | sort)"; \
	if [ -n "$$tags" ]; then \
		echo "Cached image tag manifests:"; \
		printf '%s\n' "$$tags"; \
	else \
		echo "No cached image tag manifests yet."; \
	fi; \
	echo "Note: tag metadata does not guarantee every image layer is cached; missing layers are fetched from Docker Hub when pulled."

# Garbage-collect unreferenced blobs (e.g. after docker-prune-images-all
# or a tag churn). Safe: only removes blobs no manifest references.
# The registry must be stopped first: GC rewrites the blob store and
# running a proxy against it mid-GC corrupts in-flight pulls.
registry-gc:
	@set -eu; \
	stopped=1; \
	cleanup() { \
		rc=$$?; \
		trap - EXIT HUP INT TERM; \
		if [ "$$stopped" -eq 1 ] && ! $(COMPOSE_REGISTRY) up -d --wait --wait-timeout 60; then \
			echo "❌ Failed to restore registry-cache after GC" >&2; \
			[ "$$rc" -ne 0 ] || rc=1; \
		fi; \
		exit "$$rc"; \
	}; \
	trap cleanup EXIT; \
	trap 'exit 129' HUP; \
	trap 'exit 130' INT; \
	trap 'exit 143' TERM; \
	$(VLOG) "🧹 registry GC (unreferenced blobs only)..."; \
	$(COMPOSE_REGISTRY) stop; \
	docker run --rm -v "$(REGISTRY_DATA_DIR)":/var/lib/registry registry:2 \
		registry garbage-collect --delete-untagged /var/lib/registry; \
	$(COMPOSE_REGISTRY) up -d --wait --wait-timeout 60; \
	curl -fsS http://127.0.0.1:5000/v2/ >/dev/null; \
	stopped=0; \
	$(VLOG) "✅ registry GC complete"

# Drop the whole cache (next pull re-fetches from Docker Hub).
registry-prune: registry-cache-dir | $(run_as_root)
	@set -eu; \
	$(VLOG) "⚠️ Stopping registry-cache and clearing $(REGISTRY_DATA_DIR)..."; \
	$(COMPOSE_REGISTRY) down; \
	running="$$(docker inspect --format '{{.State.Running}}' registry-cache 2>/dev/null || true)"; \
	if [ "$$running" = true ]; then \
		echo "❌ registry-cache is still running; refusing to clear its storage" >&2; \
		exit 1; \
	fi; \
	$(run_as_root) sh -eu -c '\
		dir="$(REGISTRY_DATA_DIR)"; \
		for item in "$$dir"/* "$$dir"/.[!.]* "$$dir"/..?*; do \
			if [ -e "$$item" ] || [ -L "$$item" ]; then \
				rm -rf "$$item"; \
			fi; \
		done'; \
	$(COMPOSE_REGISTRY) up -d --wait --wait-timeout 60; \
	$(VLOG) "✅ registry-cache reset and healthy"
