# mk/91_security-audit.mk
# Read-only security auditing

SECURITY_AUDIT_REPORT ?= /tmp/homelab-credential-audit.json

.PHONY: audit-historical-credentials
audit-historical-credentials: | python-venv
	@$(PYTHON_BIN) $(REPO_ROOT)/scripts/security/audit-historical-credentials.py \
		--report "$(SECURITY_AUDIT_REPORT)"

$(SECURITY_AUDIT_REPORT): audit-historical-credentials
	@test -s "$@" || { \
		echo "❌ Security audit report missing or empty: $@"; \
		exit 1; \
	}

.PHONY: wireguard-exposed-keys-verify
wireguard-exposed-keys-verify: | python-venv
	@$(PYTHON_BIN) "$(REPO_ROOT)/scripts/security/verify-wireguard-exposed-keys.py" \
		--inventory "$(REPO_ROOT)/config/security/exposed-wireguard-fingerprints.txt"

WG_EXPOSED_FINGERPRINTS := $(REPO_ROOT)/config/security/exposed-wireguard-fingerprints.txt

# CI-safe: uses system Python ($(PYTHON)) and only standard-library modules.
# Do not depend on python-venv: CI must not create operator-local environments
# or trigger privileged Python package installation.

.PHONY: wireguard-exposed-fingerprints-verify
wireguard-exposed-fingerprints-verify:
	@$(PYTHON) -c 'import pathlib,re,sys; p=pathlib.Path(sys.argv[1]); lines=p.read_text().splitlines(); entries=[s.strip() for s in lines if s.strip() and not s.lstrip().startswith("#")]; assert len(entries)>0, "Empty fingerprint inventory"; assert all(re.fullmatch(r"[0-9a-f]{64}",s) for s in entries), "Invalid fingerprint"; assert entries==sorted(set(entries)), "Inventory must be sorted and unique"' "$(WG_EXPOSED_FINGERPRINTS)"
	@echo "✅ WireGuard exposed fingerprint inventory verified"