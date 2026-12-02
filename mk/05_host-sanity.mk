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
