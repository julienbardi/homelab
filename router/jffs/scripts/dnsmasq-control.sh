#!/bin/sh

set -eu

case "${1:-}" in
	mark-changed)
		touch /jffs/homelab_dnsmasq_changed
		;;
	restart-if-changed)
		touch /jffs/dnsmasq-config.ready
		if [ ! -f /jffs/homelab_dnsmasq_changed ]; then
			echo "✅ dnsmasq configuration unchanged — no restart required"
			exit 0
		fi

		echo "🔄 dnsmasq configuration changed — restarting dnsmasq service"
		service restart_dnsmasq
		/jffs/scripts/dnsmasq-ready.sh
		rm -f /jffs/homelab_dnsmasq_changed
		echo "🟢 dnsmasq restarted and answering"
		;;
	converge)
		changed=0
		if [ -f /jffs/homelab_nvram_dirty ]; then
			nvram commit
			changed=1
		fi
		if [ -f /jffs/homelab_dnsmasq_changed ]; then
			changed=1
		fi
		if [ "$changed" -eq 0 ]; then
			echo "✅ No changes — no restarts"
			exit 0
		fi

		touch /jffs/dnsmasq-config.ready
		service restart_dnsmasq
		/jffs/scripts/dnsmasq-ready.sh
		service restart_radvd || true
		rm -f /jffs/homelab_nvram_dirty /jffs/homelab_dnsmasq_changed
		echo "🟢 Router NVRAM and DNS changes applied"
		;;
	*)
		echo "Usage: $0 {mark-changed|restart-if-changed|converge}" >&2
		exit 2
		;;
esac
