#!/bin/sh
# scripts/jellyfin-media-acl.sh
# -----------------------------------------------------------------------------
# Converge and verify read-only Jellyfin POSIX ACLs on host media directories.
#
# Modes:
#   configure  Repair Jellyfin ACL drift.
#   verify     Detect ACL drift without modifying filesystem state.
#
# Exit codes:
#   0  Success
#   1  ACL drift detected during verification
#   2  Invalid arguments or unsupported environment
#   3  Configuration failure
#
# Requirements:
#   POSIX shell
#   GNU find
#   GNU getfacl
#   GNU setfacl
#   POSIX awk
#   zfs
#
# Verification uses batched ACL retrieval and streaming record validation.
# Configuration preserves existing ACL masks and unrelated ACL entries.
#
# No recursive chmod, chown, or symbolic-link traversal.
# -----------------------------------------------------------------------------

set -eu

VERBOSE=${VERBOSE:-0}

usage() {
    cat >&2 <<'EOF'
Usage:
  jellyfin-media-acl.sh configure --uid UID --dataset DATASET --movies PATH --jam PATH --mp3s PATH
  jellyfin-media-acl.sh verify    --uid UID --dataset DATASET --movies PATH --jam PATH --mp3s PATH
EOF
    exit 2
}

error() {
    printf '❌ %s\n' "$*" >&2
}

info() {
    if [ "${VERBOSE:-0}" -ge 1 ]; then
        printf 'ℹ️ %s\n' "$*"
    fi
}

fail() {
    error "$1"

    if [ "$MODE" = verify ]; then
        printf 'Fix: make jellyfin-media-acl-configure\n' >&2
        exit 1
    fi

    exit 3
}

require_command() {
    command -v "$1" >/dev/null 2>&1 || {
        error "Required command unavailable: $1"
        exit 2
    }
}

validate_path() {
    path=$1

    case "$path" in
        /*) ;;
        *)
            error "Path must be absolute: $path"
            exit 2
            ;;
    esac

    case "$path" in
        *'/../'*|*'/./'*|*'//'*)
            error "Noncanonical path: $path"
            exit 2
            ;;
        */..|*/.|*/)
            error "Noncanonical path: $path"
            exit 2
            ;;
    esac

    [ -d "$path" ] || {
        error "Directory missing: $path"
        exit 2
    }

    [ ! -L "$path" ] || {
        error "Symbolic-link media root forbidden: $path"
        exit 2
    }
}

# -----------------------------------------------------------------------------
# Existing configuration implementation
# -----------------------------------------------------------------------------

acl_entry() {
    file=$1
    entry=$2

    getfacl -cp -- "$file" |
        awk -F: -v wanted="$entry" '
            $0 ~ /^#/ { next }

            {
                line=$0
                sub(/[[:space:]]+#effective:.*/, "", line)

                if (line ~ /^default:/) {
                    prefix="default:"
                    sub(/^default:/, "", line)
                } else {
                    prefix=""
                }

                split(line, fields, ":")

                key=prefix fields[1] ":" fields[2]

                if (key == wanted) {
                    declared=fields[3]
                    effective=declared

                    if ($0 ~ /#effective:/) {
                        effective=$0
                        sub(/^.*#effective:/, "", effective)
                        sub(/[[:space:]].*$/, "", effective)
                    }

                    print declared, effective
                    exit
                }
            }
        '
}

acl_matches() {
    file=$1
    entry=$2
    expected=$3

    result=$(acl_entry "$file" "$entry") || return 1

    [ "${result#* }" = "$expected" ]
}

acl_mask() {
    file=$1
    default=$2

    if [ "$default" = yes ]; then
        wanted='default:mask:'
    else
        wanted='mask:'
    fi

    getfacl -cp -- "$file" |
        awk -v wanted="$wanted" '
            index($0, wanted) == 1 {
                sub(/^.*mask::/, "")
                sub(/[[:space:]].*$/, "")
                print
                exit
            }
        '
}

mask_allows() {
    mask=$1
    requested=$2

    [ -z "$mask" ] && return 0

    case "$requested" in
        r--)
            case "$mask" in
                r??) return 0 ;;
            esac
            ;;
        r-x)
            case "$mask" in
                r?x) return 0 ;;
            esac
            ;;
    esac

    return 1
}

converge_entry() {
    file=$1
    entry=$2
    permissions=$3
    default=$4

    if acl_matches "$file" "$entry" "$permissions"; then
        return 0
    fi

    if [ "$MODE" = verify ]; then
        fail "ACL drift: $file ($entry)"
    fi

    mask=$(acl_mask "$file" "$default") || {
        fail "Cannot inspect ACL mask: $file"
    }

    if ! mask_allows "$mask" "$permissions"; then
        fail "Existing ACL mask restricts requested access: $file"
    fi

    if [ "$default" = yes ]; then
        setfacl -n -m "d:u:${UID_VALUE}:${permissions}" -- "$file" || {
            fail "Cannot configure default ACL: $file"
        }
    else
        setfacl -n -m "u:${UID_VALUE}:${permissions}" -- "$file" || {
            fail "Cannot configure access ACL: $file"
        }
    fi

    acl_matches "$file" "$entry" "$permissions" || {
        fail "ACL verification failed after configuration: $file"
    }

    info "ACL configured: $file ($entry)"
}

process_directory() {
    file=$1

    converge_entry \
        "$file" \
        "user:${UID_VALUE}" \
        "r-x" \
        no

    converge_entry \
        "$file" \
        "default:user:${UID_VALUE}" \
        "r-x" \
        yes
}

# -----------------------------------------------------------------------------
# Shared batched ACL inspection
# -----------------------------------------------------------------------------
# Output: one classification per record, in argument order.
#
# OK             Required effective ACLs are correct
# ACCESS_DRIFT   Access ACL missing or incorrect
# DEFAULT_DRIFT  Default ACL missing or incorrect
# BOTH_DRIFT     Both require correction
#
# Structural failures abort without producing repair instructions.
# -----------------------------------------------------------------------------

inspect_batch() {
    kind=$1
    shift

    [ "$#" -gt 0 ] || return 0

    expected_count=$#

    acl_output=$(getfacl -cpne -- "$@") || {
        error "Batched ACL retrieval failed"
        return 2
    }

    printf '%s\n' "$acl_output" |
        awk \
            -v uid="$UID_VALUE" \
            -v kind="$kind" \
            -v expected="$expected_count" '
            BEGIN {
                RS=""
                FS="\n"

                access_key="user:" uid ":"
                default_key="default:user:" uid ":"

                wanted=(kind == "directory" ? "r-x" : "r--")

                invalid=0
            }

            {
                access_seen=0
                default_seen=0
                owner_seen=0
                group_seen=0
                other_seen=0

                access_drift=0
                default_drift=0
                structural_error=0

                for (i=1; i<=NF; i++) {
                    line=$i

                    if (line ~ /^user::/) owner_seen++
                    if (line ~ /^group::/) group_seen++
                    if (line ~ /^other::/) other_seen++

                    if (index(line, access_key) == 1) {
                        access_seen++

                        effective=line

                        if (index(line, "#effective:") > 0)
                            sub(/^.*#effective:/, "", effective)
                        else
                            sub(/^[^:]*:[^:]*:/, "", effective)

                        sub(/[[:space:]].*$/, "", effective)

                        if (effective != wanted)
                            access_drift=1
                    }

                    if (index(line, default_key) == 1) {
                        default_seen++

                        effective=line

                        if (index(line, "#effective:") > 0)
                            sub(/^.*#effective:/, "", effective)
                        else
                            sub(/^default:user:[^:]*:/, "", effective)

                        sub(/[[:space:]].*$/, "", effective)

                        if (effective != "r-x")
                            default_drift=1
                    }
                }

                if (owner_seen != 1 ||
                    group_seen != 1 ||
                    other_seen != 1)
                    structural_error=1

                if (access_seen > 1 || default_seen > 1)
                    structural_error=1

                if (kind == "file" && default_seen != 0)
                    structural_error=1

                if (structural_error) {
                    invalid=1
                    classification[NR]="INVALID"
                    next
                }

                if (access_seen == 0)
                    access_drift=1

                if (kind == "directory" && default_seen == 0)
                    default_drift=1

                if (access_drift && default_drift)
                    classification[NR]="BOTH_DRIFT"
                else if (access_drift)
                    classification[NR]="ACCESS_DRIFT"
                else if (default_drift)
                    classification[NR]="DEFAULT_DRIFT"
                else
                    classification[NR]="OK"
            }

            END {
                if (NR != expected) {
                    print "ERROR:ACL record count mismatch"
                    exit 2
                }

                if (invalid) {
                    print "ERROR:Malformed ACL record"
                    exit 2
                }

                for (i=1; i<=NR; i++)
                    print classification[i]
            }
        '
}

# -----------------------------------------------------------------------------
# Read-only batch verification
# -----------------------------------------------------------------------------

verify_batch() {
    kind=$1
    shift

    [ "$#" -gt 0 ] || return 0

    result=$(inspect_batch "$kind" "$@") || {
        error "ACL inspection failed"
        exit 1
    }

    old_ifs=$IFS
    IFS='
'

    classification_list=$result

    for path do
        classification=${classification_list%%'
'*}

        case "$classification_list" in
            *'
'*)
                classification_list=${classification_list#*'
'}
                ;;
            *)
                classification_list=
                ;;
        esac

        case "$classification" in
            OK)
                ;;
            ACCESS_DRIFT|DEFAULT_DRIFT|BOTH_DRIFT)
                IFS=$old_ifs
                fail "ACL drift: $path ($classification)"
                ;;
            *)
                IFS=$old_ifs
                error "Invalid ACL classification: $classification"
                exit 1
                ;;
        esac
    done

    IFS=$old_ifs
}

preflight_entry() {
    file=$1
    entry=$2
    permissions=$3
    default=$4

    mask=$(acl_mask "$file" "$default") || {
        error "Cannot inspect ACL mask: $file"
        return 1
    }

    if ! mask_allows "$mask" "$permissions"; then
        error "Existing ACL mask restricts requested access: $file"
        return 1
    fi
}

# -----------------------------------------------------------------------------
# Optimized batch configuration
# -----------------------------------------------------------------------------

configure_batch() {
    kind=$1
    shift

    [ "$#" -gt 0 ] || return 0

    case "$kind" in
        directory)
            access_permissions=r-x
            ;;
        file)
            access_permissions=r--
            ;;
        *)
            error "Invalid ACL object type: $kind"
            exit 3
            ;;
    esac

    result=$(inspect_batch "$kind" "$@") || {
        error "ACL inspection failed; configuration aborted"
        exit 3
    }

    expected_count=$#

    old_ifs=$IFS
    IFS='
'

    # Validate classifications before processing any filesystem object.
    set -- "$@"

    classification_count=0

    for classification in $result; do
        classification_count=$((classification_count + 1))

        case "$classification" in
            OK|ACCESS_DRIFT|DEFAULT_DRIFT|BOTH_DRIFT)
                ;;
            *)
                error "Invalid ACL classification: $classification"
                exit 3
                ;;
        esac
    done

    [ "$classification_count" -eq "$expected_count" ] || {
        error "ACL classification count mismatch"
        exit 3
    }

    # Phase 1: Preflight every drifting entry before modification.
    classification_list=$result

    for path do
        classification=${classification_list%%'
'*}

        case "$classification_list" in
            *'
'*)
                classification_list=${classification_list#*'
'}
                ;;
            *)
                classification_list=
                ;;
        esac

        case "$classification" in
            OK)
                ;;
            ACCESS_DRIFT)
                preflight_entry \
                    "$path" \
                    "user:${UID_VALUE}" \
                    "$access_permissions" \
                    no || exit 3
                ;;
            DEFAULT_DRIFT)
                [ "$kind" = directory ] || {
                    error "Unexpected default ACL drift: $path"
                    exit 3
                }

                preflight_entry \
                    "$path" \
                    "default:user:${UID_VALUE}" \
                    "r-x" \
                    yes || exit 3
                ;;
            BOTH_DRIFT)
                [ "$kind" = directory ] || {
                    error "Unexpected combined ACL drift: $path"
                    exit 3
                }

                preflight_entry \
                    "$path" \
                    "user:${UID_VALUE}" \
                    "r-x" \
                    no || exit 3

                preflight_entry \
                    "$path" \
                    "default:user:${UID_VALUE}" \
                    "r-x" \
                    yes || exit 3
                ;;
        esac
    done

    # Phase 2: Apply repairs only after the entire batch passes preflight.
    classification_list=$result

    for path do
        classification=${classification_list%%'
'*}

        case "$classification_list" in
            *'
'*)
                classification_list=${classification_list#*'
'}
                ;;
            *)
                classification_list=
                ;;
        esac

        case "$classification" in
            OK)
                ;;
            ACCESS_DRIFT)
                converge_entry \
                    "$path" \
                    "user:${UID_VALUE}" \
                    "$access_permissions" \
                    no
                ;;
            DEFAULT_DRIFT)
                converge_entry \
                    "$path" \
                    "default:user:${UID_VALUE}" \
                    "r-x" \
                    yes
                ;;
            BOTH_DRIFT)
                process_directory "$path"
                ;;
        esac
    done

    IFS=$old_ifs
}

# -----------------------------------------------------------------------------
# Worker dispatch
# -----------------------------------------------------------------------------

worker() {
    MODE=$1
    UID_VALUE=$2
    kind=$3

    shift 3

    case "$kind" in
        directory|file) ;;
        *)
            error "Invalid worker type"
            exit 2
            ;;
    esac

    case "$MODE" in
        verify)
            verify_batch "$kind" "$@"
            ;;
        configure)
            configure_batch "$kind" "$@"
            ;;
        *)
            error "Invalid worker mode"
            exit 2
            ;;
    esac
}

# -----------------------------------------------------------------------------
# Internal worker entry point
# -----------------------------------------------------------------------------

if [ "${1:-}" = __worker ]; then
    shift

    [ "$#" -ge 4 ] || usage

    worker "$@"
    exit 0
fi

# -----------------------------------------------------------------------------
# Public command-line interface
# -----------------------------------------------------------------------------

MODE=${1:-}
shift || usage

case "$MODE" in
    configure|verify) ;;
    *) usage ;;
esac

UID_VALUE=
DATASET=
MOVIES=
JAM=
MP3S=

while [ "$#" -gt 0 ]; do
    case "$1" in
        --uid)
            [ "$#" -ge 2 ] || usage
            UID_VALUE=$2
            shift 2
            ;;
        --dataset)
            [ "$#" -ge 2 ] || usage
            DATASET=$2
            shift 2
            ;;
        --movies)
            [ "$#" -ge 2 ] || usage
            MOVIES=$2
            shift 2
            ;;
        --jam)
            [ "$#" -ge 2 ] || usage
            JAM=$2
            shift 2
            ;;
        --mp3s)
            [ "$#" -ge 2 ] || usage
            MP3S=$2
            shift 2
            ;;
        *)
            usage
            ;;
    esac
done

[ -n "$UID_VALUE" ] || usage
[ -n "$DATASET" ] || usage
[ -n "$MOVIES" ] || usage
[ -n "$JAM" ] || usage
[ -n "$MP3S" ] || usage

case "$UID_VALUE" in
    *[!0-9]*|'')
        error "UID must be numeric"
        exit 2
        ;;
esac

[ "$UID_VALUE" -gt 0 ] || {
    error "UID must be greater than zero"
    exit 2
}

case "$DATASET" in
    -*|'')
        error "Invalid dataset name"
        exit 2
        ;;
esac

case "${VERBOSE:-0}" in
    *[!0-9]*|'')
        error "VERBOSE must be numeric"
        exit 2
        ;;
esac

require_command zfs
require_command find
require_command getfacl
require_command setfacl
require_command awk
require_command df
require_command id

if [ "$MODE" = configure ]; then
    [ "$(id -u)" -eq 0 ] || {
        error "Configure mode requires root"
        exit 2
    }
fi

# -----------------------------------------------------------------------------
# Dataset validation
# -----------------------------------------------------------------------------

ACLTYPE=$(zfs get -H -o value acltype "$DATASET") || {
    error "Cannot inspect dataset: $DATASET"
    exit 2
}

case "$ACLTYPE" in
    posix|posixacl) ;;
    *)
        error "POSIX ACLs are not enabled on $DATASET"
        exit 2
        ;;
esac

XATTR=$(zfs get -H -o value xattr "$DATASET") || {
    error "Cannot inspect xattr configuration"
    exit 2
}

[ "$XATTR" = sa ] || {
    error "Expected xattr=sa on $DATASET"
    exit 2
}

MOUNTPOINT=$(zfs get -H -o value mountpoint "$DATASET") || {
    error "Cannot determine dataset mountpoint"
    exit 2
}

validate_path "$MOUNTPOINT"
validate_path "$MOVIES"
validate_path "$JAM"
validate_path "$MP3S"

for path in "$MOVIES" "$JAM" "$MP3S"; do
    case "$path" in
        "$MOUNTPOINT"/*) ;;
        *)
            error "Media path outside dataset mountpoint: $path"
            exit 2
            ;;
    esac

    actual_dataset=$(
        df -P "$path" |
            awk 'NR==2 { print $1 }'
    ) || {
        error "Cannot inspect filesystem: $path"
        exit 2
    }

    [ "$actual_dataset" = "$DATASET" ] || {
        error "Media path is not on expected dataset: $path"
        exit 2
    }
done

# -----------------------------------------------------------------------------
# Locate installed executable
# -----------------------------------------------------------------------------

SCRIPT=$0

case "$SCRIPT" in
    /*) ;;
    *)
        SCRIPT=$(pwd)/"$SCRIPT"
        ;;
esac

[ -f "$SCRIPT" ] || {
    error "Cannot locate script: $SCRIPT"
    exit 2
}

info "Jellyfin media ACL mode: $MODE"
info "Dataset: $DATASET"
info "UID: $UID_VALUE"

# -----------------------------------------------------------------------------
# Traverse media trees
# -----------------------------------------------------------------------------

for root in "$MOVIES" "$JAM" "$MP3S"; do
    info "Processing: $root"

    find -P "$root" -type d \
        -exec sh "$SCRIPT" __worker "$MODE" "$UID_VALUE" directory {} + ||
        exit 1

    find -P "$root" -type f \
        -exec sh "$SCRIPT" __worker "$MODE" "$UID_VALUE" file {} + ||
        exit 1

    info "Completed: $root"
done

if [ "$VERBOSE" -ge 1 ]; then
    printf '✅ Jellyfin media ACL %s complete\n' "$MODE"
fi

exit 0