# /mk/85_lmstudio-windows.mk
# LM Studio on the Windows host (10.89.12.50) — check-only from Linux.
#
# The Windows LM Studio instance is configured locally on the Windows host
# (see tools/lmstudio/README.md section 10 and
# tools/lmstudio/load-muse-glimmer.ps1). These targets never load, unload,
# or restart a model, and they are deliberately NOT wired into homelab-all
# or the WSL2-gated mk/targets/lmstudio*.mk chain.
#
# lmstudio-windows-check: validate the load descriptor against the VS Code
#   source config and print the exact Windows commands to run.
# lmstudio-windows-verify-live: read-only GET /api/v1/models comparison.
#   LM_STUDIO_API_TOKEN is decrypted from secrets.enc.yaml (SOPS/Age) and
#   exported only inside the recipe subshell via WITH_SECRETS; it is never
#   written to disk or printed. An already-exported LM_STUDIO_API_TOKEN in
#   the calling environment takes precedence (WITH_SECRETS only exports
#   keys present in the decrypted file, and the subshell inherits the
#   caller's environment first).
# lmstudio-config: validate repository configuration only (descriptor +
#   VS Code source). No network access, no model touched.
# lmstudio-apply: read-only reconciliation plan. Validates, then performs
#   a single authenticated GET /api/v1/models and reports whether
#   load-time drift exists. It NEVER loads, unloads, or restarts a model:
#   parallel/GPU offload are not REST-settable, so a real reload must run
#   on the Windows host via load-muse-glimmer.ps1 with explicit approval.
#   Token handling is the same as lmstudio-windows-verify-live.
#
# The Windows loader (tools/lmstudio/load-muse-glimmer.ps1) reads
# tools/lmstudio/models.json and runs lms load with --context-length,
# --gpu, and --parallel from the descriptor; it refuses to load a model
# that is already running.

LMSTUDIO_WINDOWS_DESCRIPTOR := $(REPO_ROOT)/tools/lmstudio/models.json
LMSTUDIO_WINDOWS_VSCODE_CONFIG := $(REPO_ROOT)/tools/lmstudio/config.json
LMSTUDIO_WINDOWS_SCRIPT := $(REPO_ROOT)/scripts/lmstudio-models.py

# VERBOSE >= 1: full script output. Default (VERBOSE < 1): --quiet, so
# only errors, mismatches, drift, and the final verdict print.
LMSTUDIO_QUIET := $(if $(filter 1 2 3 4 5 6 7 8 9,$(VERBOSE)),,--quiet)

.PHONY: lmstudio-windows-check lmstudio-windows-verify-live lmstudio-config lmstudio-apply

lmstudio-windows-check:
	python3 $(LMSTUDIO_WINDOWS_SCRIPT) \
		--descriptor $(LMSTUDIO_WINDOWS_DESCRIPTOR) \
		--vscode-config $(LMSTUDIO_WINDOWS_VSCODE_CONFIG) \
		--check $(LMSTUDIO_QUIET)
	@if [ "$${VERBOSE:-0}" -ge 1 ]; then \
		echo "ℹ️ Windows host (10.89.12.50) — run locally, in order:"; \
		echo "  1. Confirm Flash Attention is set to Auto in the LM Studio UI."; \
		echo "  2. lms load --help"; \
		echo "  3. .\\tools\\lmstudio\\load-muse-glimmer.ps1 -EstimateOnly"; \
		echo "  4. .\\tools\\lmstudio\\load-muse-glimmer.ps1   (only with explicit approval)"; \
	fi

lmstudio-windows-verify-live:
	@$(call WITH_SECRETS,python3 $(LMSTUDIO_WINDOWS_SCRIPT) \
		--descriptor $(LMSTUDIO_WINDOWS_DESCRIPTOR) \
		--vscode-config $(LMSTUDIO_WINDOWS_VSCODE_CONFIG) \
		--verify-live $(LMSTUDIO_QUIET))

lmstudio-config:
	python3 $(LMSTUDIO_WINDOWS_SCRIPT) \
		--descriptor $(LMSTUDIO_WINDOWS_DESCRIPTOR) \
		--vscode-config $(LMSTUDIO_WINDOWS_VSCODE_CONFIG) \
		--check $(LMSTUDIO_QUIET)

lmstudio-apply:
	@$(call WITH_SECRETS,python3 $(LMSTUDIO_WINDOWS_SCRIPT) \
		--descriptor $(LMSTUDIO_WINDOWS_DESCRIPTOR) \
		--vscode-config $(LMSTUDIO_WINDOWS_VSCODE_CONFIG) \
		--plan $(LMSTUDIO_QUIET))
