#!/usr/bin/env python3
"""Lint: enforce the binary VERBOSE contract.

VERBOSE is binary: 0 = verdicts only, 1 = progress/detail. The top-level
Makefile normalizes it at parse time (fail-fast on empty/non-numeric,
clamp > 1 to 1). Every gate must therefore use the canonical forms:

  - Make/shell: [ "$(VERBOSE)" -ge 1 ] / [ "$(VERBOSE)" -lt 1 ]
  - Shell scripts: ${VERBOSE:-0} (or a VERBOSE="${VERBOSE:-0}" default
    before first use); never bare $VERBOSE under `set -u`.

Forbidden:
  - equality gates: = "1", != "1", = "0", != "0" on VERBOSE
  - multi-level gates: -ge 2, -ge 3, -lt 2, -lt 3, -ge 0
  - non-numeric guards: [ -n "$(VERBOSE)" ] / [ -z "$(VERBOSE)" ]
  - hardcodes: VERBOSE=1 / VERBOSE=2 in recipes, VERBOSE:-1 / VERBOSE:-2
  - duplicate VERBOSE ?= definitions (Makefile is the single source)
  - raw `echo` of progress icons in recipes — use $(VLOG) "msg" instead
    (final verdicts ✅/❌/⚠️ stay plain echo and always print;
    intermediate/step-level ✅ results are progress and may use $(VLOG))
  - $(call verbose_echo,...) — superseded by $(VLOG)
  - raw `VERBOSE -ge 1` gates wrapping echo/log/printf in scripts/*.sh —
    use vlog() instead (the shell-side $(VLOG); gates inside vlog()
    itself are exempt)
  - `VERBOSE -ge 1` gates wrapping final verdict echoes (✅/❌/⚠️) in
    scripts/*.sh — final verdicts always print, unconditionally
    (intermediate/step-level ✅ results are progress and use vlog())

Exit 0: all VERBOSE uses are canonical. Exit 1: violations listed.
Read-only: parses Makefile, mk/**/*.mk, and scripts/*.sh; never modifies state.
"""
import glob
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MAKE_FILES = sorted(
    glob.glob(os.path.join(ROOT, "mk", "**", "*.mk"), recursive=True)
    + [os.path.join(ROOT, "Makefile")]
)
SHELL_FILES = sorted(glob.glob(os.path.join(ROOT, "scripts", "*.sh")))

# Patterns that are always violations, in any scanned file.
# (pattern, message)
FORBIDDEN = [
    (re.compile(r'VERBOSE\)?["\']?\s*(?:=|!=)\s*["\']?[01]["\']?\s*\]'),
     "equality gate on VERBOSE — use -ge 1 / -lt 1"),
    (re.compile(r'VERBOSE\)?["\']?\s*-(?:ge|lt)\s+["\']?[023]'),
     "multi-level or -ge 0 gate on VERBOSE — use -ge 1 / -lt 1"),
    (re.compile(r'\[?\s*-(?:n|z)\s+["\']?\$?\(?VERBOSE'),
     "non-numeric guard on VERBOSE — normalization guarantees 0/1"),
    (re.compile(r'(?:^|\s|;|&&|\|\||\\|\t)VERBOSE\s*=\s*["\']?[12]\b'),
     "hardcoded VERBOSE assignment — inherit the normalized value"),
    (re.compile(r'VERBOSE:-?[12]'),
     "non-zero VERBOSE default — default must be 0"),
    (re.compile(r'\$\{?VERBOSE\}?\s*-(?:ge|lt)\s+["\']?[023]'),
     "multi-level or -ge 0 gate on $VERBOSE — use -ge 1 / -lt 1"),
]

# Bare $VERBOSE / ${VERBOSE} without a :-0 default (shell scripts only).
BARE_VERBOSE = re.compile(r'\$(?:\{VERBOSE\}|VERBOSE\b)(?!\s*:-)')

# Progress icons: informational echoes that must go through $(VLOG) so they
# are suppressed at VERBOSE=0. Verdict icons (✅/❌/⚠️) are deliberately
# absent — final verdicts always print via plain echo, while
# intermediate/step-level ✅ results are progress and may use $(VLOG).
PROGRESS_ICONS = "🔍🚀📦🔧📝📋📊🔐🛡️⚙️💡🔑🌐🗑️⬇️⬆️⏩🔄ℹ️➡️🟢🚨📡"
# A raw `echo` (not $(VLOG)) printing a progress icon, in command position:
# after tabs/@, `;`, `&&`, `||`, `then`, `do`, or `else`.
RAW_PROGRESS_ECHO = re.compile(
    r'(?:^|[\t;@]|&&|\|\||\bthen\b|\bdo\b|\belse\b)\s*echo\s+["\']?['
    + re.escape(PROGRESS_ICONS)
    + r']'
)
VERBOSE_ECHO_CALL = re.compile(r'\$\(call\s+verbose_echo\b')

# A raw `VERBOSE -ge 1` gate wrapping an echo/log/printf in a shell script.
# Progress output must go through vlog() (the. Gates wrapping commands
# is exempt, as are verdict echoes
# (✅/❌/⚠️). Gates wrapping commands (e.g. acme-issue.sh's --set-default-ca)
# and escaped gates inside embedded shell strings (deploy_certificates.sh's
# heredoc) do not match this pattern and are not flagged.
SHELL_VERBOSE_GATE = re.compile(
    r'if \[ (?:\"\$VERBOSE\"|\"\$\{VERBOSE:-[0-9]+\}\") -ge 1 \]; then\n'
    r'[ \t]*(?:echo|log|printf) (?P<args>[^\n]*)\n'
    r'[ \t]*fi'
)


def check_shell_gates(path):
    """Flag raw VERBOSE -ge 1 gates wrapping echo/log/printf in scripts."""
    try:
        text = open(path, encoding="utf-8", errors="replace").read()
    except OSError:
        return
    for m in SHELL_VERBOSE_GATE.finditer(text):
        args = m.group("args")
        # Final verdict echoes always print — a gate around one is a
        # violation. Intermediate/step-level ✅ results are progress and
        # belong in vlog(), so they are flagged by the generic rule below.
        if any(icon in args for icon in ("❌", "⚠️")):
            lineno = text.count("\n", 0, m.start()) + 1
            yield lineno, (
                "final verdict echo gated by VERBOSE — final verdicts "
                "(❌/⚠️) always print unconditionally"
            )
            continue
        # The gate inside a vlog() definition itself — exempt: the nearest
        # preceding function definition is vlog() and its closing `}` has
        # not yet appeared before this gate.
        defs = list(re.finditer(r"^([A-Za-z_][A-Za-z0-9_]*)\(\) \{", text[: m.start()], re.M))
        if defs and defs[-1].group(1) == "vlog" and \
                text.rfind("\n}\n", 0, m.start()) < defs[-1].start():
            continue
        lineno = text.count("\n", 0, m.start()) + 1
        yield lineno, (
            "raw VERBOSE -ge 1 gate wrapping output — use vlog() "
            "(shell-side $(VLOG)); verdicts stay unconditional"
        )


def scan(path, patterns, skip_comments=True):
    """Yield (lineno, message) for each forbidden pattern match."""
    try:
        lines = open(path, encoding="utf-8", errors="replace").read().splitlines()
    except OSError:
        return
    for lineno, line in enumerate(lines, 1):
        if skip_comments and line.lstrip().startswith("#"):
            continue
        for pattern, message in patterns:
            if pattern.search(line):
                yield lineno, message


def check_shell_defaults(path):
    """A script using bare $VERBOSE must set VERBOSE="${VERBOSE:-0}" first."""
    try:
        lines = open(path, encoding="utf-8", errors="replace").read().splitlines()
    except OSError:
        return
    has_default = any(
        re.search(r'VERBOSE\s*=\s*["\']?\$\{VERBOSE:-0\}', line)
        for line in lines
    )
    if has_default:
        return
    for lineno, line in enumerate(lines, 1):
        if line.lstrip().startswith("#"):
            continue
        if BARE_VERBOSE.search(line):
            yield lineno, (
                "bare $VERBOSE without a VERBOSE=\"${VERBOSE:-0}\" default "
                "— crashes under set -u when unset"
            )
            return


def main():
    violations = []

    # Single source of truth: only the top-level Makefile may define VERBOSE.
    for path in MAKE_FILES:
        if os.path.basename(path) == "Makefile":
            continue
        for lineno, line in enumerate(
            open(path, encoding="utf-8", errors="replace").read().splitlines(), 1
        ):
            if re.match(r"^\s*(?:export\s+)?VERBOSE\s*\?=", line):
                violations.append(
                    (path, lineno, "duplicate VERBOSE ?= — Makefile is the single source")
                )

    for path in MAKE_FILES + SHELL_FILES:
        for lineno, message in scan(path, FORBIDDEN):
            violations.append((path, lineno, message))

    for path in SHELL_FILES:
        for lineno, message in check_shell_defaults(path):
            violations.append((path, lineno, message))
        for lineno, message in check_shell_gates(path):
            violations.append((path, lineno, message))

    # Progress echoes in recipes must use $(VLOG); verbose_echo is gone.
    for path in MAKE_FILES:
        try:
            lines = open(path, encoding="utf-8", errors="replace").read().splitlines()
        except OSError:
            continue
        for lineno, line in enumerate(lines, 1):
            if line.lstrip().startswith("#"):
                continue
            if VERBOSE_ECHO_CALL.search(line):
                violations.append(
                    (path, lineno, "$(call verbose_echo,...) — use $(VLOG) \"msg\"")
                )
            elif RAW_PROGRESS_ECHO.search(line):
                violations.append(
                    (path, lineno, "raw echo of progress icon — use $(VLOG) \"msg\"")
                )

    if violations:
        print("❌ Non-canonical VERBOSE usage:")
        for path, lineno, message in violations:
            print(f"  {os.path.relpath(path, ROOT)}:{lineno}: {message}")
        print("➡️ VERBOSE is binary (0/1); use -ge 1 / -lt 1, ${VERBOSE:-0}, and $(VLOG) for progress echoes.")
        return 1
    print("✅ All VERBOSE uses are canonical (binary 0/1, -ge 1 / -lt 1, $(VLOG)/vlog() for progress)")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except BrokenPipeError:
        sys.exit(1)
