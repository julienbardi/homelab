# mk/prereqs-system.mk
# ------------------------------------------------------------
# SSH keys, SSH config, Python venv, Rust, helper scripts
# ------------------------------------------------------------

.PHONY: prereqs-root-ssh-key
prereqs-root-ssh-key: | $(run_as_root)
	@key=/root/.ssh/id_ed25519; \
	if $(run_as_root) test -f $$key; then :; else \
		host=$$(hostname -s); \
		comment="$$host-root-$$(date +%F)"; \
		$(VLOG) "🔐 Generating root SSH key"; \
		$(run_as_root) mkdir -p -m 700 /root/.ssh; \
		$(run_as_root) ssh-keygen -t ed25519 -f $$key -N "" -C "$$comment"; \
	fi

.PHONY: prereqs-operator-ssh-key
prereqs-operator-ssh-key:
	@	@user_home="$$(getent passwd $$(id -un) | cut -d: -f6)"; \
		key="$$user_home/.ssh/id_ed25519"; \
		if [ -f "$$key" ]; then :; else \
				host=$$(hostname -s); \
				user=$$(id -un); \
				comment="$$host-operator-$$user-$$(date +%F)"; \
				$(VLOG) "🔐 Generating operator SSH key"; \
				mkdir -p -m 700 "$$user_home/.ssh"; \
				ssh-keygen -t ed25519 -f "$$key" -N "" -C "$$comment"; \
		fi

.PHONY: install-ssh-config
install-ssh-config: prereqs-operator-ssh-key | $(run_as_root)
	@sh -c '\
		U_NAME=$$(id -un); \
		G_NAME=$$(id -gn); \
		U_HOME=$$HOME; \
		$(run_as_root) install -d -m 700 "$$U_HOME/.ssh"; \
		tmp=$$(mktemp); \
		envsubst < $(REPO_ROOT)/config/ssh_config.tmpl > $$tmp; \
		$(run_as_root) mv $$tmp "$$U_HOME/.ssh/config"; \
		$(run_as_root) chmod 600 "$$U_HOME/.ssh/config"; \
	'

.PHONY: prereqs-python-venv-verify
prereqs-python-venv-verify:
	@$(PYTHON) -c 'import sys; required=tuple(map(int, "$(PYTHON_MIN)".split("."))); sys.exit(0 if sys.version_info[:len(required)] >= required else 1)' || { \
		echo "❌ Python version below $(PYTHON_MIN)"; \
		exit 1; \
	}
	@tmp=$$(mktemp -d); \
	trap 'rm -rf "$$tmp"' EXIT HUP INT TERM; \
	$(PYTHON) -m venv "$$tmp/venv" || exit 1; \
	"$$tmp/venv/bin/python" -m pip --version >/dev/null 2>&1 || { \
		echo "❌ Python venv pip bootstrap unavailable"; \
		exit 1; \
	}

.PHONY: prereqs-python-venv
prereqs-python-venv: | $(run_as_root)
	@$(PYTHON) -c 'import sys; required=tuple(map(int, "$(PYTHON_MIN)".split("."))); sys.exit(0 if sys.version_info[:len(required)] >= required else 1)' || { \
		echo "❌ Python version below $(PYTHON_MIN)"; \
		exit 1; \
	}
	@dpkg-query -W -f='$${db:Status-Abbrev}' python3-venv 2>/dev/null | grep -q '^ii' || { \
		$(run_as_root) env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq python3-venv; \
	}
	@$(PYTHON) -m venv --help >/dev/null 2>&1 || { \
		echo "❌ Python venv module unavailable"; \
		exit 1; \
	}

.PHONY: prereqs-helper-scripts
prereqs-helper-scripts: | $(run_as_root)
	@$(run_as_root) sh -c '\
		install -d -m 0755 "$(INSTALL_PATH)"; \
		install -m 0755 "$(REPO_ROOT)/scripts/ensure_dirs.sh" "$(INSTALL_PATH)/ensure_dirs.sh"; \
		if [ -f "$(REPO_ROOT)/scripts/wg-readiness-probe.sh" ]; then \
			install -m 0755 "$(REPO_ROOT)/scripts/wg-readiness-probe.sh" "$(INSTALL_PATH)/wg-readiness-probe.sh"; \
		fi; \
	'
