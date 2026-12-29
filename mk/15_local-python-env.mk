# mk/15_local-python-env.mk
# ------------------------------------------------------------
# Local Python execution environment (per-operator)
#
# CONTRACT:
# - Use $(PYTHON) for scripts requiring only the standard library.
# - Use $(PYTHON_BIN) for scripts requiring third-party packages.
# - The virtual environment isolates pip packages from Debian's
#   system-managed Python installation.
# - Each operator owns a separate virtual environment.
# - Make manages dependency installation and updates.
# - CI checks using only the standard library must not depend
#   on python-venv or trigger package installation.
# - This module defines paths only; it installs nothing.
# ------------------------------------------------------------
PYTHON ?= python3
PYTHON_VENV ?= $(ACTUAL_HOME)/.local/share/homelab/venv

PYTHON_BIN := $(PYTHON_VENV)/bin/python
PIP_BIN := $(PYTHON_VENV)/bin/pip
