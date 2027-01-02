#!/bin/bash
# ============================================================
# common.sh — shared primitives for homelab scripts
#
# This file defines:
#   - secure environment loading
#   - deterministic logging
#   - privilege‑correct root escalation
#   - idempotent rule insertion
#   - certificate‑deployment helpers
#
# All helpers here must remain:
#   - side‑effect minimal
#   - privilege‑bounded
#   - reproducible
#   - safe under sudo and non‑sudo execution
# ============================================================

set -euo pipefail

# Prevent double‑loading when sourced multiple times
[[ -n "${_HOMELAB_COMMON_SH_LOADED:-}" ]] && return
readonly _HOMELAB_COMMON_SH_LOADED=1

# ============================================================
# 1. Secure environment loading (operator‑based trust model)
# ============================================================

: "${HOMELAB_ROOT:=/tank/julie/src/homelab}"

HOMELAB_ENV="${HOMELAB_ROOT}/config/homelab.env"

# Trusted users: root + operators
TRUSTED_USERS=("root" "julie" "leona")

if [[ -f "$HOMELAB_ENV" ]]; then
	_env_owner_uid=$(stat -c "%u" "$HOMELAB_ENV")
	_env_group_gid=$(stat -c "%g" "$HOMELAB_ENV")
	_env_mode=$(stat -c "%a" "$HOMELAB_ENV")

	# Extract octal digits
	_env_o=${_env_mode:0:1}
	_env_g=${_env_mode:1:1}
	_env_t=${_env_mode:2:1}

	# Resolve trusted user UIDs
	TRUSTED_UIDS=()
	for u in "${TRUSTED_USERS[@]}"; do
		uid=$(id -u "$u" 2>/dev/null || true)
		[[ -n "$uid" ]] && TRUSTED_UIDS+=("$uid")
	done

	# Check owner trust
	owner_trusted=false
	for uid in "${TRUSTED_UIDS[@]}"; do
		[[ "$_env_owner_uid" == "$uid" ]] && owner_trusted=true
	done

	# Check group trust (any trusted user in that group)
	group_trusted=false
	for u in "${TRUSTED_USERS[@]}"; do
		id -G "$u" 2>/dev/null | tr ' ' '\n' | grep -qx "$_env_group_gid" && group_trusted=true
	done

	if ! $owner_trusted && ! $group_trusted; then
		echo "[common.sh] WARNING: $HOMELAB_ENV owner/group untrusted — skipping source" >&2

	elif (( _env_t >= 2 )); then
		echo "[common.sh] WARNING: $HOMELAB_ENV world-writable ($_env_mode) — skipping source" >&2

	elif (( _env_g >= 2 )) && ! $group_trusted; then
		echo "[common.sh] WARNING: $HOMELAB_ENV group-writable by untrusted group ($_env_mode) — skipping source" >&2

	else
		# Safe to load
		_saved_path="$PATH"
		set -a
		# shellcheck disable=SC1090
		source "$HOMELAB_ENV"
		set +a
		PATH="$_saved_path"
		unset _saved_path
	fi

	unset _env_owner_uid _env_group_gid _env_mode _env_o _env_g _env_t
fi

export ACME_HOME
export SSL_CERT_ECC SSL_CHAIN_ECC SSL_KEY_ECC

# ============================================================
# 2. Derived defaults
# ============================================================

# Canonical stamp/state root (mirrors mk/config.mk STAMP_DIR_ROOT).
# Repo-relative so scripts never depend on $HOME (systemd units
# run without HOME; relying on it breaks set -u).
: "${STAMP_DIR_ROOT:=${HOMELAB_ROOT}/.state/stamps}"
export STAMP_DIR_ROOT

# Router SSH helper (only set if not already defined)
: "${ROUTER_SSH:=ssh -p${ROUTER_SSH_PORT:-2222} ${ROUTER_HOST:-}}"
export ROUTER_SSH

# SCRIPT_NAME:
#   - If user sets SCRIPT_NAME="", logging becomes minimalist
#   - If unset, derive from BASH_SOURCE (correct for sourced scripts)
if [ "${SCRIPT_NAME+set}" != "set" ]; then
	SCRIPT_NAME="$(basename "${BASH_SOURCE[0]}" .sh)"
fi

# Exit code used by IFCv3 to signal "changed"
export INSTALL_IF_CHANGED_EXIT_CHANGED=3

# Path to IFCv3 installer (vectorized v2 wrapper depends on this)
: "${INSTALL_FILE_IF_CHANGED:=/usr/local/bin/install_file_if_changed_v3.sh}"

export INSTALL_FILE_IF_CHANGED

# ============================================================
# 3. Logging + privilege helpers
# ============================================================

log() {
	# Minimalist mode: SCRIPT_NAME=""
	if [ "${SCRIPT_NAME+set}" = "set" ] && [ -z "$SCRIPT_NAME" ]; then
		printf "%s\n" "$*" >&2
	else
		printf "[%s] %s\n" "${SCRIPT_NAME:-$(basename "$0" .sh)}" "$*" >&2
	fi

	# Optional syslog integration
	command -v logger >/dev/null 2>&1 && \
		logger -t homelab "${SCRIPT_NAME:-${0##*/}}: $*"
}
# Progress/detail output: suppressed unless VERBOSE=1 (shell-side $(VLOG)).
# Verdicts (✅/❌/⚠️) stay on unconditional log().
vlog() {
	if [ "${VERBOSE:-0}" -ge 1 ]; then
		log "$@"
	fi
}

# SUDO_DEBUG trace for sudo authentication events (opt-in: SUDO_DEBUG=1),
# mirroring scripts/run-as-root.sh. Appends to
# ${TMPDIR:-/tmp}/homelab-sudo-debug.log and mirrors to stderr. Never
# logs the password itself.
_sudo_trace_common() {
	if [ "${SUDO_DEBUG:-0}" != "1" ]; then
		return 0
	fi
	__log="${TMPDIR:-/tmp}/homelab-sudo-debug.log"
	__ppid="$(ps -o ppid= -p "$$" 2>/dev/null | tr -d ' ' || echo '?')"
	__line="$(date -Ins 2>/dev/null || date '+%Y-%m-%dT%H:%M:%S') pid=$$ ppid=${__ppid:-?} ppid_comm=$(ps -o comm= -p "${__ppid:-1}" 2>/dev/null | tr -d ' ' || echo '?') tty=$(ps -o tty= -p "$$" 2>/dev/null | tr -d ' ' || echo '?') tmpdir='${TMPDIR:-<unset>}' site=common.sh event=$1 cmd=${*:-}"
	printf '%s\n' "$__line" >> "$__log" 2>/dev/null || true
	printf 'SUDO-DEBUG %s\n' "$__line" >&2
}

# Privilege boundary:
#   - If already root, run directly
#   - Otherwise escalate via sudo, serializing the interactive
#     prompt under flock so parallel callers do not race on the TTY.
#     INVARIANT (mirrors scripts/run-as-root.sh): after authentication
#     the command is ALWAYS run with `sudo -n`. Never fall through
#     to a bare interactive `sudo` after `sudo -v` — under make -j a
#     Ctrl-C / wrong password kills the flock holder and the waiters
#     re-prompt on the TTY, splitting the typed password between two
#     sudo instances (PAM "current password is not correct").
#     The flock is held on fd 9 with INT/TERM traps installed while
#     waiting, so a signal kills this waiter instead of letting it
#     proceed to a second prompt; the cache is re-checked under the
#     lock before prompting, and a failed `sudo -v` returns without
#     re-prompting. (The previous `flock lock sh -c 'sudo -n || sudo -v'`
#     form had no traps and no no-tty guard.)
run_as_root() {
	if [[ $EUID -eq 0 ]]; then
		"$@"
	elif sudo -n true 2>/dev/null; then
		sudo -n -- "$@"
	elif command -v flock >/dev/null 2>&1; then
		_sudo_trace_common "cache-cold" "$@"
		exec 9>"${TMPDIR:-/tmp}/run-as-root.lock"
		trap 'exit 130' INT
		trap 'exit 143' TERM
		if ! flock -x 9; then
			exec 9>&-
			trap - INT TERM
			return 1
		fi
		trap - INT TERM
		if sudo -n true 2>/dev/null; then
			_sudo_trace_common "cache-warm-under-lock" "$@"
			exec 9>&-
			sudo -n -- "$@"
			return
		fi
		# sudo prompts on /dev/tty, not stdin: test for a controlling
		# terminal instead of [ -t 0 ].
		if [ ! -t 0 ] && ! (exec 8<>/dev/tty) 2>/dev/null; then
			_sudo_trace_common "no-controlling-tty" "$@"
			exec 9>&-
			echo "run_as_root: sudo authentication required but no controlling terminal" >&2
			return 77
		fi
		_sudo_trace_common "prompting-sudo-v" "$@"
		if ! sudo -v; then
			_sudo_trace_common "sudo-v-failed" "$@"
			exec 9>&-
			return 1
		fi
		_sudo_trace_common "sudo-v-ok" "$@"
		exec 9>&-
		sudo -n -- "$@"
	else
		_sudo_trace_common "cache-cold-no-flock" "$@"
		if ! sudo -v; then
			_sudo_trace_common "sudo-v-failed-no-flock" "$@"
			return 1
		fi
		_sudo_trace_common "sudo-v-ok-no-flock" "$@"
		sudo -n -- "$@"
	fi
}

# Idempotent rule insertion:
#   - Uses iptables/nftables -C to check before inserting
ensure_rule() {
	local cmd="$1"; shift
	local args=("$@")
	if "$cmd" -C "${args[@]}" 2>/dev/null; then
		log "Rule already present: $cmd ${args[*]}"
	else
		"$cmd" "${args[@]}"
		log "Rule added: $cmd ${args[*]}"
	fi
}

# ============================================================
# 4. Certificate‑deployment helpers
# ============================================================

install_files_if_changed_v3() {
    local -n _changed_ref="$1"
    shift

    while [ "$#" -ge 9 ]; do

        if "$INSTALL_FILE_IF_CHANGED" -q \
            "$1" "$2" "$3" "$4" "$5" "$6" "$7" "$8" "$9"
        then
            ret=0
        else
            ret=$?
        fi

        case "$ret" in
            0)
                ;;
            3)
                _changed_ref=1
                ;;
            *)
                return "$ret"
                ;;
        esac

        shift 9
    done

    return 0
}

# Require file exists and is non‑empty
require_file() {
	[[ -s "$1" ]] || { log "❌ missing file: $1"; exit 1; }
}

# Reload service with correct fallback order:
#   1. caddy reload (only for caddy)
#   2. systemctl reload
#   3. systemctl restart
reload_service() {
	local svc="$1"
	local config="$2"
	local output

	if [[ "$svc" == "caddy" ]]; then
		if output=$(run_as_root timeout 10 caddy reload --config "${config}" --force 2>&1); then
			vlog "$output"
			log "${svc} reloaded via caddy CLI"
			return 0
		fi
		[[ -z "$output" ]] || printf '%s\n' "$output" >&2
		log "${svc} caddy CLI reload failed, falling back to systemctl..."
	fi

	if run_as_root timeout 10 systemctl reload "${svc}"; then
		log "${svc} reloaded via systemctl"
		return 0
	fi

	log "${svc} reload unsupported — restarting"

	if run_as_root timeout 10 systemctl restart "${svc}"; then
		log "${svc} restarted via systemctl"
		return 0
	fi

	log "❌ ${svc} reload/restart failed completely"
	return 1
}

# Require a binary to exist in PATH
require_bin() {
	local bin="$1"
	local reason="${2:-Required for operation}"
	if ! command -v "${bin}" >/dev/null 2>&1; then
		log "❌ binary missing: ${bin} (${reason})"
		log "ℹ️ ➡️ Fix with: make prereqs"
		exit 1
	fi
}

# ============================================================
# 5. Reconciliation-style output helpers
# ============================================================

if [ -t 1 ]; then
    CLR_RESET="$(printf '\033[0m')"
    CLR_BOLD="$(printf '\033[1m')"
    CLR_GREEN="$(printf '\033[32m')"
    CLR_BLUE="$(printf '\033[34m')"
    CLR_YELLOW="$(printf '\033[33m')"
    CLR_RED="$(printf '\033[31m')"
    CLR_CYAN="$(printf '\033[36m')"
    INTERACTIVE=1
else
    CLR_RESET=""
    CLR_BOLD=""
    CLR_GREEN=""
    CLR_BLUE=""
    CLR_YELLOW=""
    CLR_RED=""
    CLR_CYAN=""
    INTERACTIVE=0
fi

RECON_CREATED=0
RECON_MODIFIED=0
RECON_UNCHANGED=0

recon_banner() {
    echo
    printf "%b%s%b\n" \
        "$CLR_BOLD" \
        "$1" \
        "$CLR_RESET"

    printf "%b%s%b\n" \
        "$CLR_CYAN" \
        "────────────────────────────────────────────────────────" \
        "$CLR_RESET"
}

recon_check() {
    if [ "$INTERACTIVE" -eq 1 ] && [ "${VERBOSE:-0}" -ge 1 ]; then
        printf "%b⠋%b %-18s\r" \
            "$CLR_BLUE" \
            "$CLR_RESET" \
            "$1"
    fi
}

recon_verified() {
    RECON_UNCHANGED=$((RECON_UNCHANGED + 1))

    printf "%b✅%b  %-10s %-18s %s\n" \
        "$CLR_GREEN" \
        "$CLR_RESET" \
        "Verified" \
        "$1" \
        "$2"
}

recon_created() {
    RECON_CREATED=$((RECON_CREATED + 1))

    printf "%b✅%b  %-10s %-18s %s\n" \
        "$CLR_GREEN" \
        "$CLR_RESET" \
        "Created" \
        "$1" \
        "$2"
}

recon_updated() {
    RECON_MODIFIED=$((RECON_MODIFIED + 1))

    printf "%b↻%b  %-10s %-18s %s\n" \
        "$CLR_BLUE" \
        "$CLR_RESET" \
        "Updated" \
        "$1" \
        "$2"
}

recon_warning() {
    printf "%b⚠%b  %-10s %s\n" \
        "$CLR_YELLOW" \
        "$CLR_RESET" \
        "Warning" \
        "$1"
}

recon_error() {
    printf "%b✖%b  %-10s %s\n" \
        "$CLR_RED" \
        "$CLR_RESET" \
        "Error" \
        "$1"
}

recon_success() {
    printf "%b✅%b  %s\n" \
        "$CLR_GREEN" \
        "$CLR_RESET" \
        "$1"
}

recon_summary() {
    echo

    printf "%b%s%b\n" \
        "$CLR_CYAN" \
        "────────────────────────────────────────────────────────" \
        "$CLR_RESET"

    echo

    printf "%b[+]%b Configuration summary\n" \
        "$CLR_BLUE" \
        "$CLR_RESET"

    echo

    printf "    Created:    %d\n" "$RECON_CREATED"
    printf "    Modified:   %d\n" "$RECON_MODIFIED"
    printf "    Unchanged:  %d\n" "$RECON_UNCHANGED"

    echo
}
