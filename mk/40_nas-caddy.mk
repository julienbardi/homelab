# 40_nas-caddy.mk

CADDY_VERSION ?= v2.11.9
CADDY_BUILD_DIR := $(STAMP_DIR_USER)/caddy-build
CADDY_CUSTOM_BIN := $(CADDY_BUILD_DIR)/caddy
CADDY_RATE_LIMIT_MODULE := github.com/mholt/caddy-ratelimit
STAMP_CADDY_BUILD := $(call STAMP_PATH_FROM_KEY,caddy-build)

NAS_CADDY_BIN               ?= /usr/bin/caddy
NAS_CADDY_BACKUP            ?= /usr/bin/caddy.orig
NAS_STAMP_CADDY             ?= $(call STAMP_PATH_FROM_KEY,caddy)

NAS_CADDYFILE               := /etc/caddy/Caddyfile
SRC_NAS_CADDYFILE           := $(REPO_ROOT)/config/caddy/Caddyfile
SRC_NAS_SERVICE             := $(REPO_ROOT)/config/caddy/caddy.service
NAS_SYSTEMD_CADDY           := /etc/systemd/system/caddy.service

# DoH friendly-GET shim (?name=&type= -> RFC 8484 POST to dnsdist)
SRC_DOH_SIMPLE_SHIM         := $(REPO_ROOT)/scripts/doh-simple-shim.py
NAS_DOH_SIMPLE_SHIM         := /usr/local/bin/doh-simple-shim.py
SRC_DOH_SIMPLE_SERVICE      := $(REPO_ROOT)/config/systemd/doh-simple-shim.service
NAS_SYSTEMD_DOH_SIMPLE      := /etc/systemd/system/doh-simple-shim.service

.PHONY: caddy-build-local
caddy-build-local: | $(XCADDY)
	@set -euo pipefail; \
	if $(call fastpath_binary_with_stamp_version,$(STAMP_CADDY_BUILD),$(CADDY_CUSTOM_BIN),$(CADDY_VERSION)); then \
		$(VLOG) "⏩ caddy $(CADDY_VERSION) unchanged (version+hash+stamp OK)"; \
		exit 0; \
	fi; \
	mkdir -p "$(CADDY_BUILD_DIR)"; \
	"$(XCADDY)" build "$(CADDY_VERSION)" \
		--output "$(CADDY_CUSTOM_BIN)" \
		--with "$(CADDY_RATE_LIMIT_MODULE)"; \
	$(call write_stamp,$(STAMP_CADDY_BUILD),$(CADDY_VERSION),$(CADDY_CUSTOM_BIN))

.PHONY: caddy-build-verify
caddy-build-verify: caddy-build-local
	@version=$$("$(CADDY_CUSTOM_BIN)" version) && $(VLOG) "$$version"
	@module=$$("$(CADDY_CUSTOM_BIN)" list-modules | \
		grep '^http.handlers.rate_limit$$') && $(VLOG) "$$module"

.PHONY: nas-caddy-dirs
nas-caddy-dirs: | $(run_as_root) $(ENSURE_DIRS)
	@rc=0; \
	$(run_as_root) $(ENSURE_DIRS) \
		/etc/caddy root root 0755 \
		/etc/ssl/caddy root caddy 0750 \
	|| rc=$$?; \
	case "$$rc" in \
		$(INSTALL_IF_CHANGED_EXIT_UNCHANGED)|$(INSTALL_IF_CHANGED_EXIT_CHANGED)) ;; \
		*) exit "$$rc" ;; \
	esac

.PHONY: deploy-nas-caddyfile
deploy-nas-caddyfile: nas-caddy-fmt nas-caddy-dirs | $(run_as_root) $(INSTALL_FILE_IF_CHANGED)
	@$(VLOG) "📋 Checking deployed Caddyfile drift..."; \
	changed=0; \
	rc=0; \
	$(run_as_root) $(INSTALL_FILE_IF_CHANGED) \
	"" "" "$(SRC_NAS_CADDYFILE)" \
	"" "" "$(NAS_CADDYFILE)" \
	root root 0644 || rc=$$?; \
	case "$$rc" in \
	$(INSTALL_IF_CHANGED_EXIT_UNCHANGED)) ;; \
	$(INSTALL_IF_CHANGED_EXIT_CHANGED)) changed=1 ;; \
	*) exit "$$rc" ;; \
	esac; \
	\
	if [ "$$changed" -eq 1 ]; then \
		$(VLOG) "🔍 Validating Caddyfile"; \
		if output=$$($(run_as_root) "$(NAS_CADDY_BIN)" validate --config "$(NAS_CADDYFILE)" 2>&1); then \
			$(VLOG) "$$output"; \
			echo "✅ Deployed Caddyfile valid"; \
		else \
			status=$$?; \
			printf '%s\n' "$$output"; \
			exit "$$status"; \
		fi; \
		\
		if $(run_as_root) systemctl is-active --quiet caddy; then \
			if output=$$($(run_as_root) "$(NAS_CADDY_BIN)" reload --config "$(NAS_CADDYFILE)" 2>&1); then \
				$(VLOG) "$$output"; \
				echo "✅ Reloaded Caddy successfully"; \
			else \
				printf '%s\n' "$$output"; \
				echo "⚠️ Reload failed. Restarting service..."; \
				$(run_as_root) systemctl restart caddy; \
			fi; \
		else \
			$(VLOG) "ℹ️ Caddy not running; skipping reload"; \
		fi; \
	fi

.PHONY: deploy-doh-simple-shim
# Deploys the DoH ?name=&type= shim and its systemd unit, then starts
# (or restarts, if either file changed) the service. Idempotent:
# no-op when both files are already converged.
deploy-doh-simple-shim: | $(run_as_root) $(INSTALL_FILE_IF_CHANGED)
	@# The shim posts RFC 8484 queries over HTTP/2 (dnsdist requires it, \
	# RFC 8484 §5.2); python3-h2 provides the client library. Idempotent: \
	# apt_install_group only installs missing packages.
	@$(call apt_install_group,python3-h2)
	@$(VLOG) "📋 Checking DoH simple shim drift..."; \
	changed=0; \
	rc=0; \
	$(run_as_root) $(INSTALL_FILE_IF_CHANGED) \
		"" "" "$(SRC_DOH_SIMPLE_SHIM)" \
		"" "" "$(NAS_DOH_SIMPLE_SHIM)" \
		root root 0755 || rc=$$?; \
	case "$$rc" in \
	$(INSTALL_IF_CHANGED_EXIT_UNCHANGED)) ;; \
	$(INSTALL_IF_CHANGED_EXIT_CHANGED)) changed=1 ;; \
	*) exit "$$rc" ;; \
	esac; \
	rc=0; \
	$(run_as_root) $(INSTALL_FILE_IF_CHANGED) \
		"" "" "$(SRC_DOH_SIMPLE_SERVICE)" \
		"" "" "$(NAS_SYSTEMD_DOH_SIMPLE)" \
		root root 0644 || rc=$$?; \
	case "$$rc" in \
	$(INSTALL_IF_CHANGED_EXIT_UNCHANGED)) ;; \
	$(INSTALL_IF_CHANGED_EXIT_CHANGED)) changed=1 ;; \
	*) exit "$$rc" ;; \
	esac; \
	if [ "$$changed" -eq 1 ]; then \
		$(run_as_root) python3 -m py_compile "$(NAS_DOH_SIMPLE_SHIM)" || exit 1; \
		$(run_as_root) sh -c 'systemctl daemon-reload; systemctl enable doh-simple-shim >/dev/null 2>&1 || true'; \
		$(run_as_root) systemctl restart doh-simple-shim; \
		echo "✅ Deployed and restarted doh-simple-shim"; \
	else \
		if $(run_as_root) systemctl is-active --quiet doh-simple-shim; then \
			$(VLOG) "⏩ doh-simple-shim already converged"; \
		else \
			$(run_as_root) systemctl start doh-simple-shim; \
			echo "✅ Started doh-simple-shim"; \
		fi; \
	fi

.PHONY: nas-caddy-certs
# Creates the caddy system user/group and installs the ACME ECC lineage
# into /etc/ssl/caddy. Idempotent: group/user creation is guarded and
# install_file is a no-op when unchanged. Prerequisite of
# nas-caddy-validate so validation always sees installed certs.
nas-caddy-certs: acme-issue | $(run_as_root) $(INSTALL_FILE_IF_CHANGED)
	@set -euo pipefail; \
	$(VLOG) "🔐 Ensuring Caddy system users/groups"; \
	$(run_as_root) bash -c 'set -euo pipefail; \
	if ! getent group caddy >/dev/null 2>&1; then \
		groupadd --system caddy; \
	fi; \
	if ! getent passwd caddy >/dev/null 2>&1; then \
		useradd --system --gid caddy --home-dir /var/lib/caddy --shell /usr/sbin/nologin caddy; \
	fi; \
	'; \
	\
	$(VLOG) "📋⬇️ Installing SSL Certificates"; \
	$(call install_file,$(ACME_LINEAGE_ECC)/fullchain.cer,/etc/ssl/caddy/bardi.ch.cer,root,caddy,0640); \
	$(call install_file,$(ACME_LINEAGE_ECC)/bardi.ch.key,/etc/ssl/caddy/bardi.ch.key,root,caddy,0640)

.PHONY: nas-caddy
nas-caddy: \
	caddy-build-verify \
	gitcheck \
	nas-assert-caddy-ports-free \
	acme-issue \
	deploy-caddy \
	nas-caddy-dirs \
	deploy-nas-caddyfile \
	deploy-doh-simple-shim \
	nas-caddy-certs \
	nas-caddy-validate \
	| $(run_as_root) \
	  $(INSTALL_FILE_IF_CHANGED) \
	  $(ENSURE_DIRS)
	@set -euo pipefail; \
	CHANGED=0; \
	SERVICE_CHANGED=0; \
	IFC_STATUS=0; \
	\
	if [ -f "$(NAS_CADDY_BIN)" ]; then \
		cp_rc=0; \
		$(run_as_root) cmp -s "$(CADDY_CUSTOM_BIN)" "$(NAS_CADDY_BIN)" || cp_rc=1; \
		if [ "$$cp_rc" -eq 1 ]; then \
			echo "📥 Backing up existing Caddy binary"; \
			$(run_as_root) install -m 0755 "$(NAS_CADDY_BIN)" "$(NAS_CADDY_BACKUP)"; \
		fi; \
	fi; \
	\
	$(run_as_root) $(INSTALL_FILE_IF_CHANGED) \
	"" "" "$(CADDY_CUSTOM_BIN)" \
	"" "" "$(NAS_CADDY_BIN)" \
	root root 0755 \
	|| IFC_STATUS=$$?; \
	\
	if [ $$IFC_STATUS -eq $(INSTALL_IF_CHANGED_EXIT_CHANGED) ]; then \
		CHANGED=1; \
	elif [ $$IFC_STATUS -ne $(INSTALL_IF_CHANGED_EXIT_UNCHANGED) ]; then \
		exit $$IFC_STATUS; \
	fi; \
	\
	$(VLOG) "📋⬇️ Installing Caddy systemd service"; \
	IFC_STATUS=0; \
	$(run_as_root) $(INSTALL_FILE_IF_CHANGED) \
	"" "" "$(SRC_NAS_SERVICE)" \
	"" "" "$(NAS_SYSTEMD_CADDY)" \
	root root 0644 \
	|| IFC_STATUS=$$?; \
	\
	if [ $$IFC_STATUS -eq $(INSTALL_IF_CHANGED_EXIT_CHANGED) ]; then \
		CHANGED=1; \
		SERVICE_CHANGED=1; \
	elif [ $$IFC_STATUS -ne $(INSTALL_IF_CHANGED_EXIT_UNCHANGED) ]; then \
		exit $$IFC_STATUS; \
	fi; \
	\
	$(VLOG) "🔍 Verifying installed Caddy and applying service"; \
	\
	$(run_as_root) "$(NAS_CADDY_BIN)" version >/dev/null 2>&1 || { \
		echo "❌ Installed Caddy not executable"; \
		[ -f "$(NAS_CADDY_BACKUP)" ] && $(run_as_root) /bin/mv -f "$(NAS_CADDY_BACKUP)" "$(NAS_CADDY_BIN)"; \
		exit 1; \
	}; \
	\
	$(run_as_root) "$(NAS_CADDY_BIN)" list-modules | \
	grep "^http.handlers.rate_limit$$" >/dev/null || { \
		echo "❌ rate_limit plugin not found in installed binary"; \
		$(run_as_root) "$(NAS_CADDY_BIN)" version || true; \
		$(run_as_root) "$(NAS_CADDY_BIN)" list-modules | grep rate || true; \
		[ -f "$(NAS_CADDY_BACKUP)" ] && \
			$(run_as_root) /bin/mv -f "$(NAS_CADDY_BACKUP)" "$(NAS_CADDY_BIN)"; \
		exit 1; \
	}; \
	\
	VERSION=$$($(run_as_root) "$(NAS_CADDY_BIN)" version); \
	echo "✅ Caddy verified with rate_limit plugin"; \
	$(VLOG) "ℹ️ Caddy version: $$VERSION"; \
	tmp_stamp="$$(mktemp)"; \
	printf "version=%s\n" "$$VERSION" > "$$tmp_stamp"; \
	$(call install_file,$$tmp_stamp,$(NAS_STAMP_CADDY),$(ROOT_UID),$(ROOT_GID),0644); \
	rm -f "$$tmp_stamp"; \
	\
	if [ "$$SERVICE_CHANGED" -eq 1 ]; then \
		$(VLOG) "🔄 Reloading systemd units"; \
		$(run_as_root) sh -c 'systemctl daemon-reload; systemctl enable caddy >/dev/null 2>&1 || true'; \
	fi; \
	\
	if [ "$$CHANGED" -eq 1 ]; then \
		$(VLOG) "🔄 Restarting Caddy"; \
		$(run_as_root) systemctl restart caddy; \
		echo "✅ Caddy restarted successfully"; \
	else \
		$(VLOG) "⏩ Caddy already converged"; \
	fi

.PHONY: nas-caddy-validate nas-caddy-fmt
# Validates the (formatted) repo source against the deployed certs.
# Depends on nas-caddy-certs so certs are installed before validation,
# and on nas-caddy-fmt so the validated file is the one that deploys.
# Prerequisite of nas-caddy: validation gates the deployment.
nas-caddy-validate: nas-caddy-certs nas-caddy-fmt | $(run_as_root)
	@set -eu; \
	if ! $(run_as_root) [ -f /etc/ssl/caddy/bardi.ch.cer ]; then \
	  echo "⚠️ Certs missing (/etc/ssl/caddy/bardi.ch.cer); skipping full validation"; \
	  $(VLOG) "➡️ Run 'make nas-caddy' once to install certs."; \
	  exit 0; \
	fi; \
	$(VLOG) "🔍 Validating Caddyfile"; \
	if output=$$($(run_as_root) "$(NAS_CADDY_BIN)" validate --config "$(SRC_NAS_CADDYFILE)" 2>&1); then \
	  $(VLOG) "$$output"; \
	  echo "✅ Caddyfile valid"; \
	else \
	  status=$$?; \
	  printf '%s\n' "$$output"; \
	  exit "$$status"; \
	fi

# Formats the repo source in place; the source is operator-owned, so no
# privilege escalation is needed. Idempotent: a no-op when already formatted.
nas-caddy-fmt:
	@$(VLOG) "✨ Formatting Caddyfile"
	@"$(NAS_CADDY_BIN)" fmt --overwrite "$(SRC_NAS_CADDYFILE)"

.PHONY: free-web-ports
free-web-ports:
	@echo "🛑 Stopping and removing conflicting netbird-traefik proxy..."
	@container_id=$$(docker ps -q --filter "name=netbird-traefik" 2>/dev/null || true); \
	if [ -n "$$container_id" ]; then \
		docker stop $$container_id; \
		docker rm $$container_id; \
		$(VLOG) "🟢 Conflicting proxy container removed successfully."; \
	else \
		$(VLOG) "ℹ️ No netbird-traefik container found running."; \
	fi

.PHONY: nas-assert-caddy-ports-free
nas-assert-caddy-ports-free: | $(run_as_root)
	@conflict=$$($(run_as_root) ss -H -tlnp '( sport = :80 or sport = :443 )' | grep -v caddy || true); \
	if [ -n "$$conflict" ]; then \
		echo "❌ ERROR: Port 80 or 443 is already in use:"; \
		echo "$$conflict"; \
		echo ""; \
		$(VLOG) "➡️ To automatically free ports 80/443 by stopping the conflicting container, run:"; \
		echo "   make free-web-ports nas-caddy"; \
		echo ""; \
		exit 1; \
	fi
