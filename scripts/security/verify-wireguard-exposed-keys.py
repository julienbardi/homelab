#!/usr/bin/env python3
"""Verify no current WireGuard private key derives to a historically exposed identity.

Read-only. Private keys are fed to `wg pubkey` on stdin and are never printed,
logged, or written anywhere. Only SHA-256 fingerprints of the derived public
key (exact `wg pubkey` stdout bytes, including the trailing LF) are compared
against the inventory in config/security/exposed-wireguard-fingerprints.txt.

Exit codes: 0 = no exposed identity found, 1 = exposed identity found,
2 = inconclusive (missing wg, missing keys directory, or no key files).
"""
import argparse
import hashlib
import shutil
import subprocess
import sys
from pathlib import Path


def load_inventory(path):
    entries = []
    for line in Path(path).read_text().splitlines():
        stripped = line.strip()
        if stripped and not stripped.startswith("#"):
            entries.append(stripped)
    if not entries:
        raise ValueError("inventory is empty")
    if any(len(e) != 64 or any(c not in "0123456789abcdef" for c in e) for e in entries):
        raise ValueError("inventory contains an invalid fingerprint")
    if entries != sorted(set(entries)):
        raise ValueError("inventory must be sorted and unique")
    return set(entries)


def fingerprint_of_key(key_path, wg_bin):
    """Return the SHA-256 fingerprint of the public key derived from key_path."""
    with key_path.open("rb") as handle:
        proc = subprocess.run(
            [wg_bin, "pubkey"],
            stdin=handle,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            check=True,
        )
    # Hash the exact stdout bytes, including the trailing newline (LF).
    return hashlib.sha256(proc.stdout).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--inventory", required=True)
    parser.add_argument("--keys-dir", default="wireguard/keys")
    parser.add_argument("--wg-bin", default="wg")
    args = parser.parse_args()

    try:
        exposed = load_inventory(args.inventory)
    except (OSError, ValueError) as exc:
        print(f"INCONCLUSIVE: cannot load inventory: {exc}", file=sys.stderr)
        return 2

    wg_bin = shutil.which(args.wg_bin)
    if not wg_bin:
        print("INCONCLUSIVE: wg binary not found in PATH", file=sys.stderr)
        return 2

    keys_dir = Path(args.keys_dir)
    if not keys_dir.is_dir():
        print(f"INCONCLUSIVE: keys directory not found: {keys_dir}", file=sys.stderr)
        return 2

    key_files = sorted(keys_dir.rglob("*.key"))
    if not key_files:
        print(f"INCONCLUSIVE: no *.key files under {keys_dir}", file=sys.stderr)
        return 2

    matches = []
    for key_path in key_files:
        try:
            fingerprint = fingerprint_of_key(key_path, wg_bin)
        except (OSError, subprocess.CalledProcessError):
            print(f"INCONCLUSIVE: cannot derive public key from {key_path}", file=sys.stderr)
            return 2
        if fingerprint in exposed:
            matches.append((key_path, fingerprint))

    if matches:
        for key_path, fingerprint in matches:
            print(f"FAIL: {key_path} derives to exposed fingerprint {fingerprint}")
        return 1

    print(f"✅ {len(key_files)} key file(s) checked; none match the exposed-fingerprint inventory")
    return 0


if __name__ == "__main__":
    sys.exit(main())
