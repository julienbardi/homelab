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
#   Requires LM_STUDIO_API_TOKEN in the environment.
#
# The Windows loader (tools/lmstudio/load-muse-glimmer.ps1) reads
# tools/lmstudio/models.json and runs lms load with --context-length,
# --gpu, and --parallel from the descriptor; it refuses to load a model
# that is already running.

LMSTUDIO_WINDOWS_DESCRIPTOR := $(REPO_ROOT)/tools/lmstudio/models.json
LMSTUDIO_WINDOWS_VSCODE_CONFIG := $(REPO_ROOT)/tools/lmstudio/config.json
LMSTUDIO_WINDOWS_SCRIPT := $(REPO_ROOT)/scripts/lmstudio-models.py

.PHONY: lmstudio-windows-check lmstudio-windows-verify-live

lmstudio-windows-check:
	python3 $(LMSTUDIO_WINDOWS_SCRIPT) \
		--descriptor $(LMSTUDIO_WINDOWS_DESCRIPTOR) \
		--vscode-config $(LMSTUDIO_WINDOWS_VSCODE_CONFIG) \
		--check
	@echo "Windows host (10.89.12.50) — run locally, in order:"
	@echo "  1. Confirm Flash Attention is set to Auto in the LM Studio UI."
	@echo "  2. lms load --help"
	@echo "  3. .\\tools\\lmstudio\\load-muse-glimmer.ps1 -EstimateOnly"
	@echo "  4. .\\tools\\lmstudio\\load-muse-glimmer.ps1   (only with explicit approval)"

lmstudio-windows-verify-live:
	python3 $(LMSTUDIO_WINDOWS_SCRIPT) \
		--descriptor $(LMSTUDIO_WINDOWS_DESCRIPTOR) \
		--vscode-config $(LMSTUDIO_WINDOWS_VSCODE_CONFIG) \
		--verify-live
