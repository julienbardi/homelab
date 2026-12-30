# mk/90_dns-health.mk

.PHONY: dns-suite dns-health pre-reboot-check

# Read-only: runs the installed suite only. Converge the stack first
# via dns-suite-converge. homelab-all / service-phase converges
# dnsdist (dnsdist-converge) but does not run this suite.
dns-health: /usr/local/bin/dns-suite.sh
	@$(VLOG) "📊 Running full DNS suite"
	@/usr/local/bin/dns-suite.sh

# Converge chain: deploy unbound + dnsdist, then run the suite.
.PHONY: dns-suite-converge
dns-suite-converge: deploy-unbound dnsdist-converge prereqs-ok dns-health

dns-suite: dns-suite-converge

pre-reboot-check: dns-suite dnsdist-pre-reboot-check
	@echo "✅ DNS stack healthy — safe to reboot"
