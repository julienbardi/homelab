# mk/05_host-sanity.mk

.PHONY: host-sanity
host-sanity: verify-var-log-rw verify-pmxcfs

.PHONY: verify-var-log-rw
verify-var-log-rw:
	@findmnt -n -o OPTIONS /var/log | grep -qw rw || { \
		echo "🔧 /var/log is mounted read-only; attempting remount"; \
		$(run_as_root) mount -o remount,rw /var/log || exit 1; \
	}
	@findmnt -n -o OPTIONS /var/log | grep -qw rw || { \
		echo "❌ /var/log still mounted read-only"; \
		findmnt /var/log; \
		exit 1; \
	}
	@$(run_as_root) touch /var/log/.homelab-write-test || { \
		echo "❌ /var/log is not writable"; \
		exit 1; \
	}
	@$(run_as_root) rm -f /var/log/.homelab-write-test
	@echo "✅ /var/log writable"

.PHONY: verify-pmxcfs
verify-pmxcfs:
	@$(run_as_root) mount | grep -q '/etc/pve' || { \
		echo "❌ /etc/pve not mounted"; \
		exit 1; \
	}
	@$(run_as_root) test -f /etc/pve/storage.cfg || { \
		echo "❌ /etc/pve inaccessible"; \
		exit 1; \
	}
	@$(run_as_root) pvesh get /version >/dev/null || { \
		echo "❌ Proxmox API unavailable"; \
		exit 1; \
	}
	@echo "✅ pmxcfs healthy"