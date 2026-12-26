#!/usr/bin/env python3
"""Lint: enforce the $(run_as_root) order-only dependency contract.

Contracts: contracts.md Privilege Boundary Invariants and Makefile
recipe invariants — any recipe that invokes $(run_as_root) (directly
or via install_file / apt_install / apt_install_group / STAMP_WRITE)
MUST declare an order-only dependency on $(run_as_root), or be
guaranteed by a prerequisite chain that does.

Exit 0: all recipes are safe. Exit 1: unsafe targets listed.
Read-only: parses mk/**/*.mk and Makefile, never modifies state.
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
RISK_MACROS = {"install_file", "apt_install", "apt_install_group", "STAMP_WRITE"}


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


def uses_run_as_root(recipe):
    r = code_recipe(recipe)
    return "$(run_as_root)" in r or any(
        re.search(rf"\$\(call\s+{m}\b", r) for m in RISK_MACROS
    )


def is_template(rule):
    return "$(" in rule["targets"]


def prereq_tokens(rule):
    return rule["normal"].split() + rule["order"].split()


def main():
    rules = []
    for path in MK_FILES:
        rules.extend(parse(path))

    safe = set()
    for idx, r in enumerate(rules):
        if is_template(r):
            continue
        if "$(run_as_root)" in prereq_tokens(r) or "$(BOOTSTRAP_CORE)" in prereq_tokens(r):
            safe.add(idx)

    target_to_idx = {}
    for idx, r in enumerate(rules):
        if is_template(r):
            continue
        for t in r["targets"].split():
            target_to_idx.setdefault(t, []).append(idx)

    changed = True
    while changed:
        changed = False
        for idx, r in enumerate(rules):
            if idx in safe or is_template(r):
                continue
            if any(
                j in safe for tok in prereq_tokens(r) for j in target_to_idx.get(tok, [])
            ):
                safe.add(idx)
                changed = True

    unsafe = [
        r
        for idx, r in enumerate(rules)
        if not is_template(r) and r["recipe"] and uses_run_as_root(r["recipe"]) and idx not in safe
    ]
    if unsafe:
        print("❌ Recipes invoking $(run_as_root) without an order-only dependency:")
        for r in unsafe:
            print(
                f"  {os.path.relpath(r['file'], ROOT)}:{r['line']}: {r['targets']}: "
                f"prereqs=[{r['normal']}] order-only=[{r['order']}]"
            )
        print("➡️ Add '| $(run_as_root)' to each target header (contracts.md: Privilege Boundary Invariants).")
        return 1
    print("✅ All $(run_as_root) recipes declare an order-only dependency")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except BrokenPipeError:
        sys.exit(1)
