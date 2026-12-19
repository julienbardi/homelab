# Homelab

[![CI](https://github.com/julienbardi/homelab/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/julienbardi/homelab/actions/workflows/ci.yml)
[![Website Security](https://github.com/julienbardi/homelab/actions/workflows/security-headers.yml/badge.svg?branch=main)](https://github.com/julienbardi/homelab/actions/workflows/security-headers.yml)
[![Public Exposure (IPv4)](https://github.com/julienbardi/homelab/actions/workflows/public-exposure.yml/badge.svg?branch=main)](https://github.com/julienbardi/homelab/actions/workflows/public-exposure.yml)

## Quick Start

The primary entry point is:

```bash
make homelab-all -j
```

This converges the homelab control plane and runs repository validation.

Validation only:

```bash
make lint-ci
```

## Repository Status

- CI must be green before changes are merged.
- `make lint-ci` is the authoritative repository validation gate.
- CI runs on a clean GitHub runner and must not depend on workstation state.

## Purpose

This repository contains the control plane for:

- Ugreen DXP4800+
- ASUS RT-AX86U
- Proxmox
- WireGuard
- Headscale
- DNS and certificate automation

The repository manages convergence, validation, deployment, and operational contracts for the environment.

It documents contracts, failure modes, and lifecycle decisions for networking, routing, and service orchestration across the environment.

## Governance Model

This repository is governed by an explicit contract-driven architecture.

All architectural intent, invariants, and enforcement rules are defined in `contracts.inc`, which is treated as documentation-as-law.

No implementation, automation, or review decision may override or reinterpret the contracts without an explicit contract amendment.

## First Steps

If you are trying to understand the current state of the system or follow ongoing work:

- Open issues represent active or unresolved work.
- Severity reflects operational risk, not effort.
- At most one issue is worked on at a time.
- The project board reflects the authoritative execution state.

The `archive/` directory contains legacy or superseded artifacts kept for reference only and is not part of the active control plane.

If something is unclear, unexpected, or worth investigating, open an issue to make it explicit.

## Editor Contract

Makefiles are tab-significant.

Repository editor settings are committed in `.vscode/settings.json` and should be preserved.
