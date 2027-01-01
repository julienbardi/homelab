#!/bin/sh
# deps_update.sh — update ONE pinned dependency to its latest upstream
# release, editing the pin (and its SHA256, where one is pinned) in the
# repository. Companion to `make deps-updates` (mk/96_deps_updates.mk),
# which only reports hints.
#
# Usage:
#   scripts/deps_update.sh <dep>            # dry-run: show planned edits
#   DEPS_UPDATE_APPLY=1 DEPS_UPDATE_CONFIRM=<dep> \
#       scripts/deps_update.sh <dep>        # apply the edits
#
# Supported deps (checksum-verified where upstream publishes a
# parseable checksum file; version-only where the installer has no
# checksum to update):
#   go, kopia, headscale, gitleaks   (version + SHA256, upstream file)
#   pandoc, yq, openssh              (version + SHA256, computed by
#                                     downloading the asset — upstream
#                                     publishes no parseable checksum)
#   age, sops, checkmake, caddy, acme.sh, rclone,
#   authentik, crowdsec              (version only)
#   immich                           (major only, version only)
#   jellyfin                         (version only, stable releases
#                                    only; Docker tag verified to
#                                    exist before editing)
#
# Safety:
# - Dry-run by default; apply requires DEPS_UPDATE_APPLY=1 and
#   DEPS_UPDATE_CONFIRM exactly equal to the dep name.
# - Refuses to edit a file with uncommitted changes.
# - Refuses when already up to date, or when the latest version or
#   checksum cannot be fetched/validated (no partial writes).
# - Edits are written via temp file + mv (atomic per file).
# - Never installs, restarts, or commits. Review `git diff` and
#   commit via the PR workflow.
set -eu

DEP="${1:-}"
[ -n "$DEP" ] || { echo "usage: $0 <dep>" >&2; exit 2; }

REPO_ROOT="${REPO_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
APPLY="${DEPS_UPDATE_APPLY:-0}"
CONFIRM="${DEPS_UPDATE_CONFIRM:-}"

die() { echo "❌ $*" >&2; exit 1; }
warn() { echo "⚠️  $*" >&2; }

# --- latest-version fetchers (mirror mk/96_deps_updates.mk) --------

atom_v() { # owner/repo -> first vX.Y.Z token of 2nd <title>
	curl -fsSL --max-time 15 "https://github.com/$1/releases.atom" 2>/dev/null \
		| grep -oE '<title>[^<]+</title>' | sed -n '2p' \
		| grep -oE 'v[0-9][0-9A-Za-z.+-]*' | head -n 1
}

atom_bare() { # owner/repo -> first X.Y[.Z] of 2nd <title>
	curl -fsSL --max-time 15 "https://github.com/$1/releases.atom" 2>/dev/null \
		| grep -oE '<title>[^<]+</title>' | sed -n '2p' \
		| grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -n 1
}

atom_stable_v() { # owner/repo -> first exact vX.Y.Z title (no -rc/-beta)
	curl -fsSL --max-time 15 "https://github.com/$1/releases.atom" 2>/dev/null \
		| grep -oE '<title>[^<]+</title>' \
		| sed -E 's/^<title>([^<]*)<\/title>$/\1/' \
		| grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | head -n 1 || true
}

go_latest() {
	curl -fsSL --max-time 15 https://github.com/golang/go/releases.atom 2>/dev/null \
		| grep -oE '<title>[^<]+</title>' \
		| grep -oE 'go[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 | sed 's/^go//'
}

authentik_latest() {
	curl -fsSL --max-time 15 https://github.com/goauthentik/authentik/releases.atom 2>/dev/null \
		| grep -oE '<title>[^<]+</title>' | sed -n '2p' \
		| grep -oE '[0-9]{4}\.[0-9]+\.[0-9]+' | head -n 1
}

# --- checksum fetchers (verified against upstream formats) ---------

valid_sha256() { case "$1" in *[!0-9a-f]*|'') return 1 ;; esac; [ "${#1}" -eq 64 ]; }

go_sha256() { # bare version -> sha256 from go.dev JSON API
	curl -fsSL --max-time 20 'https://go.dev/dl/?mode=json' 2>/dev/null \
		| awk -v fn="go$1.linux-amd64.tar.gz" '
			/"filename": / { if ($2 ~ fn) found=1 }
			found && /"sha256": / { gsub(/[" ,]/, "", $2); print $2; exit }'
}

checksums_txt_sha256() { # url filename -> sha256 from "<sha256>  <filename>" list
	curl -fsSL --max-time 20 "$1" 2>/dev/null \
		| awk -v fn="$2" '$2 == fn { print $1; exit }'
}

# download_sha256 URL -> sha256 of the downloaded asset, computed
# locally and discarded. For upstreams with no parseable checksum
# file (pandoc, yq, openssh). The hash is only as trustworthy as
# the TLS connection to the upstream; the installers then verify
# the pin against the same upstream asset.
download_sha256() {
	_tmp=$(mktemp) || return 1
	trap 'rm -f "$_tmp"' EXIT HUP INT TERM
	if curl -fsSL --max-time 120 "$1" -o "$_tmp" 2>/dev/null; then
		sha256sum "$_tmp" | awk '{ print $1 }'
	fi
	trap - EXIT HUP INT TERM
	rm -f "$_tmp"
}

# --- pin extraction -------------------------------------------------

# pin_from FILE PREFIX_REGEX -> value after the prefix on the first
# matching line (e.g. PREFIX_REGEX='^GO_MODERN_VERSION[[:space:]]*:= ')
pin_from() {
	grep -E -m 1 "$2" "$1" 2>/dev/null | sed -E "s/^$2(.*)$/\1/" || true
}

# --- edit helpers ---------------------------------------------------

# edit_line FILE PATTERN NEW_LINE: replace the first line matching
# PATTERN (anchored at line start) with NEW_LINE (atomic temp+mv).
# Fails if no line matched.
edit_line() {
	_file="$1"; _pat="$2"; _new="$3"
	_tmp="$_file.deps-update.tmp"
	sed -E "s|^$_pat.*|$_new|" "$_file" > "$_tmp" || { rm -f "$_tmp"; die "sed failed on $_file"; }
	if cmp -s "$_tmp" "$_file"; then
		rm -f "$_tmp"; die "no line matched in $_file (pin format changed?)"
	fi
	mv "$_tmp" "$_file"
}

# edit_image_tag FILE IMAGE_PREFIX NEW_TAG: replace every
# "<IMAGE_PREFIX>:<old>" occurrence. Fails if none matched.
edit_image_tag() {
	_file="$1"; _img="$2"; _tag="$3"
	_tmp="$_file.deps-update.tmp"
	sed -E "s|($_img:)[^[:space:]\"']+|\1$_tag|g" "$_file" > "$_tmp" \
		|| { rm -f "$_tmp"; die "sed failed on $_file"; }
	if cmp -s "$_tmp" "$_file"; then
		rm -f "$_tmp"; die "no $_img tag found in $_file"
	fi
	mv "$_tmp" "$_file"
}

# --- guards ---------------------------------------------------------

require_clean_file() {
	[ -f "$1" ] || die "pin file not found: $1"
	if git -C "$REPO_ROOT" status --porcelain -- "$1" 2>/dev/null | grep -q .; then
		die "$1 has uncommitted changes — commit or stash first"
	fi
}

require_apply_gate() {
	if [ "$APPLY" != "1" ]; then
		echo "ℹ️  dry-run (no files written). To apply:"
		echo "    DEPS_UPDATE_APPLY=1 DEPS_UPDATE_CONFIRM=$DEP make deps-update DEP=$DEP"
		exit 0
	fi
	[ "$CONFIRM" = "$DEP" ] || die "DEPS_UPDATE_CONFIRM must be exactly '$DEP' to apply"
}

norm() { printf '%s' "$1" | sed 's/^v//'; }

# --- per-dep update plans -------------------------------------------
# Each plan sets: FILE, CURRENT, LATEST, and calls plan_edits() which
# prints (dry-run) or performs (apply) the edits. Checksum plans set
# SHA256 and SHA256_PREFIX ("" or "sha256:").

plan_version_only() { # file pattern new-line
	echo "  $1: -> $3"
	if [ "$APPLY" = "1" ]; then edit_line "$1" "$2" "$3"; fi
}

plan_version_and_sha() { # file ver-pattern ver-line sha-pattern sha-line
	echo "  $1: -> $3"
	echo "  $1: -> $5"
	if [ "$APPLY" = "1" ]; then
		edit_line "$1" "$2" "$3"
		edit_line "$1" "$4" "$5"
	fi
}

case "$DEP" in
	go)
		FILE="$REPO_ROOT/mk/20_deps.mk"
		CURRENT=$(pin_from "$FILE" '^GO_MODERN_VERSION[[:space:]]*:= ')
		LATEST=$(go_latest)
		if [ -z "$CURRENT" ] || [ -z "$LATEST" ]; then die "could not determine current/latest go version"; fi
		[ "$(norm "$CURRENT")" = "$(norm "$LATEST")" ] && die "go already up to date ($CURRENT)"
		SHA256=$(go_sha256 "$LATEST")
		valid_sha256 "$SHA256" || die "could not fetch a valid go $LATEST sha256"
		require_clean_file "$FILE"
		echo "⬆️  go: $CURRENT -> $LATEST (sha256 $SHA256)"
		require_apply_gate
		plan_version_and_sha "$FILE" \
			'^GO_MODERN_VERSION[[:space:]]*:=' "GO_MODERN_VERSION := $LATEST" \
			'^GO_SHA256[[:space:]]*:=' "GO_SHA256         := $SHA256" go
		;;
	kopia)
		FILE="$REPO_ROOT/mk/20_deps.mk"
		CURRENT=$(pin_from "$FILE" '^KOPIA_VERSION[[:space:]]*:= ')
		LATEST=$(atom_v kopia/kopia)
		if [ -z "$CURRENT" ] || [ -z "$LATEST" ]; then die "could not determine current/latest kopia version"; fi
		LATEST_BARE=$(norm "$LATEST")
		[ "$(norm "$CURRENT")" = "$LATEST_BARE" ] && die "kopia already up to date ($CURRENT)"
		SHA256=$(checksums_txt_sha256 \
			"https://github.com/kopia/kopia/releases/download/v$LATEST_BARE/checksums.txt" \
			"kopia_${LATEST_BARE}_linux_amd64.deb")
		valid_sha256 "$SHA256" || die "could not fetch a valid kopia $LATEST_BARE sha256"
		require_clean_file "$FILE"
		echo "⬆️  kopia: $CURRENT -> $LATEST_BARE (sha256 $SHA256)"
		require_apply_gate
		plan_version_and_sha "$FILE" \
			'^KOPIA_VERSION[[:space:]]*:=' "KOPIA_VERSION := $LATEST_BARE" \
			'^KOPIA_SHA256[[:space:]]*:=' "KOPIA_SHA256  := $SHA256" kopia
		;;
	headscale)
		FILE="$REPO_ROOT/mk/81_headscale.mk"
		CURRENT=$(pin_from "$FILE" '^HEADSCALE_VERSION[[:space:]]*:= ')
		LATEST=$(atom_stable_v juanfont/headscale)
		if [ -z "$CURRENT" ] || [ -z "$LATEST" ]; then die "could not determine current/latest stable headscale version"; fi
		LATEST_BARE=$(norm "$LATEST")
		[ "$(norm "$CURRENT")" = "$LATEST_BARE" ] && die "headscale already up to date ($CURRENT)"
		SHA256=$(checksums_txt_sha256 \
			"https://github.com/juanfont/headscale/releases/download/$LATEST/checksums.txt" \
			"headscale_${LATEST_BARE}_linux_amd64")
		valid_sha256 "$SHA256" || die "could not fetch a valid headscale $LATEST_BARE sha256"
		require_clean_file "$FILE"
		echo "⬆️  headscale: $CURRENT -> $LATEST_BARE (sha256 $SHA256)"
		require_apply_gate
		plan_version_and_sha "$FILE" \
			'^HEADSCALE_VERSION[[:space:]]*:=' "HEADSCALE_VERSION := $LATEST_BARE" \
			'^HEADSCALE_SHA256[[:space:]]*:=' "HEADSCALE_SHA256 := $SHA256" headscale
		;;
	gitleaks)
		FILE="$REPO_ROOT/mk/config.mk"
		CURRENT=$(pin_from "$FILE" '^GITLEAKS_VERSION[[:space:]]*:= ')
		LATEST=$(atom_v gitleaks/gitleaks)
		if [ -z "$CURRENT" ] || [ -z "$LATEST" ]; then die "could not determine current/latest gitleaks version"; fi
		LATEST_BARE=$(norm "$LATEST")
		[ "$(norm "$CURRENT")" = "$LATEST_BARE" ] && die "gitleaks already up to date ($CURRENT)"
		SHA256=$(checksums_txt_sha256 \
			"https://github.com/gitleaks/gitleaks/releases/download/$LATEST/gitleaks_${LATEST_BARE}_checksums.txt" \
			"gitleaks_${LATEST_BARE}_linux_x64.tar.gz")
		valid_sha256 "$SHA256" || die "could not fetch a valid gitleaks $LATEST_BARE sha256"
		require_clean_file "$FILE"
		echo "⬆️  gitleaks: $CURRENT -> $LATEST_BARE (sha256 $SHA256)"
		require_apply_gate
		plan_version_and_sha "$FILE" \
			'^GITLEAKS_VERSION[[:space:]]*:=' "GITLEAKS_VERSION := $LATEST_BARE" \
			'^GITLEAKS_SHA256[[:space:]]*:=' "GITLEAKS_SHA256 := sha256:$SHA256" gitleaks
		;;
	age)
		FILE="$REPO_ROOT/mk/20_deps.mk"
		CURRENT=$(pin_from "$FILE" '^AGE_VERSION[[:space:]]*:= ')
		LATEST=$(atom_bare FiloSottile/age)
		if [ -z "$CURRENT" ] || [ -z "$LATEST" ]; then die "could not determine current/latest age version"; fi
		[ "$(norm "$CURRENT")" = "$(norm "$LATEST")" ] && die "age already up to date ($CURRENT)"
		require_clean_file "$FILE"
		echo "⬆️  age: $CURRENT -> v$LATEST (go install; no checksum pin)"
		require_apply_gate
		plan_version_only "$FILE" '^AGE_VERSION[[:space:]]*:=' "AGE_VERSION    := v$LATEST" age
		;;
	sops)
		FILE="$REPO_ROOT/mk/20_deps.mk"
		CURRENT=$(pin_from "$FILE" '^SOPS_VERSION[[:space:]]*:= ')
		LATEST=$(atom_v getsops/sops)
		if [ -z "$CURRENT" ] || [ -z "$LATEST" ]; then die "could not determine current/latest sops version"; fi
		[ "$(norm "$CURRENT")" = "$(norm "$LATEST")" ] && die "sops already up to date ($CURRENT)"
		require_clean_file "$FILE"
		echo "⬆️  sops: $CURRENT -> $LATEST (go install; no checksum pin)"
		require_apply_gate
		plan_version_only "$FILE" '^SOPS_VERSION[[:space:]]*:=' "SOPS_VERSION := $LATEST" sops
		;;
	checkmake)
		FILE="$REPO_ROOT/mk/20_deps.mk"
		CURRENT=$(pin_from "$FILE" '^CHECKMAKE_VERSION[[:space:]]*:= ')
		LATEST=$(atom_v checkmake/checkmake)
		if [ -z "$CURRENT" ] || [ -z "$LATEST" ]; then die "could not determine current/latest checkmake version"; fi
		LATEST_BARE=$(norm "$LATEST")
		[ "$(norm "$CURRENT")" = "$LATEST_BARE" ] && die "checkmake already up to date ($CURRENT)"
		require_clean_file "$FILE"
		echo "⬆️  checkmake: $CURRENT -> $LATEST_BARE (go install; no checksum pin)"
		require_apply_gate
		plan_version_only "$FILE" '^CHECKMAKE_VERSION[[:space:]]*:=' "CHECKMAKE_VERSION := $LATEST_BARE" checkmake
		;;
	caddy)
		FILE="$REPO_ROOT/mk/40_nas-caddy.mk"
		CURRENT=$(pin_from "$FILE" '^CADDY_VERSION[[:space:]]*[\?]*= ')
		LATEST=$(atom_v caddyserver/caddy)
		if [ -z "$CURRENT" ] || [ -z "$LATEST" ]; then die "could not determine current/latest caddy version"; fi
		[ "$(norm "$CURRENT")" = "$(norm "$LATEST")" ] && die "caddy already up to date ($CURRENT)"
		require_clean_file "$FILE"
		echo "⬆️  caddy: $CURRENT -> $LATEST (xcaddy build; no checksum pin)"
		require_apply_gate
		plan_version_only "$FILE" '^CADDY_VERSION[[:space:]]*[\?]*=' "CADDY_VERSION ?= $LATEST" caddy
		;;
	acme.sh|acme)
		FILE="$REPO_ROOT/mk/05_bootstrap_acme.mk"
		CURRENT=$(pin_from "$FILE" '^ACME_VERSION[[:space:]]*:= ')
		LATEST=$(atom_bare acmesh-official/acme.sh)
		if [ -z "$CURRENT" ] || [ -z "$LATEST" ]; then die "could not determine current/latest acme.sh version"; fi
		[ "$(norm "$CURRENT")" = "$(norm "$LATEST")" ] && die "acme.sh already up to date ($CURRENT)"
		require_clean_file "$FILE"
		echo "⬆️  acme.sh: $CURRENT -> v$LATEST (git checkout; no checksum pin)"
		require_apply_gate
		plan_version_only "$FILE" '^ACME_VERSION[[:space:]]*:=' "ACME_VERSION := v$LATEST" acme.sh
		;;
	rclone)
		FILE="$REPO_ROOT/mk/86_kopia.mk"
		CURRENT=$(pin_from "$FILE" '^RCLONE_VERSION[[:space:]]*:= ')
		LATEST=$(atom_v rclone/rclone)
		if [ -z "$CURRENT" ] || [ -z "$LATEST" ]; then die "could not determine current/latest rclone version"; fi
		[ "$(norm "$CURRENT")" = "$(norm "$LATEST")" ] && die "rclone already up to date ($CURRENT)"
		require_clean_file "$FILE"
		echo "⬆️  rclone: $CURRENT -> $LATEST (no checksum pin)"
		require_apply_gate
		plan_version_only "$FILE" '^RCLONE_VERSION[[:space:]]*:=' "RCLONE_VERSION := $LATEST" rclone
		;;
	authentik)
		FILE="$REPO_ROOT/authentik/docker-compose.yml"
		CURRENT=$(grep -oE 'ghcr\.io/goauthentik/server:[^[:space:]"]+' "$FILE" 2>/dev/null | head -n 1 | cut -d: -f2- || true)
		LATEST=$(authentik_latest)
		if [ -z "$CURRENT" ] || [ -z "$LATEST" ]; then die "could not determine current/latest authentik version"; fi
		[ "$CURRENT" = "$LATEST" ] && die "authentik already up to date ($CURRENT)"
		require_clean_file "$FILE"
		echo "⬆️  authentik: $CURRENT -> $LATEST (compose image tag)"
		require_apply_gate
		echo "  $FILE: ghcr.io/goauthentik/server:$CURRENT -> ghcr.io/goauthentik/server:$LATEST"
		if [ "$APPLY" = "1" ]; then edit_image_tag "$FILE" 'ghcr.io/goauthentik/server' "$LATEST"; fi
		;;
	crowdsec)
		FILE="$REPO_ROOT/netbird/docker-compose.yml"
		CURRENT=$(grep -oE 'crowdsecurity/crowdsec:[^[:space:]"]+' "$FILE" 2>/dev/null | head -n 1 | cut -d: -f2- || true)
		LATEST=$(atom_v crowdsecurity/crowdsec)
		if [ -z "$CURRENT" ] || [ -z "$LATEST" ]; then die "could not determine current/latest crowdsec version"; fi
		[ "$(norm "$CURRENT")" = "$(norm "$LATEST")" ] && die "crowdsec already up to date ($CURRENT)"
		require_clean_file "$FILE"
		echo "⬆️  crowdsec: $CURRENT -> $LATEST (compose image tag)"
		require_apply_gate
		echo "  $FILE: crowdsecurity/crowdsec:$CURRENT -> crowdsecurity/crowdsec:$LATEST"
		if [ "$APPLY" = "1" ]; then edit_image_tag "$FILE" 'crowdsecurity/crowdsec' "$LATEST"; fi
		;;
	immich)
		FILE="$REPO_ROOT/immich/.env.in"
		CURRENT=$(grep -E '^IMMICH_VERSION=' "$FILE" 2>/dev/null | head -n 1 | cut -d= -f2- || true)
		LATEST=$(atom_v immich-app/immich)
		if [ -z "$CURRENT" ] || [ -z "$LATEST" ]; then die "could not determine current/latest immich version"; fi
		CUR_MAJOR=$(norm "$CURRENT" | cut -d. -f1)
		LAT_MAJOR=$(norm "$LATEST" | cut -d. -f1)
		[ "$CUR_MAJOR" = "$LAT_MAJOR" ] && die "immich already on latest major ($CURRENT)"
		require_clean_file "$FILE"
		echo "⬆️  immich: $CURRENT -> v$LAT_MAJOR (major-only pin; latest release $LATEST)"
		require_apply_gate
		plan_version_only "$FILE" '^IMMICH_VERSION=' "IMMICH_VERSION=v$LAT_MAJOR" immich
		;;
	pandoc)
		FILE="$REPO_ROOT/mk/20_deps.mk"
		CURRENT=$(pin_from "$FILE" '^PANDOC_VERSION[[:space:]]*:= ')
		LATEST=$(atom_bare jgm/pandoc)
		if [ -z "$CURRENT" ] || [ -z "$LATEST" ]; then die "could not determine current/latest pandoc version"; fi
		[ "$(norm "$CURRENT")" = "$(norm "$LATEST")" ] && die "pandoc already up to date ($CURRENT)"
		SHA256=$(download_sha256 "https://github.com/jgm/pandoc/releases/download/$LATEST/pandoc-$LATEST-1-amd64.deb")
		valid_sha256 "$SHA256" || die "could not download pandoc $LATEST to compute sha256"
		require_clean_file "$FILE"
		echo "⬆️  pandoc: $CURRENT -> $LATEST (sha256 computed from download: $SHA256)"
		require_apply_gate
		plan_version_and_sha "$FILE" \
			'^PANDOC_VERSION[[:space:]]*:=' "PANDOC_VERSION := $LATEST" \
			'^PANDOC_SHA256[[:space:]]*:=' "PANDOC_SHA256  := sha256:$SHA256" pandoc
		;;
	yq)
		FILE="$REPO_ROOT/mk/config.mk"
		CURRENT=$(pin_from "$FILE" '^YQ_VERSION[[:space:]]*[\?]*= ')
		LATEST=$(atom_v mikefarah/yq)
		if [ -z "$CURRENT" ] || [ -z "$LATEST" ]; then die "could not determine current/latest yq version"; fi
		[ "$(norm "$CURRENT")" = "$(norm "$LATEST")" ] && die "yq already up to date ($CURRENT)"
		SHA256=$(download_sha256 "https://github.com/mikefarah/yq/releases/download/$LATEST/yq_linux_amd64")
		valid_sha256 "$SHA256" || die "could not download yq $LATEST to compute sha256"
		require_clean_file "$FILE"
		echo "⬆️  yq: $CURRENT -> $LATEST (sha256 computed from download: $SHA256)"
		require_apply_gate
		plan_version_and_sha "$FILE" \
			'^YQ_VERSION[[:space:]]*[\?]*=' "YQ_VERSION ?= $LATEST" \
			'^YQ_SHA256[[:space:]]*[\?]*=' "YQ_SHA256 ?= sha256:$SHA256" yq
		;;
	openssh)
		FILE="$REPO_ROOT/mk/80_openssh9_pi.mk"
		CURRENT=$(pin_from "$FILE" '^OPENSSH9_VERSION[[:space:]]*:= ')
		LATEST=$(curl -fsSL --max-time 15 https://cdn.openbsd.org/pub/OpenBSD/OpenSSH/portable/ 2>/dev/null | grep -oE 'openssh-[0-9]+\.[0-9]+p[0-9]+\.tar\.gz' | sort -Vu | tail -n 1 | sed -e 's/^openssh-//' -e 's/\.tar\.gz$//')
		if [ -z "$CURRENT" ] || [ -z "$LATEST" ]; then die "could not determine current/latest openssh version"; fi
		[ "$(norm "$CURRENT")" = "$(norm "$LATEST")" ] && die "openssh already up to date ($CURRENT)"
		SHA256=$(download_sha256 "https://cdn.openbsd.org/pub/OpenBSD/OpenSSH/portable/openssh-$LATEST.tar.gz")
		valid_sha256 "$SHA256" || die "could not download openssh $LATEST to compute sha256"
		require_clean_file "$FILE"
		echo "⬆️  openssh: $CURRENT -> $LATEST (sha256 computed from download: $SHA256)"
		require_apply_gate
		plan_version_and_sha "$FILE" \
			'^OPENSSH9_VERSION[[:space:]]*:=' "OPENSSH9_VERSION      := $LATEST" \
			'^OPENSSH9_SHA256[[:space:]]*:=' "OPENSSH9_SHA256       := $SHA256" openssh
		;;
	jellyfin)
		FILE="$REPO_ROOT/mk/85_jellyfin.mk"
		CURRENT=$(pin_from "$FILE" '^export JELLYFIN_VERSION[[:space:]]*:= ')
		# Stable releases only: first exact X.Y[.Z] title, no
		# -beta/-rc suffix (mirrors atom_stable_v for bare tags).
		LATEST=$(curl -fsSL --max-time 15 https://github.com/jellyfin/jellyfin/releases.atom 2>/dev/null \
			| grep -oE '<title>[^<]+</title>' \
			| sed -E 's/^<title>([^<]*)<\/title>$/\1/' \
			| grep -E '^[0-9]+\.[0-9]+(\.[0-9]+)?$' | head -n 1 || true)
		if [ -z "$CURRENT" ] || [ -z "$LATEST" ]; then die "could not determine current/latest stable jellyfin version"; fi
		[ "$(norm "$CURRENT")" = "$(norm "$LATEST")" ] && die "jellyfin already up to date ($CURRENT)"
		# The pin is an image tag: verify the tag exists on Docker
		# Hub before editing, so a bad bump fails here, not at pull.
		if ! curl -fsSL --max-time 15 "https://hub.docker.com/v2/repositories/jellyfin/jellyfin/tags/$LATEST" >/dev/null 2>&1; then
			die "Docker tag jellyfin/jellyfin:$LATEST not found on Docker Hub"
		fi
		require_clean_file "$FILE"
		echo "⬆️  jellyfin: $CURRENT -> $LATEST (compose image tag)"
		require_apply_gate
		plan_version_only "$FILE" '^export JELLYFIN_VERSION[[:space:]]*:=' "export JELLYFIN_VERSION := $LATEST" jellyfin
		;;
	*)
		die "unknown dep '$DEP'. Supported: go kopia headscale gitleaks pandoc yq openssh age sops checkmake caddy acme.sh rclone authentik crowdsec immich jellyfin"
		;;
esac

if [ "$APPLY" = "1" ]; then
	echo "✅ Applied. Review before committing:"
	git -C "$REPO_ROOT" diff --stat
	echo "Next: run the dep's install target, then commit via the PR workflow."
fi
