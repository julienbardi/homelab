# mk/05_host-sanity.mk

.PHONY: repair-host-after-ro-root

repair-host-after-ro-root:
	@echo "⚠️ Recovering host from RO-root failure mode..."
	@$(run_as_root) mount -o remount,rw /
	@$(run_as_root) mount -o remount,rw /var/log || true
	@$(run_as_root) systemctl restart pve-cluster
	@$(run_as_root) systemctl restart containerd
	@$(run_as_root) systemctl restart docker
	@$(MAKE) --no-print-directory host-sanity


.PHONY: repair-root-rw
repair-root-rw:
	@if findmnt -n -o OPTIONS / | grep -qw rw; then \
		echo "✅ Root filesystem already writable"; \
		exit 0; \
	fi
	@echo "⚠️ Attempting root filesystem remount rw..."
	@$(run_as_root) mount -o remount,rw /
	@findmnt -n -o OPTIONS / | grep -qw rw || { \
		echo "❌ Remount failed"; \
		exit 1; \
	}
	@echo "✅ Root filesystem remounted rw"

.PHONY: host-sanity
host-sanity: \
	verify-root-rw \
	verify-var-log-rw \
	verify-pmxcfs \
	verify-pve-certs \
	verify-containerd \
	verify-docker \
	verify-local-dns \
	verify-critical-units

.PHONY: verify-var-log-rw
verify-var-log-rw:
	@findmnt -n -o OPTIONS /var/log | grep -qw rw || { \
		echo "❌ /var/log is mounted read-only"; \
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
	@$(run_as_root) test -f /etc/pve/storage.cfg || { \
		echo "❌ /etc/pve inaccessible"; \
		exit 1; \
	}
	@$(run_as_root) pvesh get /version >/dev/null || { \
		echo "❌ Proxmox API unavailable"; \
		exit 1; \
	}
	@echo "✅ pmxcfs healthy"

.PHONY: doctor-gh

doctor-gh:
	@echo "🔍 Checking GitHub CLI..."
	@if ! command -v gh >/dev/null 2>&1; then \
		echo "❌ GitHub CLI (gh) is not installed"; \
		echo ""; \
		echo "Required for:"; \
		echo "  - creating pull requests"; \
		echo "  - reviewing CI runs"; \
		echo "  - repository automation"; \
		echo ""; \
		echo "Install with:"; \
		echo "  sudo apt update && sudo apt install gh"; \
		exit 1; \
	fi
	@if ! gh api user >/dev/null 2>&1; then \
		echo "❌ GitHub CLI is not authenticated or token is invalid"; \
		echo ""; \
		echo "Authenticate with:"; \
		echo "  gh auth login"; \
		echo ""; \
		echo "Recommended options:"; \
		echo "  GitHub.com"; \
		echo "  SSH"; \
		echo "  Login with a web browser"; \
		exit 1; \
	fi
	@echo "✅ GitHub CLI authenticated"

# HC-001
# Root filesystem must be writable.
# Violation is considered a P1 infrastructure incident.
# Do not auto-remediate; fail fast and require operator investigation.
.PHONY: verify-root-rw
verify-root-rw:
	@findmnt -n -o OPTIONS / | grep -qw rw || { \
		echo "❌ Root filesystem mounted read-only"; \
		findmnt /; \
		exit 1; \
	}
	@$(run_as_root) touch /.homelab-rw-test || { \
		echo "❌ Root filesystem not writable"; \
		exit 1; \
	}
	@$(run_as_root) rm -f /.homelab-rw-test
	@echo "✅ Root filesystem writable"

.PHONY: verify-containerd
verify-containerd:
	@$(run_as_root) systemctl is-active --quiet containerd || { \
		echo "❌ containerd not running"; \
		$(run_as_root) systemctl is-active containerd || true; \
		exit 1; \
	}
	@echo "✅ containerd active"

.PHONY: verify-docker
verify-docker:
	@$(run_as_root) systemctl is-active --quiet docker || { \
		echo "❌ docker not running"; \
		$(run_as_root) systemctl is-active docker || true; \
		exit 1; \
	}
	@echo "✅ docker active"

.PHONY: verify-critical-units
verify-critical-units:
	@for svc in \
		containerd.service \
		docker.service \
		pve-cluster.service \
		pvedaemon.service \
		pveproxy.service; do \
			if $(run_as_root) systemctl is-failed --quiet "$$svc"; then \
				echo "❌ $$svc failed"; \
				$(run_as_root) systemctl --no-pager --full status "$$svc" || true; \
				exit 1; \
			fi; \
		done; \
		echo "✅ critical units healthy"

.PHONY: verify-local-dns
verify-local-dns:
	@dig +time=2 +tries=1 auth.bardi.ch @127.0.0.1 >/dev/null || { \
		echo "❌ Local DNS zone unhealthy"; \
		exit 1; \
	}
	@echo "✅ Local DNS healthy"


.PHONY: verify-pve-certs
verify-pve-certs:
	@$(run_as_root) test -s /etc/pve/local/pve-ssl.key || { \
		echo "❌ Missing Proxmox SSL key"; \
		exit 1; \
	}
	@echo "✅ Proxmox SSL key present"