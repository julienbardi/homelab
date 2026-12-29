# mk/20_local-python.mk
# ------------------------------------------------------------
# Python toolchain (tooling deps, always-up-to-date)
# ------------------------------------------------------------

ifndef PYTHON_VENV
$(error PYTHON_VENV not set — local Python tooling requires an explicit venv root)
endif

ifndef PYTHON_BIN
$(error PYTHON_BIN not set — expected Python interpreter inside venv)
endif

ifndef PIP_BIN
$(error PIP_BIN not set — expected pip inside venv)
endif

PYTHON_DEPS := qrcode[pil]>=8.2

PYTHON_DEPS_TTL ?= 86400
PYTHON_DEPS_CHECK_STAMP := $(STAMP_DIR_USER)/python-deps-checked.stamp

PYTHON_VENV_STAMP := $(PYTHON_VENV)/.venv_created

# ------------------------------------------------------------
# Virtualenv bootstrap (idempotent)
# ------------------------------------------------------------

$(PYTHON_VENV_STAMP): | prereqs-python-venv
	@$(PYTHON) -m venv $(PYTHON_VENV)
	@touch "$@"
	@echo "🐍 Python venv created at $(PYTHON_VENV)"

.PHONY: python-venv
python-venv: $(PYTHON_VENV_STAMP)
	@echo "🐍 Python venv ready"

# ------------------------------------------------------------
# Toolchain policy
# ------------------------------------------------------------

.PHONY: python-pip-upgrade
python-pip-upgrade: $(PYTHON_VENV_STAMP)
	@$(PIP_BIN) install --upgrade pip

# ------------------------------------------------------------
# Dependencies (latest compatible versions)
# ------------------------------------------------------------

.PHONY: python-deps
python-deps: | python-venv
	@set -eu; \
	stamp="$(PYTHON_DEPS_CHECK_STAMP)"; \
	venv_stamp="$(PYTHON_VENV_STAMP)"; \
	ttl="$(PYTHON_DEPS_TTL)"; \
	mkdir -p "$(STAMP_DIR_USER)"; \
	hash="$$(printf '%s\n' '$(PYTHON_DEPS)' | sha256sum | cut -d' ' -f1)"; \
	now="$$(date +%s)"; \
	refresh=1; \
	if [ -f "$$stamp" ] && [ -f "$$venv_stamp" ]; then \
		stored="$$(cat "$$stamp")"; \
		mtime="$$(stat -c %Y "$$stamp")"; \
		age=$$((now - mtime)); \
		if [ "$$stored" = "$$hash" ] && \
		   [ "$$age" -ge 0 ] && \
		   [ "$$age" -lt "$$ttl" ] && \
		   [ "$$venv_stamp" -ot "$$stamp" ] && \
		   "$(PYTHON_BIN)" -c 'import qrcode, PIL' >/dev/null 2>&1; then \
			refresh=0; \
		fi; \
	fi; \
	if [ "$$refresh" -eq 0 ]; then \
		[ "$(VERBOSE)" -lt 1 ] || $(VLOG) "⏩ Python dependencies cached"; \
		exit 0; \
	fi; \
	"$(PYTHON_BIN)" -m pip install --upgrade '$(PYTHON_DEPS)'; \
	tmp="$$(mktemp "$(STAMP_DIR_USER)/.python-deps.XXXXXX")"; \
	printf '%s\n' "$$hash" > "$$tmp"; \
	mv -f "$$tmp" "$$stamp"; \
	echo "✅ Python dependencies updated"
