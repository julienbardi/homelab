# ====================================================================
# mk/common/core.mk — Operator Primitives
# ====================================================================
# CONTRACT:
# - Defines run_as_root := /usr/local/sbin/run-as-root.sh
# - Any recipe invoking $(run_as_root) MUST declare:
#       <target>: | $(run_as_root)
#   to guarantee the wrapper exists before execution.
# - All privileged mutations MUST pass through run-as-root.
# ====================================================================


# --------------------------------------------------------------------
# State & Stamp Directories (root + user + runtime)
# --------------------------------------------------------------------
.PHONY: ensure-state-dirs
ensure-state-dirs: | $(run_as_root)
	@{ \
	# --- ROOT STAMP --- \
	if [ ! -d "$(STAMP_DIR_ROOT)" ]; then \
		$(VLOG) "📁 Creating STAMP_DIR_ROOT: $(STAMP_DIR_ROOT)"; \
		$(run_as_root) install -d -m 0755 -o $(ROOT_UID) -g $(ROOT_GID) "$(STAMP_DIR_ROOT)"; \
	else \
		$(run_as_root) sh -c 'chown "$(ROOT_UID):$(ROOT_GID)" "$(STAMP_DIR_ROOT)" && chmod 0755 "$(STAMP_DIR_ROOT)"'; \
	fi; \
	\
	# --- USER STAMP (parent of RUNTIME_DIR, must be processed first) --- \
	# Own it by the invoking operator ($(USER_UID)/$(USER_GID), derived from \
	# ACTUAL_USER), never the effective uid: under sudo make the escalated \
	# shell's id -u is 0, which would create a root-owned user stamp dir. \
	if [ ! -d "$(STAMP_DIR_USER)" ]; then \
			$(VLOG) "📁 Creating STAMP_DIR_USER: $(STAMP_DIR_USER)"; \
			$(run_as_root) install -d -m 0700 -o $(USER_UID) -g $(USER_GID) "$(STAMP_DIR_USER)"; \
	else \
			$(run_as_root) sh -c 'chown "$(USER_UID):$(USER_GID)" "$(STAMP_DIR_USER)" && chmod 700 "$(STAMP_DIR_USER)"'; \
	fi; \
	\
	# --- USER RUNTIME DIR --- \
	if [ ! -d "$(RUNTIME_DIR)" ]; then \
		$(VLOG) "📁 Creating RUNTIME_DIR: $(RUNTIME_DIR)"; \
		install -d -m 0700 -o $(USER_UID) -g $(USER_GID) "$(RUNTIME_DIR)"; \
	else \
		$(run_as_root) sh -c 'chown "$(USER_UID):$(USER_GID)" "$(RUNTIME_DIR)" && chmod 0700 "$(RUNTIME_DIR)"'; \
	fi; \
	}

# --------------------------------------------------------------------
# Bootstrap: Privilege Wrapper + IFC Engines
# --------------------------------------------------------------------

# Debug trace for sudo authentication events (opt-in: SUDO_DEBUG=1).
# Exported so recipe shells and run-as-root.sh see it (a command-line
# `make SUDO_DEBUG=1` alone is not exported by GNU make).
export SUDO_DEBUG ?= 0

# Appends one line per event to $${TMPDIR:-/tmp}/homelab-sudo-debug.log
# and mirrors it to stderr, so the trace interleaves with the password
# prompt in `make -j` output. Records PID/PPID/PPID comm/TTY/TMPDIR so
# a split-password race between two concurrent prompts can be traced to
# its call site. Never logs the password itself.
define SUDO_TRACE
	if [ "$${SUDO_DEBUG:-0}" = "1" ]; then \
		__log="$${TMPDIR:-/tmp}/homelab-sudo-debug.log"; \
		__pid="$$$$"; \
		__ppid="$$(ps -o ppid= -p $$__pid 2>/dev/null | tr -d ' ')"; \
		__line="$$(date -Ins 2>/dev/null || date '+%Y-%m-%dT%H:%M:%S') pid=$$__pid ppid=$${__ppid:-?} ppid_comm=$$(ps -o comm= -p "$${__ppid:-1}" 2>/dev/null | tr -d ' ' || echo '?') tty=$$(ps -o tty= -p $$__pid 2>/dev/null | tr -d ' ' || echo '?') tmpdir='$${TMPDIR:-<unset>}' site=$(1) event=$(2)"; \
		printf '%s\n' "$$__line" >> "$$__log" 2>/dev/null || true; \
		printf 'SUDO-DEBUG %s\n' "$$__line" >&2; \
	fi
endef

# Bootstrap rules cannot use $(run_as_root) yet (they install it), so
# they authenticate directly. Serialize the interactive prompt under
# flock so parallel bootstrap rules do not race on the TTY: the first
# caller runs sudo -v once, the rest hit the warm timestamp cache.
define SUDO_AUTH
	@$(call SUDO_TRACE,SUDO_AUTH:$(1),enter)
	@if sudo -n true 2>/dev/null; then \
		$(call SUDO_TRACE,SUDO_AUTH:$(1),cache-warm); \
	else \
		$(call SUDO_TRACE,SUDO_AUTH:$(1),cache-cold); \
		if command -v flock >/dev/null 2>&1; then \
			flock "$${TMPDIR:-/tmp}/run-as-root.lock" sh -c 'trap "exit 130" INT; trap "exit 143" TERM; if sudo -n true 2>/dev/null; then exit 0; fi; sudo -v </dev/tty 2>/dev/tty'; \
			__rc=$$?; \
			$(call SUDO_TRACE,SUDO_AUTH:$(1),flock-sudo-v-rc=$$__rc); \
			[ $$__rc -eq 0 ]; \
		else \
			sudo -v </dev/tty 2>/dev/tty; \
			__rc=$$?; \
			$(call SUDO_TRACE,SUDO_AUTH:$(1),bare-sudo-v-rc=$$__rc); \
			[ $$__rc -eq 0 ]; \
		fi; \
	fi
endef

# Single authentication gate for parallel entry points (homelab-all).
# Warm the sudo timestamp cache exactly once, under the same flock
# run-as-root.sh uses, before the DAG fans out. Without this, every
# $(run_as_root) caller under -j piles up behind the first prompt and
# a Ctrl-C / wrong password kills the whole batch. Order-only (not a
# normal) prerequisite of the $(run_as_root) file target below, so
# warming the cache gates every recipe without forcing the wrapper to
# be reinstalled on every invocation. No-op when already root or when
# the cache is warm.
.PHONY: sudo-auth
sudo-auth:
	@$(call SUDO_TRACE,sudo-auth,enter)
	@if [ "$$(id -u)" -eq 0 ]; then $(call SUDO_TRACE,sudo-auth,already-root); exit 0; fi; \
	if sudo -n true 2>/dev/null; then $(call SUDO_TRACE,sudo-auth,cache-warm); exit 0; fi; \
	$(call SUDO_TRACE,sudo-auth,cache-cold); \
	if command -v flock >/dev/null 2>&1; then \
		flock "$${TMPDIR:-/tmp}/run-as-root.lock" sh -c 'trap "exit 130" INT; trap "exit 143" TERM; if sudo -n true 2>/dev/null; then exit 0; fi; sudo -v </dev/tty 2>/dev/tty'; \
		__rc=$$?; \
		$(call SUDO_TRACE,sudo-auth,flock-sudo-v-rc=$$__rc); \
		[ $$__rc -eq 0 ]; \
	else \
		sudo -v </dev/tty 2>/dev/tty; \
		__rc=$$?; \
		$(call SUDO_TRACE,sudo-auth,bare-sudo-v-rc=$$__rc); \
		[ $$__rc -eq 0 ]; \
	fi

# 1. Privilege Boundary
# Order-only sudo-auth: every recipe that invokes $(run_as_root)
# declares `| $(run_as_root)`, so warming the timestamp cache here
# gates the whole DAG — not just the homelab-all top-level branches.
$(run_as_root): $(RUN_ROOT_SRC) | sudo-auth
	@$(VLOG) "🚀 Bootstrapping $(run_as_root) ..."
	@$(call SUDO_AUTH,run-as-root-file)
	@sudo -n mkdir -p $(INSTALL_SBIN_PATH)
	@sudo -n install -o $(ROOT_UID) -g $(ROOT_GID) -m 0755 "$<" "$@"

# 2. IFC v3 (single-file engine)
$(INSTALL_FILE_IF_CHANGED): $(IFC_V3_SINGLE_SRC) | sudo-auth
	@$(VLOG) "🚀 Bootstrapping $(INSTALL_FILE_IF_CHANGED) ..."
	@$(call SUDO_AUTH,ifc-single-file)
	@sudo -n mkdir -p $(INSTALL_PATH)
	@sudo -n install -o $(ROOT_UID) -g $(ROOT_GID) -m 0755 "$<" "$@"

# 3. IFC v3 (vector engine)
# Note: no order-only prereq — INSTALL_FILE_IF_CHANGED_V3 is undefined
# elsewhere in the build and the single-file engine (#2 above) carries
# no ordering benefit here.
$(INSTALL_FILES_IF_CHANGED): $(IFC_V3_PLURAL_SRC) | sudo-auth
	@$(VLOG) "🚀 Bootstrapping $(INSTALL_FILES_IF_CHANGED) ..."
	@$(call SUDO_AUTH,ifc-plural-file)
	@sudo -n install -o $(ROOT_UID) -g $(ROOT_GID) -m 0755 "$<" "$@"


# --------------------------------------------------------------------
# IFC Bootstrap Dependency Group
# --------------------------------------------------------------------
BOOTSTRAP_CORE := \
	$(run_as_root) \
	$(INSTALL_FILE_IF_CHANGED) \
	$(INSTALL_FILES_IF_CHANGED)

# --------------------------------------------------------------------
# URL-based IFC Engine
# --------------------------------------------------------------------
$(INSTALL_URL_FILE_IF_CHANGED): $(IFC_V3_URL_SRC) | $(BOOTSTRAP_CORE)
	@$(call install_file,$<,$@,$(ROOT_UID),$(ROOT_GID),0755)

# --------------------------------------------------------------------
# IFC Macro: install_file (strict numeric wrapper)
# --------------------------------------------------------------------
define install_file
	rc=0; \
	$(run_as_root) $(INSTALL_FILE_IF_CHANGED) \
		"" "" "$(1)" \
		"" "" "$(2)" \
		"$(3)" "$(4)" "$(5)" \
		|| rc=$$?; \
	\
	case "$$rc" in \
	$(INSTALL_IF_CHANGED_EXIT_UNCHANGED)|$(INSTALL_IF_CHANGED_EXIT_CHANGED)) \
	;; \
	''|*[!0-9]*) \
	;; \
	*) \
	echo "❌ IFC: Fatal error (exit $$rc) installing $(2)" >&2; \
	exit "$$rc"; \
	;; \
	esac
endef
