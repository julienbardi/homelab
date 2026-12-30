# mk/05_host-sanity.mk

.PHONY: repair-host-after-ro-root
repair-host-after-ro-root: $(run_as_root)
	@echo "⚠️ Recovering host from RO-root failure mode..."
	@$(run_as_root) mount -o remount,rw /
	@$(run_as_root) mount -o remount,rw /var/log || true
	@$(run_as_root) systemctl restart pve-cluster
	@$(run_as_root) systemctl restart pvestatd
	@$(run_as_root) systemctl restart pveproxy
	@$(run_as_root) systemctl restart containerd
	@$(run_as_root) systemctl restart docker
	@echo "✅ Recovery actions completed"

# Read-only umbrella: every prerequisite is a verify-* target. The
# write-probe exceptions (verify-root-rw, verify-var-log-rw) are
# documented in scripts/check-read-only.py. Converge prerequisites
# (journald-persistent-configure, deploy-unbound) are separate targets.
.PHONY: host-sanity
host-sanity: \
	verify-root-rw \
	verify-boot-rw \
	verify-e2scrub \
	verify-var-log-rw \
	verify-journald-persistent \
	verify-pmxcfs \
	verify-pve-certs \
	verify-containerd \
	verify-docker \
	verify-local-dns \
	verify-critical-units \
	verify-fleet-automaint \
	verify-lvm-headroom \
	verify-root-space

.PHONY: verify-var-log-rw
verify-var-log-rw: | $(run_as_root)
	@findmnt -n -o OPTIONS /var/log | grep -qw rw || { \
		echo "❌ /var/log is mounted read-only"; \
		echo "Recovery: make repair-host-after-ro-root"; \
		findmnt /var/log; \
		exit 1; \
	}
	@$(run_as_root) touch /var/log/.homelab-write-test || { \
		echo "❌ /var/log is not writable"; \
		exit 1; \
	}
	@$(run_as_root) rm -f /var/log/.homelab-write-test
	@$(VLOG) "✅ /var/log writable"

.PHONY: verify-pmxcfs
verify-pmxcfs: | $(run_as_root)
	@$(run_as_root) test -f /etc/pve/storage.cfg || { \
		echo "❌ /etc/pve inaccessible"; \
		exit 1; \
	}
	@$(run_as_root) pvesh get /version >/dev/null || { \
		echo "❌ Proxmox API unavailable"; \
		exit 1; \
	}
	@$(VLOG) "✅ pmxcfs healthy"

.PHONY: doctor-gh

doctor-gh:
	@$(VLOG) "🔍 Checking GitHub CLI..."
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
	@$(VLOG) "✅ GitHub CLI authenticated"

# HC-001
# Root filesystem must be writable.
# Violation is considered a P1 infrastructure incident.
# Detection:
#     verify-root-rw
# Recovery:
#     repair-host-after-ro-root
# Root cause (resolved 2026-12-17): the initramfs->systemd remount handoff
# never flipped / from the kernel's initial ro mount; fixed by adding
# explicit `rw` to the kernel cmdline. Guarded by verify-boot-rw (HC-003).
.PHONY: verify-root-rw
verify-root-rw: | $(run_as_root)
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
	@$(VLOG) "✅ Root filesystem writable"

.PHONY: verify-containerd
verify-containerd: | $(run_as_root)
	@$(run_as_root) systemctl is-active --quiet containerd || { \
		echo "❌ containerd not running"; \
		$(run_as_root) systemctl is-active containerd || true; \
		exit 1; \
	}
	@$(VLOG) "✅ containerd active"

.PHONY: verify-docker
verify-docker: | $(run_as_root)
	@$(run_as_root) systemctl is-active --quiet docker || { \
		echo "❌ docker not running"; \
		$(run_as_root) systemctl is-active docker || true; \
		exit 1; \
	}
	@$(VLOG) "✅ docker active"

.PHONY: verify-critical-units
verify-critical-units: | $(run_as_root)
	@for svc in \
		containerd.service \
		docker.service \
		pve-cluster.service \
		pvedaemon.service \
		pvestatd.service \
		pveproxy.service \
		homelab-nft.service \
		homelab-infomaniak-ddns.service \
		unattended-upgrades.service \
		router-prefix-watchdog.service; do \
			if $(run_as_root) systemctl is-enabled --quiet "$$svc" 2>/dev/null || \
			   $(run_as_root) systemctl list-unit-files "$$svc" --no-legend 2>/dev/null | grep -q .; then \
				if $(run_as_root) systemctl is-failed --quiet "$$svc"; then \
					echo "❌ $$svc failed"; \
					$(run_as_root) systemctl --no-pager --full status "$$svc" || true; \
					exit 1; \
				fi; \
			fi; \
		done; \
	$(VLOG) "✅ critical units healthy"

.PHONY: verify-local-dns
# Query the unbound backend directly (port $(UNBOUND_PORT)), not dnsdist:53:
# host-sanity is a sibling of service-phase, so the front-end may not be
# deployed yet. Use a guaranteed local-data name (pve.bardi.ch) with
# status/answer checks and retries: dig exits 0 on SERVFAIL, and a single
# 2s attempt fails during transient upstream/infra-cache flaps.
# Read-only: no deploy/enable prerequisites. Converge unbound via
# service-phase / homelab-all; this target only queries it.
verify-local-dns:
	@ok=no; \
	for attempt in 1 2 3 4 5; do \
		if dig +time=2 +tries=1 +noall +comments pve.bardi.ch @127.0.0.1 -p $(UNBOUND_PORT) 2>/dev/null | grep -q 'status: NOERROR'; then \
			if [ "$$(dig +time=2 +tries=1 +short pve.bardi.ch @127.0.0.1 -p $(UNBOUND_PORT) 2>/dev/null | grep -cE '^(10\.89\.12\.4|fd89:7a3b:42c0::4)$$')" -ge 1 ]; then \
				ok=yes; break; \
			fi; \
		fi; \
		[ "$$attempt" -lt 5 ] && sleep 2; \
	done; \
	[ "$$ok" = "yes" ] || { \
		echo "❌ Local DNS zone unhealthy"; \
		dig +time=2 +tries=1 pve.bardi.ch @127.0.0.1 -p $(UNBOUND_PORT) 2>&1 | head -20 || true; \
		exit 1; \
	}
	@$(VLOG) "✅ Local DNS healthy"


.PHONY: verify-pve-certs
verify-pve-certs: | $(run_as_root)
	@$(run_as_root) test -s /etc/pve/local/pveproxy-ssl.pem || { \
		echo "❌ Missing Proxmox proxy certificate"; \
		exit 1; \
	}
	@expected="$$($(run_as_root) openssl x509 \
		-in /etc/pve/local/pveproxy-ssl.pem \
		-noout -fingerprint -sha256 | cut -d= -f2)"; \
	served="$$(echo | openssl s_client \
		-connect 127.0.0.1:8006 \
		-servername pve.lan.bardi.ch \
		2>/dev/null | \
		openssl x509 -noout -fingerprint -sha256 2>/dev/null | \
		cut -d= -f2)"; \
	[ -n "$$served" ] || { \
		echo "❌ Unable to retrieve certificate from pveproxy"; \
		exit 1; \
	}; \
	[ "$$expected" = "$$served" ] || { \
		echo "❌ Proxmox serving unexpected certificate"; \
		echo "Expected: $$expected"; \
		echo "Served:   $$served"; \
		exit 1; \
	}; \
	$(VLOG) "✅ Proxmox serving expected certificate"

# HC-006
# e2scrub creates transient LVM snapshots of ext4 LVs; a fully-allocated VG
# (VFree=0) silently degrades e2scrub to a no-op. Historical context: the
# Proxmox-installed pve/data thin pool consumed 81G of an 118G VG while 0%
# filled — reclaim it (lvremove + recreate small) instead of growing the VG.
.PHONY: verify-lvm-headroom
verify-lvm-headroom: | $(run_as_root)
	@	vg_free_kb="$$( $(run_as_root) sh -c 'vgs --noheadings --nosuffix --units b -o vg_free pve 2>/dev/null' | tr -d ' ' | cut -d. -f1 || true )"; \
	if [ -z "$$vg_free_kb" ]; then \
		echo "⚠️ pve VG not found — skipping LVM headroom check"; \
		exit 0; \
	fi; \
	vg_free_gb=$$((vg_free_kb / 1073741824)); \
	if [ "$$vg_free_kb" -lt 2147483648 ]; then \
		echo "❌ pve VG has only $$vg_free_gb GB free — e2scrub snapshots cannot be created"; \
		echo "   Fix: reclaim over-allocated thin pool (see docs/help.md 'e2scrub headroom')"; \
		exit 1; \
	elif [ "$$vg_free_gb" -lt 4 ]; then \
		echo "⚠️ pve VG headroom low ($$vg_free_gb GB free)"; \
	else \
		echo "✅ LVM headroom $$vg_free_gb GB free in pve VG"; \
	fi

.PHONY: verify-root-space
verify-root-space:
	@used="$$(df --output=pcent / | tail -1 | tr -dc '0-9')"; \
	if [ "$$used" -ge 90 ]; then \
		echo "❌ Root filesystem usage $$used%"; \
		exit 1; \
	elif [ "$$used" -ge 80 ]; then \
		echo "⚠️ Root filesystem usage $$used%"; \
	else \
		echo "✅ Root filesystem usage $$used%"; \
	fi

# HC-003
# Kernel cmdline must request rw for root. The initramfs->systemd remount
# handoff was silently broken on this host (every boot mounted / ro);
# explicit `rw` on the cmdline bypasses it. A missing `rw` predicts a
# read-only-root boot.
.PHONY: verify-boot-rw
verify-boot-rw:
	@tr ' ' '\n' < /proc/cmdline | grep -qx rw || { \
		echo "❌ Kernel cmdline lacks explicit 'rw' — root will boot read-only"; \
		echo "   Fix: add rw to GRUB_CMDLINE_LINUX_DEFAULT and run update-grub"; \
		cat /proc/cmdline; \
		exit 1; \
	}
	@$(VLOG) "✅ Kernel cmdline requests rw"

# HC-002
# Persistent journald logging must be configured and verified.
# Journal storage is limited to 256 MB on the root filesystem.

JOURNALD_CONF := /etc/systemd/journald.conf.d/90-homelab-persistent.conf
JOURNALD_DIR := /var/log/journal

.PHONY: journald-persistent-configure
journald-persistent-configure: verify-root-rw verify-var-log-rw | $(run_as_root)
	@$(run_as_root) sh -eu -c '\
		conf="$(JOURNALD_CONF)"; \
		dir="$(JOURNALD_DIR)"; \
		tmp=""; \
		trap '\''[ -z "$$tmp" ] || rm -f "$$tmp"'\'' EXIT HUP INT TERM; \
		install -d -m 0755 /etc/systemd/journald.conf.d; \
		install -d "$$dir"; \
		systemd-tmpfiles --create --prefix="$$dir"; \
		tmp="$$(mktemp /etc/systemd/journald.conf.d/.homelab.XXXXXX)"; \
		printf "[Journal]\nStorage=persistent\nSystemMaxUse=256M\n" > "$$tmp"; \
		chmod 0644 "$$tmp"; \
		if ! cmp -s "$$tmp" "$$conf"; then \
			mv -f "$$tmp" "$$conf"; \
			tmp=""; \
			systemctl restart systemd-journald.service; \
		else \
			rm -f "$$tmp"; \
			tmp=""; \
		fi; \
		journalctl --flush; \
	'
	@$(VLOG) "✅ Persistent journald configured"

.PHONY: verify-journald-persistent
# Read-only: no journald-persistent-configure prerequisite (that writes
# config and restarts journald). Converge via journald-persistent-configure.
verify-journald-persistent: | $(run_as_root)
	@$(run_as_root) sh -eu -c '\
		test -d "$(JOURNALD_DIR)" || { \
			echo "❌ Persistent journal directory missing"; \
			exit 1; \
		}; \
		systemctl is-active --quiet systemd-journald.service || { \
			echo "❌ systemd-journald is not active"; \
			exit 1; \
		}; \
		find "$(JOURNALD_DIR)" -type f \( -name "*.journal" -o -name "*.journal~" \) -print -quit | grep -q . || { \
			echo "❌ No persistent journal files found"; \
			exit 1; \
		}; \
	'
	@$(VLOG) "✅ Persistent journald healthy"
