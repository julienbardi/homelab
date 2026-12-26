#!/usr/bin/env python3
"""Lint: enforce the compile-vs-inspect boundary for read-only targets.

Contracts: contracts.md — Drift-aware verification & remediation
(verification targets MUST be side-effect free; silent/automatic
remediation FORBIDDEN), Side-effect free (control-plane) definition,
Write confinement & side-effect boundaries.

A target is a read-only candidate when its name starts with
status-, verify-, check-, or assert-, or ends with -health, or is one
of the explicit umbrellas in EXPLICIT_CANDIDATES. Every candidate must
be classified in the registry below:

  READ_ONLY   — recipe and transitive prerequisite closure must be
                side-effect free.
  EXCLUDED    — name matches a candidate pattern but the target is
                not an inspect target (lint/tooling). Reason required.
  EXCEPTIONS  — known current violations, grandfathered so the gate
                passes on the current tree. Each entry carries a
                reason and the issue tracking the fix. The gate fails
                if an EXCEPTIONS entry no longer violates (stale
                exception — remove it) or if a READ_ONLY target
                violates without an exception.

Exit 0: registry complete and no unexcepted violations.
Exit 1: violations listed. Read-only: parses mk/**/*.mk and Makefile,
never modifies state.
"""
import glob
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MK_FILES = sorted(
    glob.glob(os.path.join(ROOT, "mk", "**", "*.mk"), recursive=True)
    + [os.path.join(ROOT, "Makefile")]
)

# Explicit umbrellas that do not match the prefix/suffix patterns.
EXPLICIT_CANDIDATES = {"help", "host-sanity", "dns-preflight", "dns-postflight"}

# Targets whose recipes and prerequisite closures must be side-effect free.
READ_ONLY = {
    "assert-dnsdist-certs",
    "assert-dnsmasq-running",
    "assert-scripts-layout",
    "assert-sanity",
    "assert-tailnet",
    "assert-unbound-running",
    "check-caddy-internal-hosts",
    "check-dnsdist-doh-listener",
    "check-forwarding",
    "check-dnsdist-systemd",
    "check-public-dns",
    "check-unbound-internal-resolution",
    "dns-preflight",
    "dns-warm-health",
    "pangolin-health",
    "pangolin-selfhost-health",
    "status-firewall",
    "status-headscale",
    "status-kernel",
    "status-monitoring",
    "status-wireguard",
    "unbound-health",
    "verify-boot-rw",
    "verify-containerd",
    "verify-critical-units",
    "verify-docker",
    "verify-e2scrub",
    "verify-fleet-automaint",
    "verify-ipv6-invariants-local",
    "verify-kdig",
    "verify-lvm-headroom",
    "verify-pkg-dnsdist",
    "verify-pmxcfs",
    "verify-pve-certs",
    "verify-root-space",
    "verify-systemd",
}

# Candidate-named targets that are not inspect targets.
EXCLUDED = {
    # Lint/tooling gates, not host inspection.
    "check-control-plane-reasoning": "lint gate",
    "check-exec-surface": "lint gate",
    "check-run-as-root-order": "lint gate",
    "check-read-only": "lint gate (this check)",
    "check-icons": "lint gate (writes/removes .icon_errors temp file)",
    "check-tools": "router tooling probe, not host inspection",
    "install-dns-health": "installs a systemd unit; name is not inspect",
}

# Known violations grandfathered for PR 1 (issue #14). PR 2 burns these
# down; the gate fails if an entry stops violating (stale exception).
EXCEPTIONS = {
    "assert-dnsdist-running": "prereq dnsdist-enable runs systemctl enable (mk/70_dnsdist.mk:280)",
    "check-age-key": "recipe uses $(run_as_root) sh -c probe; verify recipe purity in PR 2",
    "check-dnsdist-doh-local": "prereq assert-dnsdist-running enables dnsdist (mk/70_dnsdist.mk:281)",
    "check-dnsdist-listeners": "prereq install-kdig apt-installs knot-dnsutils (mk/70_dnsdist.mk:283)",
    "dns-health": "prereq dns-suite deploys unbound/dnsdist (mk/90_dns-health.mk:7)",
    "dns-postflight": "prereq assert-dnsdist-running enables dnsdist (mk/30_config_validation.mk:81)",
    "help": "prereq help-docs-install installs docs/help.md (mk/90_help.mk:9)",
    "host-sanity": "transitively depends on verify-local-dns / verify-journald-persistent (mk/05_host-sanity.mk:30)",
    "router-health": "prereq router-bootstrap-primitives mutates router state (mk/router/90_health.mk:12)",
    "verify-ipv6-invariants": "prereq service-phase deploys services (mk/18_ipv6-invariants.mk:23)",
    "verify-internal-dns": "prereq enable-unbound deploys unbound service (mk/60_unbound.mk:242)",
    "verify-journald-persistent": "prereq journald-persistent-configure writes config and restarts journald (mk/05_host-sanity.mk:289)",
    "verify-local-dns": "prereqs deploy-unbound enable-unbound (mk/05_host-sanity.mk:161)",
    "verify-pkg-tailscale": "prereq ensure-host-default-route adds a default route (mk/20_deps.mk:378)",
    "verify-root-rw": "documented write-probe exception: touch/rm /.homelab-rw-test (mk/05_host-sanity.mk:100)",
    "verify-var-log-rw": "documented write-probe exception: touch/rm /var/log/.homelab-write-test (mk/05_host-sanity.mk:33)",
}

# Precise mutation patterns for recipes. $(run_as_root) alone is only a
# privilege wrapper and is NOT mutation; systemctl is-active/is-enabled/
# status, ip addr show, dpkg -s, dig, etc. are read-only.
MUTATION_PATTERNS = [
    r"systemctl\s+(enable|start|restart|reload|stop|disable|mask|unmask|daemon-reload)\b",
    r"\bapt(-get)?\s+(install|remove|purge|update)\b",
    r"\$\(call\s+(install_file|apt_install|apt_install_group|STAMP_WRITE)\b",
    r"\binstall\s+-[a-z]*[mM]",
    r"\b(cp|mv|mkdir|ln|tee|rm|touch|chmod|chown|useradd|groupadd|usermod)\s",
    r"\bip\s+(route|link|addr)\s+(add|del|set)\b",
    r"\b(nft|iptables|ufw)\s",
    r"\bdocker\s+(run|start|stop|rm|pull|create|exec|restart)\b",
    r"\bjournalctl\s+--flush\b",
    r"\bgit\s+(pull|checkout|stash|commit|push)\b",
    r"\bcurl\b[^\n]*(-o\s|--output\s)",
    r"\bwget\b",
    r"\$\(file\s*>",
    r"\bsystemd-run\b",
    r"\bcrontab\b",
]
MUTATION_RE = re.compile("|".join(MUTATION_PATTERNS))


def parse(path):
    lines = open(path, encoding="utf-8", errors="replace").read().splitlines()
    rules = []
    i = 0
    while i < len(lines):
        line = lines[i]
        m = re.match(r"^([^\s#][^:=]*?)\s*:\s*(.*)$", line)
        if m and not line.startswith(("\t", " ", "#")) and not any(
            k in line for k in (":=", "!=", "?=", "+=")
        ):
            targets, rest = m.group(1).strip(), m.group(2)
            while rest.rstrip().endswith("\\") and i + 1 < len(lines):
                i += 1
                rest = rest.rstrip()[:-1] + " " + lines[i].strip()
            normal, _, order = rest.partition("|")
            recipe, j = [], i + 1
            while j < len(lines) and (lines[j].startswith("\t") or lines[j].strip() == ""):
                if lines[j].startswith("\t"):
                    recipe.append(lines[j][1:])
                j += 1
            rules.append(
                {
                    "file": path,
                    "line": i + 1,
                    "targets": targets,
                    "normal": normal.strip(),
                    "order": order.strip(),
                    "recipe": "\n".join(recipe),
                }
            )
            i = j
        else:
            i += 1
    return rules


def code_recipe(recipe):
    return "\n".join(
        l for l in recipe.splitlines() if not l.lstrip().startswith(("@#", "#"))
    )


def is_template(rule):
    return "$(" in rule["targets"]


def prereq_tokens(rule):
    return rule["normal"].split() + rule["order"].split()


def is_candidate(name):
    return (
        name.startswith(("status-", "verify-", "check-", "assert-"))
        or name.endswith("-health")
        or name in EXPLICIT_CANDIDATES
    )


def main():
    rules = []
    for path in MK_FILES:
        rules.extend(parse(path))

    # Index non-template rules by target name (union over duplicate defs).
    by_target = {}
    for r in rules:
        if is_template(r):
            continue
        for t in r["targets"].split():
            by_target.setdefault(t, []).append(r)

    # A rule mutates if its recipe matches a mutation pattern.
    # A target mutates if any of its rules mutates or any of its
    # prerequisite targets mutates. File prerequisites and unknown
    # tokens (no rule) are treated as unknown, not mutating.
    mutating_rules = set()
    for idx, r in enumerate(rules):
        if not is_template(r) and MUTATION_RE.search(code_recipe(r["recipe"])):
            mutating_rules.add(idx)

    mutating_targets = set()
    changed = True
    while changed:
        changed = False
        for idx, r in enumerate(rules):
            if is_template(r):
                continue
            if idx in mutating_rules:
                for t in r["targets"].split():
                    if t not in mutating_targets:
                        mutating_targets.add(t)
                        changed = True
            elif any(tok in mutating_targets for tok in prereq_tokens(r)):
                for t in r["targets"].split():
                    if t not in mutating_targets:
                        mutating_targets.add(t)
                        changed = True

    def violates(name):
        """Return list of (file, line, reason) for a candidate target."""
        out = []
        for r in by_target.get(name, []):
            if MUTATION_RE.search(code_recipe(r["recipe"])):
                out.append((r["file"], r["line"], "recipe mutates"))
            for tok in prereq_tokens(r):
                if tok in mutating_targets and tok != name:
                    out.append(
                        (r["file"], r["line"], f"prerequisite '{tok}' mutates")
                    )
        return out

    errors = []

    # 1. Registry completeness: every candidate must be classified.
    for name in sorted(by_target):
        if not is_candidate(name):
            continue
        if name not in READ_ONLY and name not in EXCLUDED and name not in EXCEPTIONS:
            errors.append(
                f"  unclassified candidate target: {name} "
                f"({by_target[name][0]['file']}:{by_target[name][0]['line']}) "
                "— add to READ_ONLY, EXCLUDED, or EXCEPTIONS in scripts/check-read-only.py"
            )

    # 2. READ_ONLY targets must not violate.
    for name in sorted(READ_ONLY):
        if name not in by_target:
            errors.append(f"  READ_ONLY entry has no rule: {name}")
            continue
        for f, ln, why in violates(name):
            errors.append(
                f"  {os.path.relpath(f, ROOT)}:{ln}: {name}: {why} "
                "(contracts.md: verification targets MUST be side-effect free)"
            )

    # 3. EXCEPTIONS must still violate (stale-exception detection).
    for name in sorted(EXCEPTIONS):
        if name not in by_target:
            errors.append(f"  EXCEPTIONS entry has no rule: {name}")
        elif not violates(name):
            errors.append(
                f"  stale EXCEPTIONS entry: {name} no longer violates — "
                "remove it from EXCEPTIONS and add to READ_ONLY"
            )

    if errors:
        print("❌ Read-only boundary violations:")
        for e in errors:
            print(e)
        return 1
    print(
        f"✅ Read-only boundary holds: {len(READ_ONLY)} read-only, "
        f"{len(EXCLUDED)} excluded, {len(EXCEPTIONS)} grandfathered exceptions"
    )
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except BrokenPipeError:
        sys.exit(1)
