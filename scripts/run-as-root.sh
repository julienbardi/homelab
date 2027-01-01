#!/usr/bin/env bash
# bin/run-as-root
# --------------------------------------------------------------------
# Privileged escalation wrapper maintaining exact argument isolation.
# --------------------------------------------------------------------
# CONTRACT:
# - Accepts argv tokens, not a single quoted string.
# - Preserves argument boundaries exactly.
# - If already root: exec "$@".
# - If not root: exec sudo -- "$@".
# - This allows commands with arguments, quotes, >, |, &&, ||.
# - In Makefiles, escape operators (\>, \|, \&\&) so they survive parsing.
# --------------------------------------------------------------------
set -euo pipefail

# 1. Require at least one argument (command)
if [ "$#" -eq 0 ]; then
	echo "run-as-root: no command specified" >&2
	exit 64
fi

# 2. Establish fully isolated, deterministic root PATH (eliminates inherited pollution)
ROOT_PATH=
ROOT_PATH="/usr/sbin:/usr/bin:/sbin:/bin"
readonly ROOT_PATH

# 3. Explicit contract-driven environment variable passthrough profile
# Environment variables allowed to pass through sudo
PRESERVE_ENV=
PRESERVE_ENV="$(
  printf "%s," \
    DEBIAN_FRONTEND \
    SRC_ATTIC_CONFIG \
    SRC_ATTIC_SERVICE \
    ATTIC_REF \
    WG_ROOT \
    VERBOSE \
    FORCE_RENDER \
    INSTALL_FILE_IF_CHANGED \
	INSTALL_FILES_IF_CHANGED \
    INSTALL_IF_CHANGED_EXIT_CHANGED \
    INSTALL_IF_CHANGED_EXIT_UNCHANGED \
    INSTALL_IF_CHANGED_EXIT_ERROR \
    HOMELAB_DIR \
    ROUTER_ADDR \
    SSH_USER_ROUTER \
    ROUTER_SSH_PORT \
    ROUTER_IDENTITY \
    SSH_OPTS \
    SOPS_AGE_KEY_FILE \
    SOPS \
    SECRETS_FILE \
    STAMP_DIR_ROOT \
    STAMP_DIR_USER \
    STAMP_SALT \
    YQ \
    DOMAIN \
    SSL_CANONICAL_DIR \
    SSL_CERT_ECC \
    SSL_CHAIN_ECC \
	DNSDIST_CERT \
	DNSDIST_KEY \
	DNSDIST_LAN_IP \
	DNSDIST_ULA_IP \
	UNBOUND_PORT \
	DOH_PORT \
	LAN_SUBNET \
	ULA_PREFIX \
	ROUTER_HOST \
	ROUTER_WG_DIR \
	WG_SUBNETS_MK \
	SSH_AUTH_SOCK \
	SSH_CONTROL_PATH \
	ROUTER_LAN_IFACE \
	NAS_LAN_IFACE \
  | sed 's/,$//'
)"
readonly PRESERVE_ENV

# --------------------------------------------------------------------
# BRANCH A — Already root
# --------------------------------------------------------------------
# Replaces the process image immediately. Sanitizes the execution PATH
# to match root defaults.
# --------------------------------------------------------------------
if [ "$(id -u)" -eq 0 ]; then
	export PATH="$ROOT_PATH"
	exec "$@"
fi

# --------------------------------------------------------------------
# BRANCH B — Escalation via sudo
# --------------------------------------------------------------------
# Replaces the process image using sudo. Preserves designated keys.
# Authentication is serialized: a warm sudo timestamp cache is used
# when available; otherwise the interactive prompt is taken under a
# flock so parallel invocations (make -j) do not race on the TTY.
# The first caller authenticates once; the rest hit the warm cache.
#
# INVARIANT: after authentication, the command is ALWAYS exec'd with
# `sudo -n`. Never fall through to a bare interactive `sudo` after
# `sudo -v`: under make -j a Ctrl-C (or a failed password) kills the
# flock holder, the waiters then re-prompt on the TTY, and the
# surviving recipes die with "sudo: a password is required".
# --------------------------------------------------------------------
if command -v sudo >/dev/null 2>&1; then
	export PATH="$ROOT_PATH"
	if sudo -n true 2>/dev/null; then
		exec sudo -n --preserve-env="$PRESERVE_ENV" -- "$@"
	fi
	if command -v flock >/dev/null 2>&1; then
		exec 9>"${TMPDIR:-/tmp}/run-as-root.lock"
		# If interrupted while waiting for the lock, die with the
		# signal instead of proceeding to a second prompt.
		trap 'exit 130' INT
		trap 'exit 143' TERM
		flock -x 9 || exit 130
		trap - INT TERM
		if sudo -n true 2>/dev/null; then
			exec 9>&-
			exec sudo -n --preserve-env="$PRESERVE_ENV" -- "$@"
		fi
		# sudo prompts on /dev/tty, not stdin: under make -j some
		# recipes get stdin from /dev/null, so test for a controlling
		# terminal instead of [ -t 0 ].
		if [ ! -t 0 ] && ! (exec 8<>/dev/tty) 2>/dev/null; then
			exec 9>&-
			echo "run-as-root: sudo authentication required but no controlling terminal" >&2
			exit 77
		fi
		# Authenticate exactly once, under the lock. On failure
		# (Ctrl-C, wrong password) exit with sudo's status — do
		# NOT fall through to another interactive sudo.
		if ! sudo -v; then
			exec 9>&-
			exit 1
		fi
		exec 9>&-
		exec sudo -n --preserve-env="$PRESERVE_ENV" -- "$@"
	fi
	# No flock available: authenticate once, then exec non-interactively.
	if ! sudo -v; then
		exit 1
	fi
	exec sudo -n --preserve-env="$PRESERVE_ENV" -- "$@"
fi

# --------------------------------------------------------------------
# BRANCH C — No valid escalation path
# --------------------------------------------------------------------
# Reached only if execution is non-privileged and sudo is missing.
# Fallbacks utilizing single-string interpolation ($*) are banned.
# --------------------------------------------------------------------
echo "run-as-root: cannot escalate to root (sudo not found and not running as root)" >&2
exit 69