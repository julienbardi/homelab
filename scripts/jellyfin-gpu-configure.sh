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

configure_gpu() {
    ct=$1

    [ "$(id -u)" -eq 0 ] || {
        echo "❌ GPU configuration requires root" >&2
        return 2
    }

    for mapping in \
        'root:44:1' \
        'root:993:1' \
        'root:100000:65536'
    do
        grep -Fqx "$mapping" /etc/subgid || {
            echo "❌ Missing subordinate GID: $mapping" >&2
            return 2
        }
    done

    for device in /dev/dri/card0 /dev/dri/renderD128
    do
        [ -c "$device" ] || {
            echo "❌ Missing GPU device: $device" >&2
            return 2
        }
    done

    [ "$(stat -c '%u:%g' /dev/dri/card0)" = '0:44' ] || return 2
    [ "$(stat -c '%u:%g' /dev/dri/renderD128)" = '0:993' ] || return 2

    result=$(perl -MPVE::LXC::Config -e '
        use strict;
        use warnings;

        my $vmid = shift @ARGV;

        my @required = (
            ["lxc.cgroup2.devices.allow", "c 226:* rwm"],
            ["lxc.mount.entry", "/dev/dri dev/dri none bind,optional,create=dir"],
            ["lxc.mount.entry", "/dev/dri/card0 dev/dri/card0 none bind,optional,create=file"],
            ["lxc.mount.entry", "/dev/dri/renderD128 dev/dri/renderD128 none bind,optional,create=file"],
            ["lxc.idmap", "u 0 100000 65536"],
            ["lxc.idmap", "g 0 100000 44"],
            ["lxc.idmap", "g 44 44 1"],
            ["lxc.idmap", "g 45 100045 948"],
            ["lxc.idmap", "g 993 993 1"],
            ["lxc.idmap", "g 994 100994 64542"],
        );

        PVE::LXC::Config->lock_config($vmid, sub {
            my $conf = PVE::LXC::Config->load_config($vmid);

            die "Missing CT configuration\n"
                unless $conf && ref($conf) eq "HASH";

            die "CT must be unprivileged\n"
                unless ($conf->{unprivileged} // 0) eq "1";

            my %required = map {
                ($_->[0] . ": " . $_->[1]) => 1
            } @required;

            my %existing;

            for my $entry (@{$conf->{lxc} // []}) {
                my ($key, $value) = @$entry;
                my $line = "$key: $value";

                $existing{$line}++;

                next unless
                    $key eq "lxc.idmap"
                    || $key eq "lxc.cgroup2.devices.allow"
                    || (
                        $key eq "lxc.mount.entry"
                        && $value =~ m{(?:^|/dev/)dri(?:/| )}
                    );

                die "Conflicting GPU directive: $line\n"
                    unless $required{$line};

                die "Duplicate GPU directive: $line\n"
                    if $existing{$line} > 1;
            }

            my @missing = grep {
                !$existing{$_->[0] . ": " . $_->[1]}
            } @required;

            if (!@missing) {
                print "GPU_CONFIG_UNCHANGED\n";
                return;
            }

            my @existing_idmaps = grep {
                $_->[0] eq "lxc.idmap"
            } @{$conf->{lxc} // []};

            my @missing_idmaps = grep {
                $_->[0] eq "lxc.idmap"
            } @missing;

            die "Incomplete GPU ID mapping; refusing modification\n"
                if @existing_idmaps && @missing_idmaps;

            push @{$conf->{lxc}}, @missing;

            my $serialized =
                PVE::LXC::Config::write_pct_config(
                    "/lxc/$vmid.conf", $conf
                );

            my $validated =
                PVE::LXC::Config::parse_pct_config(
                    "/lxc/$vmid.conf", $serialized, 1
                );

            die "GPU configuration validation failed\n"
                unless $validated && ref($validated) eq "HASH";

            PVE::LXC::Config->write_config($vmid, $validated);

            my $persisted = PVE::LXC::Config->load_config($vmid);

            my %persisted_entries = map {
                ($_->[0] . ": " . $_->[1]) => 1
            } @{$persisted->{lxc} // []};

            for my $entry (@required) {
                my $line = $entry->[0] . ": " . $entry->[1];

                die "GPU persistence failed: $line\n"
                    unless $persisted_entries{$line};
            }

            print "GPU_CONFIG_UPDATED\n";
        });
    ' "$ct") || return 3

    case "$result" in
        GPU_CONFIG_UNCHANGED)
            echo "◽ Jellyfin GPU configuration already converged"
            return 0
            ;;
        GPU_CONFIG_UPDATED)
            :
            ;;
        *)
            echo "❌ Unexpected GPU configuration result: $result" >&2
            return 3
            ;;
    esac

    if pct status "$ct" | grep -q '^status: running$'; then
        echo "🔄 Rebooting Jellyfin CT $ct"

        pct reboot "$ct" || return 3

        attempts=0

        while [ "$attempts" -lt 30 ]; do
            if pct exec "$ct" -- true >/dev/null 2>&1; then
                break
            fi

            sleep 2
            attempts=$((attempts + 1))
        done

        [ "$attempts" -lt 30 ] || {
            echo "❌ CT $ct did not become ready" >&2
            return 3
        }

        expected_uid='0 100000 65536'

        pct exec "$ct" -- cat /proc/self/uid_map |
            awk '{$1=$1; print}' |
            grep -Fqx "$expected_uid" || return 3

        for mapping in \
            '0 100000 44' \
            '44 44 1' \
            '45 100045 948' \
            '993 993 1' \
            '994 100994 64542'
        do
            pct exec "$ct" -- cat /proc/self/gid_map |
                awk '{$1=$1; print}' |
                grep -Fqx "$mapping" || return 3
        done
    fi

    echo "✅ Jellyfin GPU configuration converged"
}

MODE=${1:-}
CT=${2:-}

case "$MODE" in
    verify|plan|configure) ;;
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

if [ "$MODE" = configure ]; then
    configure_gpu "$CT"
    exit $?
fi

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