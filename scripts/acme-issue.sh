#!/bin/sh
# ------------------------------------------------------------------
# scripts/acme-issue.sh
#
# CONTRACT:
# - Maintains two independent certificate lineages:
#     bardi.ch       (RSA-4096, DSM compatibility)
#     bardi.ch_ecc   (ECDSA P-256, canonical homelab certificate)
# - Issuance order is normative: RSA MUST be issued before ECC.
#   acme.sh assigns the bare $DOMAIN directory to the first lineage
#   issued for a domain and key-type-suffixed directories (_ecc,
#   _rsa) to subsequent ones. Issuing ECC first would place ECC in
#   $ACME_HOME/$DOMAIN and RSA in $ACME_HOME/${DOMAIN}_rsa, breaking
#   every path in mk/config.mk and acme-renew.sh (see issue #27).
# - ECC is the canonical homelab certificate
# - RSA exists for DSM compatibility
# - Safe to run repeatedly
# - Validates certificate contracts before any ACME operation
# - Ensures certificate lineages exist and satisfy contract requirements
# - Renewal policy is delegated to acme-renew.sh / acme.sh
# - Refuses silent contract drift
#
# RUNTIME REQUIREMENT:
# - GNU date required for expiry calculations
# ------------------------------------------------------------------

set -eu
# Progress/detail output: suppressed unless VERBOSE=1 (shell-side $(VLOG)).
vlog() {
	if [ "${VERBOSE:-0}" -ge 1 ]; then
		printf '%s\n' "$*"
	fi
}

: "${ACME_HOME:=/var/lib/acme}"
: "${DOMAIN:=bardi.ch}"
: "${LAN_DOMAIN:=lan.${DOMAIN}}"

: "${ACME_BIN:=${ACME_HOME}/acme.sh}"

: "${ACME_LINEAGE_ECC:=${ACME_HOME}/${DOMAIN}_ecc}"
: "${ACME_LINEAGE_RSA:=${ACME_HOME}/${DOMAIN}}"

: "${SSL_CHAIN_ECC:=${ACME_LINEAGE_ECC}/fullchain.cer}"
: "${SSL_KEY_ECC:=${ACME_LINEAGE_ECC}/${DOMAIN}.key}"

: "${SSL_CHAIN_RSA:=${ACME_LINEAGE_RSA}/fullchain.cer}"
: "${SSL_KEY_RSA:=${ACME_LINEAGE_RSA}/${DOMAIN}.key}"

PRIMARY_DOMAIN="$DOMAIN"

ECC_CERT="$SSL_CHAIN_ECC"
ECC_KEY="$SSL_KEY_ECC"

RSA_CERT="$SSL_CHAIN_RSA"
RSA_KEY="$SSL_KEY_RSA"

[ -x "$ACME_BIN" ] || {
 echo "❌ acme.sh missing: $ACME_BIN"
 exit 1
}

command -v openssl >/dev/null 2>&1 || {
 echo "❌ openssl missing"
 exit 1
}

command -v flock >/dev/null 2>&1 || {
 echo "❌ flock missing"
 exit 1
}

date -u -d '1970-01-01 UTC' +%s >/dev/null 2>&1 || {
 echo "❌ GNU date required"
 exit 1
}

LOCKFILE="${ACME_HOME}/acme-issue.lock"

exec 9>"$LOCKFILE"

flock -n 9 || {
 echo "⚠️ ACME issuance already running"
 exit 0
}

# ------------------------------------------------------------------
# Validate certificate contract
#
# Validation checks:
#   - certificate exists
#   - key exists
#   - certificate is readable
#   - certificate is not expired
#   - required SANs are present
#   - certificate and key match
#   - algorithm matches expected type
#
# Renewal eligibility is NOT evaluated here.
# Renewal policy is delegated to acme.sh.
#
# Arguments:
#   $1 cert
#   $2 key
#   $3 ecc|rsa
#   $4 variable prefix (ECC|RSA)
# ------------------------------------------------------------------
validate_cert() {
	cert="$1"
	key="$2"
	alg="$3"
	prefix="$4"

	vlog "🔍 validating $cert"

	[ -f "$cert" ] || {
		echo "⚠️ missing certificate: $cert"
		return 1
	}

	[ -f "$key" ] || {
		echo "⚠️ missing key: $key"
		return 1
	}

	openssl x509 \
		-in "$cert" \
		-noout >/dev/null 2>&1 || {
		echo "⚠️ certificate unreadable"
		return 1
	}

	openssl x509 \
		-checkend 0 \
		-noout \
		-in "$cert" >/dev/null 2>&1 || {
		echo "⚠️ certificate already expired"
		return 1
	}

	sans="$(
		openssl x509 \
			-in "$cert" \
			-noout \
			-ext subjectAltName 2>/dev/null
	)"

	echo "$sans" | grep -F "DNS:${DOMAIN}" >/dev/null || {
	echo "⚠️ missing SAN ${DOMAIN}"
	return 1
	}

	echo "$sans" | grep -F "DNS:*.${DOMAIN}" >/dev/null || {
	echo "⚠️ missing SAN *.${DOMAIN}"
	return 1
	}

	echo "$sans" | grep -F "DNS:*.${LAN_DOMAIN}" >/dev/null || {
	echo "⚠️ missing SAN *.${LAN_DOMAIN}"
	return 1
	}

	cert_pub="$(
		openssl x509 -in "$cert" -pubkey -noout |
		openssl pkey -pubin -outform PEM 2>/dev/null |
		openssl sha256 |
		awk '{print $2}'
	)"

	key_pub="$(
		openssl pkey -in "$key" -pubout -outform PEM 2>/dev/null |
		openssl sha256 |
		awk '{print $2}'
	)"

	[ "$cert_pub" = "$key_pub" ] || {
		echo "⚠️ certificate/key mismatch"
		return 1
	}

	case "$alg" in
		ecc)
			openssl x509 -in "$cert" -text -noout |
			grep -q 'id-ecPublicKey' || {
				echo "⚠️ expected ECC certificate"
				return 1
			}
			;;
		rsa)
			openssl x509 -in "$cert" -text -noout |
			grep -q 'Public-Key: (4096 bit)' || {
				echo "⚠️ expected RSA-4096 certificate"
				return 1
			}
			;;
	esac
	# shellcheck disable=SC2034
	# Variables below are consumed indirectly via eval-generated
	# ECC_* and RSA_* contract variables.
	san_list="$(
		echo "$sans" |
		grep -v '^X509v3' |
		sed 's/^[[:space:]]*//'
	)"
	# shellcheck disable=SC2034
	subject="$(
		openssl x509 -in "$cert" -noout -subject |
		sed 's/^subject=//'
	)"
	# shellcheck disable=SC2034
	issuer="$(
		openssl x509 -in "$cert" -noout -issuer |
		sed 's/^issuer=//'
	)"
	# shellcheck disable=SC2034
	expiry="$(
		openssl x509 -in "$cert" -noout -enddate |
		cut -d= -f2-
	)"
	# shellcheck disable=SC2034
	fingerprint="$(
		openssl x509 \
			-in "$cert" \
			-noout \
			-fingerprint \
			-sha256 |
		cut -d= -f2
	)"
	# shellcheck disable=SC2034
	days_remaining="$(
		exp_epoch=$(
			openssl x509 -in "$cert" -noout -enddate |
			sed 's/^notAfter=//;s/GMT$//'
		)

		now="$(date +%s)"
		# GNU date required
		exp="$(date -u -d "$exp_epoch GMT" +%s)"

		echo $(( (exp - now) / 86400 ))
	)"

	eval "${prefix}_STATUS=OK"
	eval "${prefix}_SANS=\"\$san_list\""
	eval "${prefix}_SUBJECT=\"\$subject\""
	eval "${prefix}_ISSUER=\"\$issuer\""
	eval "${prefix}_EXPIRY=\"\$expiry\""
	eval "${prefix}_DAYS=\"\$days_remaining\""
	eval "${prefix}_FP=\"\$fingerprint\""

	return 0
}

normalize_sans() {
 openssl x509 \
  -in "$1" \
  -noout \
  -ext subjectAltName 2>/dev/null |
 tr ',' '\n' |
 sed 's/^.*DNS:/DNS:/g' |
 grep '^DNS:' |
 sort -u
}

# ------------------------------------------------------------------
# ACME bootstrap
# ------------------------------------------------------------------

if [ "${VERBOSE:-0}" -ge 1 ]; then
	"$ACME_BIN" \
		--set-default-ca \
		--server letsencrypt \
		--home "$ACME_HOME"
else
	"$ACME_BIN" \
		--set-default-ca \
		--server letsencrypt \
		--home "$ACME_HOME" >/dev/null 2>&1
fi

# ------------------------------------------------------------------
# RSA first: acme.sh assigns the bare $DOMAIN directory to the first
# lineage issued for a domain (see header contract). RSA must claim
# $ACME_HOME/$DOMAIN before ECC claims $ACME_HOME/${DOMAIN}_ecc.
# ------------------------------------------------------------------

if ! validate_cert "$RSA_CERT" "$RSA_KEY" rsa RSA; then
	echo "🚀 issuing RSA certificate"

	"$ACME_BIN" \
		--issue \
		--server letsencrypt \
		--dns dns_infomaniak \
		--home "$ACME_HOME" \
		--keylength 4096 \
		-d "$PRIMARY_DOMAIN" \
		-d "*.$PRIMARY_DOMAIN" \
		-d "*.lan.$PRIMARY_DOMAIN"

	echo "🔍 re-validating RSA certificate"
	validate_cert "$RSA_CERT" "$RSA_KEY" rsa RSA;
fi

# ------------------------------------------------------------------
# ECC
# ------------------------------------------------------------------

if ! validate_cert "$ECC_CERT" "$ECC_KEY" ecc ECC; then
	echo "🚀 issuing ECC certificate"

	"$ACME_BIN" \
		--issue \
		--server letsencrypt \
		--dns dns_infomaniak \
		--home "$ACME_HOME" \
		--keylength ec-256 \
		-d "$PRIMARY_DOMAIN" \
		-d "*.$PRIMARY_DOMAIN" \
		-d "*.lan.$PRIMARY_DOMAIN"

	echo "🔍 re-validating ECC certificate"
	validate_cert "$ECC_CERT" "$ECC_KEY" ecc ECC;
fi

# ------------------------------------------------------------------
# Inventory cross-check
# ------------------------------------------------------------------
# On-disk validation alone cannot detect a lineage that acme.sh has
# lost from its inventory (e.g. a restored backup). Require --list
# to show both key types for $DOMAIN, so renewal state is auditable
# against the actual certificates rather than metadata alone.

INVENTORY="$("$ACME_BIN" --list --home "$ACME_HOME" 2>/dev/null || true)"

printf '%s\n' "$INVENTORY" | awk -v d="$PRIMARY_DOMAIN" '
	{ gsub(/"/, "", $2) }
	$1 == d && $2 == "4096" { rsa = 1 }
	$1 == d && $2 == "ec-256" { ecc = 1 }
	END { exit !(rsa && ecc) }
' || {
	echo "❌ acme.sh inventory does not show both RSA-4096 and ec-256 lineages for $PRIMARY_DOMAIN"
	echo "   expected: $ACME_LINEAGE_RSA (4096) and $ACME_LINEAGE_ECC (ec-256)"
	exit 1
}

ecc_sans="$(normalize_sans "$ECC_CERT")"
rsa_sans="$(normalize_sans "$RSA_CERT")"

[ "$ecc_sans" = "$rsa_sans" ] || {
 echo "❌ ECC/RSA SAN mismatch"
 exit 1
}

printf '✅ ECC certificate valid (%s days remaining)\n' "${ECC_DAYS:-0}"

printf '✅ RSA certificate valid (%s days remaining)\n' "${RSA_DAYS:-0}"

	vlog "│"
	vlog "│ ECC issuer ${ECC_ISSUER:-N/A}, ECC subject ${ECC_SUBJECT:-N/A}"
	vlog "│ ECC SANs ${ECC_SANS:-N/A}"
	vlog "│ ECC fingerprint ${ECC_FP:-N/A}"
	vlog "│"
	vlog "│ RSA issuer ${RSA_ISSUER:-N/A}, RSA subject ${RSA_SUBJECT:-N/A}"
	vlog "│ RSA SANs ${RSA_SANS:-N/A}"
	vlog "│ RSA fingerprint ${RSA_FP:-N/A}"

if [ "${VERBOSE:-0}" -ge 1 ]; then
	echo "✅ ACME validation complete"
fi