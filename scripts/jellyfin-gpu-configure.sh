#!/bin/sh
# Jellyfin GPU passthrough verification
# Configuration changes are deliberately not implemented yet.

set -eu
plan_gpu_config() {
    conf=$1

    [ -r "$conf" ] || {
        echo "❌ Cannot read configuration: $conf" >&2
        return 2
    }

    expected=$(cat <<'EOF'
lxc.cgroup2.devices.allow: c 226:* rwm
lxc.mount.entry: /dev/dri dev/dri none bind,optional,create=dir
lxc.mount.entry: /dev/dri/card0 dev/dri/card0 none bind,optional,create=file
lxc.mount.entry: /dev/dri/renderD128 dev/dri/renderD128 none bind,optional,create=file
lxc.idmap: u 0 100000 65536
lxc.idmap: g 0 100000 44
lxc.idmap: g 44 44 1
lxc.idmap: g 45 100045 948
lxc.idmap: g 993 993 1
lxc.idmap: g 994 100994 64542
EOF
)

    printf '%s\n' "$expected" |
        awk -v conf="$conf" '
            BEGIN {
                while ((getline line < conf) > 0) {
                    if (line ~ /^lxc\.idmap:/ ||
                        line ~ /^lxc\.mount\.entry:/ ||
                        line ~ /^lxc\.cgroup2\.devices\.allow:/) {
                        actual[line]++
                    }
                }
                close(conf)
            }

            {
                expected[$0]++
                order[NR]=$0
            }

            END {
                conflict=0
                missing=0

                for (line in actual) {
                    if (!(line in expected) || actual[line] != 1) {
                        print "CONFLICT: " line
                        conflict=1
                    }
                }

                if (conflict)
                    exit 3

                for (i=1; i<=NR; i++) {
                    line=order[i]

                    if (!(line in actual)) {
                        print "MISSING: " line
                        missing++
                    }
                }

                if (missing)
                    print "REPAIRABLE"
                else
                    print "CONVERGED"
            }
        '
}

MODE=${1:-}
CT=${2:-}

case "$MODE" in
    verify|plan) ;;
    *)
        echo "Usage: $0 verify CTID" >&2
        exit 2
        ;;
esac

case "$CT" in
    ''|*[!0-9]*)
        echo "Invalid CTID" >&2
        exit 2
        ;;
esac

CONF="/etc/pve/lxc/$CT.conf"

if [ "$MODE" = plan ] && [ "$#" -eq 3 ]; then
    CONF=$3
fi

[ -r "$CONF" ] || {
    echo "Missing or unreadable CT configuration: $CONF" >&2
    exit 1
}

if [ "$MODE" = plan ]; then
    plan_gpu_config "$CONF"
    exit $?
fi

for mapping in \
    'root:44:1' \
    'root:993:1' \
    'root:100000:65536'
do
    grep -Fqx "$mapping" /etc/subgid || {
        echo "Missing subordinate GID allocation: $mapping" >&2
        exit 1
    }
done

for device in /dev/dri/card0 /dev/dri/renderD128
do
    [ -c "$device" ] || {
        echo "Missing GPU device: $device" >&2
        exit 1
    }
done

[ "$(stat -c '%u:%g' /dev/dri/card0)" = '0:44' ] || exit 1
[ "$(stat -c '%u:%g' /dev/dri/renderD128)" = '0:993' ] || exit 1

grep -Fqx 'unprivileged: 1' "$CONF" || exit 1

for directive in \
    'lxc.cgroup2.devices.allow: c 226:* rwm' \
    'lxc.mount.entry: /dev/dri dev/dri none bind,optional,create=dir' \
    'lxc.mount.entry: /dev/dri/card0 dev/dri/card0 none bind,optional,create=file' \
    'lxc.mount.entry: /dev/dri/renderD128 dev/dri/renderD128 none bind,optional,create=file' \
    'lxc.idmap: u 0 100000 65536' \
    'lxc.idmap: g 0 100000 44' \
    'lxc.idmap: g 44 44 1' \
    'lxc.idmap: g 45 100045 948' \
    'lxc.idmap: g 993 993 1' \
    'lxc.idmap: g 994 100994 64542'
do
    count=$(grep -Fxc "$directive" "$CONF")

    [ "$count" -eq 1 ] || {
        echo "Missing or duplicate GPU directive: $directive" >&2
        exit 1
    }
done

perl -MPVE::LXC::Config -e '
    local $/;
    my $raw = <STDIN>;
    PVE::LXC::Config::parse_pct_config(
        "/lxc/" . $ARGV[0] . ".conf",
        $raw,
        1
    );
' "$CT" < "$CONF" || exit 1

echo "✅ Jellyfin GPU configuration verified"