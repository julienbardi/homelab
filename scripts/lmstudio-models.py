#!/usr/bin/env python3
"""Validate tools/lmstudio/models.json and optionally verify live state.

Read-only by design: this script never loads, unloads, or restarts a model.
It validates the descriptor, cross-checks it against the VS Code source
(tools/lmstudio/config.json), and, with --verify-live, performs a single
authenticated GET /api/v1/models and reports observed vs. desired state.

Usage:
    lmstudio-models.py --descriptor PATH [--vscode-config PATH] [--check]
    lmstudio-models.py --descriptor PATH --verify-live [--base-url URL]

The live check requires LM_STUDIO_API_TOKEN in the environment. The token
is never printed. Exit codes: 0 = OK, 1 = validation/verification failure,
2 = usage error.
"""

import argparse
import json
import os
import re
import sys
import urllib.error
import urllib.request

SECRET_PATTERNS = [
    re.compile(r"^\$\{input:chat\.lm\.secret\.[^}]+\}$"),
    re.compile(r"(?i)(api[_-]?key|token|password|secret)\s*[:=]\s*\S+"),
]

ALLOWED_FLASH_ATTENTION = {"auto", "enabled", "disabled", "true", "false"}
ALLOWED_GPU_OFFLOAD = {"max", "off"}
ALLOWED_REASONING_EFFORT = {"low", "medium", "high"}


class ValidationError(Exception):
    """Raised when a file cannot be loaded or validated.

    Carries only a fixed error code (see ERROR_MESSAGES); never file
    contents, paths, or exception text, so callers can report it safely.
    """

    def __init__(self, code):
        super().__init__(code)
        self.code = code


# Icons from the canonical whitelist in mk/00_icons.mk (APPROVED_ICONS).
# Only approved icons may be used; `make check-icons` enforces this for
# .mk/.sh files, and the same set is used here for consistency.
ICON_OK = "✅"
ICON_ERROR = "❌"
ICON_WARNING = "⚠️"
ICON_INFO = "ℹ️"
ICON_CHECK = "🔍"

# Fixed, non-sensitive messages keyed by error code. Logging sinks only
# ever receive these literals, never arbitrary file contents, exception
# text, API response values, URLs, or credentials.
ERROR_MESSAGES = {
    "file_not_found": f"{ICON_ERROR} ERROR: required file not found",
    "invalid_json": f"{ICON_ERROR} ERROR: required file is not valid JSON",
    "unreadable_file": f"{ICON_ERROR} ERROR: required file cannot be read",
    "credential_in_descriptor": f"{ICON_ERROR} ERROR: descriptor appears to contain a credential",
    "missing_token": f"{ICON_ERROR} ERROR: LM_STUDIO_API_TOKEN is not configured",
    "http_error": f"{ICON_ERROR} ERROR: LM Studio API request failed with an HTTP error",
    "connection_error": f"{ICON_ERROR} ERROR: LM Studio API request failed",
    "invalid_json_response": f"{ICON_ERROR} ERROR: LM Studio API returned invalid JSON",
    "generic_failure": f"{ICON_ERROR} ERROR: LM Studio validation or verification failed",
}


def fail(code):
    """Report a failure using only a fixed message for ``code``."""
    print(ERROR_MESSAGES.get(code, ERROR_MESSAGES["generic_failure"]), file=sys.stderr)
    return 1


def load_json(path, label):
    try:
        with open(path, "r", encoding="utf-8") as handle:
            return json.load(handle)
    except FileNotFoundError:
        raise ValidationError("file_not_found") from None
    except json.JSONDecodeError:
        raise ValidationError("invalid_json") from None
    except OSError:
        raise ValidationError("unreadable_file") from None


def is_positive_int(value):
    return isinstance(value, int) and not isinstance(value, bool) and value > 0


def validate_descriptor(data):
    errors = []
    if not isinstance(data, dict):
        return ["descriptor root must be a JSON object"]
    if data.get("schemaVersion") != 1:
        errors.append("schemaVersion must be 1")
    host = data.get("host")
    if not isinstance(host, dict):
        errors.append("host must be an object")
    else:
        if not isinstance(host.get("address"), str) or not host["address"]:
            errors.append("host.address must be a non-empty string")
        if not is_positive_int(host.get("port")):
            errors.append("host.port must be a positive integer")
    models = data.get("models")
    if not isinstance(models, list) or not models:
        errors.append("models must be a non-empty array")
        return errors
    seen_ids = set()
    for index, model in enumerate(models):
        prefix = f"models[{index}]"
        if not isinstance(model, dict):
            errors.append(f"{prefix} must be an object")
            continue
        model_id = model.get("id")
        if not isinstance(model_id, str) or not model_id:
            errors.append(f"{prefix}.id must be a non-empty string")
        elif model_id in seen_ids:
            errors.append(f"duplicate model id: {model_id}")
        else:
            seen_ids.add(model_id)
        if not is_positive_int(model.get("contextLength")):
            errors.append(f"{prefix}.contextLength must be a positive integer")
        if model.get("gpuOffload") not in ALLOWED_GPU_OFFLOAD:
            errors.append(
                f"{prefix}.gpuOffload must be one of {sorted(ALLOWED_GPU_OFFLOAD)}"
            )
        if model.get("gpuOffload") == "max" and not is_positive_int(
            model.get("gpuOffloadLayers")
        ):
            errors.append(
                f"{prefix}.gpuOffloadLayers must be a positive integer when gpuOffload is 'max'"
            )
        if not is_positive_int(model.get("parallel")):
            errors.append(f"{prefix}.parallel must be a positive integer")
        if model.get("flashAttention") not in ALLOWED_FLASH_ATTENTION:
            errors.append(
                f"{prefix}.flashAttention must be one of {sorted(ALLOWED_FLASH_ATTENTION)}"
            )
        if not isinstance(model.get("quantization"), str) or not model["quantization"]:
            errors.append(f"{prefix}.quantization must be a non-empty string")
        if not isinstance(model.get("cudaRuntime"), str) or not model["cudaRuntime"]:
            errors.append(f"{prefix}.cudaRuntime must be a non-empty string")
        if not isinstance(model.get("offloadKvCacheToGpu"), bool):
            errors.append(f"{prefix}.offloadKvCacheToGpu must be a boolean")
        inference = model.get("inference")
        if not isinstance(inference, dict):
            errors.append(f"{prefix}.inference must be an object")
        else:
            if inference.get("reasoningEffort") not in ALLOWED_REASONING_EFFORT:
                errors.append(
                    f"{prefix}.inference.reasoningEffort must be one of "
                    f"{sorted(ALLOWED_REASONING_EFFORT)}"
                )
            if not is_positive_int(inference.get("thinkingBudget")):
                errors.append(
                    f"{prefix}.inference.thinkingBudget must be a positive integer"
                )
    return errors


def scan_for_secrets(data):
    """Reject plaintext credentials anywhere in the descriptor.

    Returns a fixed error code, or None when no credential is found.
    """
    text = json.dumps(data, sort_keys=True)
    for pattern in SECRET_PATTERNS:
        if pattern.search(text):
            return "credential_in_descriptor"
    return None


def cross_check_vscode_config(descriptor, vscode_config):
    errors = []
    if not isinstance(vscode_config, list):
        return ["VS Code config root must be an array"]
    vscode_ids = set()
    for provider in vscode_config:
        if not isinstance(provider, dict):
            continue
        for model in provider.get("models", []):
            if isinstance(model, dict) and isinstance(model.get("id"), str):
                vscode_ids.add(model["id"])
    for model in descriptor.get("models", []):
        if model.get("id") not in vscode_ids:
            errors.append(
                f"descriptor model {model.get('id')} is not present in the VS Code config"
            )
    return errors


def _flash_attention_matches(desired, observed):
    """Compare a descriptor flashAttention value with the API's value.

    The GET /api/v1/models response reports flash_attention as a string
    (e.g. "auto"), so string values compare directly. Boolean forms are
    only accepted when the API actually returns a boolean; "auto" is
    never translated to a boolean.
    """
    if isinstance(observed, bool):
        if desired in ("enabled", "true"):
            return observed is True
        if desired in ("disabled", "false"):
            return observed is False
        return False
    if isinstance(observed, str):
        return observed.lower() == desired.lower()
    return False


def compare_live_state(descriptor, payload):
    """Compare a GET /api/v1/models payload against the descriptor.

    Returns (problems, unverified). A setting is only reported as
    verified when the API response actually provides it; missing or
    malformed fields are problems, never silent passes. GPU offload is
    always unverified: the API response does not expose the GPU layer
    count.

    The response shape (LM Studio 0.4.3.2) is:

        {"models": [{"key": ..., "quantization": {"name": ...},
                     "loaded_instances": [{"id": ..., "config": {...}}]}]}
    """
    problems = []
    unverified = []
    if not isinstance(payload, dict) or not isinstance(payload.get("models"), list):
        return ["response root must be an object with a 'models' array"], unverified

    entries = {}
    for entry in payload["models"]:
        if isinstance(entry, dict) and isinstance(entry.get("key"), str):
            entries[entry["key"]] = entry

    for model in descriptor.get("models", []):
        model_id = model["id"]
        entry = entries.get(model_id)
        if entry is None:
            problems.append(f"{model_id}: not present in GET /api/v1/models response")
            continue
        instances = entry.get("loaded_instances")
        if not isinstance(instances, list) or not instances:
            problems.append(f"{model_id}: no loaded instances")
            continue
        instance = next(
            (
                item
                for item in instances
                if isinstance(item, dict) and item.get("id") == model_id
            ),
            None,
        )
        if instance is None:
            problems.append(
                f"{model_id}: no loaded instance with id {model_id!r}"
            )
            continue
        config = instance.get("config")
        if not isinstance(config, dict):
            problems.append(f"{model_id}: loaded instance has no config object")
            continue

        if config.get("context_length") != model["contextLength"]:
            problems.append(
                f"{model_id}: context_length observed {config.get('context_length')}, "
                f"desired {model['contextLength']}"
            )
        if config.get("parallel") != model["parallel"]:
            problems.append(
                f"{model_id}: parallel observed {config.get('parallel')}, "
                f"desired {model['parallel']}"
            )
        if not _flash_attention_matches(
            model["flashAttention"], config.get("flash_attention")
        ):
            problems.append(
                f"{model_id}: flash_attention observed {config.get('flash_attention')}, "
                f"desired {model['flashAttention']}"
            )
        quantization = entry.get("quantization")
        observed_quantization = (
            quantization.get("name") if isinstance(quantization, dict) else None
        )
        if observed_quantization != model["quantization"]:
            problems.append(
                f"{model_id}: quantization observed {observed_quantization}, "
                f"desired {model['quantization']}"
            )
        if config.get("offload_kv_cache_to_gpu") != model["offloadKvCacheToGpu"]:
            problems.append(
                f"{model_id}: offload_kv_cache_to_gpu observed "
                f"{config.get('offload_kv_cache_to_gpu')}, "
                f"desired {model['offloadKvCacheToGpu']}"
            )
        # The API response does not expose the GPU layer count, so
        # gpuOffload/gpuOffloadLayers can never be verified from it.
        unverified.append(
            f"{model_id}: gpuOffload ({model.get('gpuOffload')}, "
            f"{model.get('gpuOffloadLayers')} layers) is not exposed by "
            "GET /api/v1/models; UNVERIFIED"
        )
        # Inference-time settings are per-request and not exposed by
        # GET /api/v1/models; never claim them verified from a load check.
        inference = model.get("inference") or {}
        unverified.append(
            f"{model_id}: inference.reasoningEffort "
            f"({inference.get('reasoningEffort')}) and "
            f"inference.thinkingBudget ({inference.get('thinkingBudget')}) "
            "are per-request settings not exposed by GET /api/v1/models; "
            "UNVERIFIED"
        )
    return problems, unverified


def verify_live(descriptor, base_url, quiet=False):
    payload, error_code = fetch_live_payload(base_url)
    if error_code:
        return fail(error_code)
    problems, unverified = compare_live_state(descriptor, payload)
    if not quiet:
        for note in unverified:
            print(f"{ICON_WARNING} UNVERIFIED: {note}")
    if problems:
        for problem in problems:
            print(f"{ICON_ERROR} MISMATCH: {problem}")
        return 1
    print(f"{ICON_OK} OK: live state matches descriptor")
    return 0


def fetch_live_payload(base_url):
    """Single authenticated GET /api/v1/models. Returns (payload, error_code)."""
    token = os.environ.get("LM_STUDIO_API_TOKEN")
    if not token:
        return None, "missing_token"
    url = base_url.rstrip("/") + "/api/v1/models"
    request = urllib.request.Request(
        url, headers={"Authorization": f"Bearer {token}"}, method="GET"
    )
    try:
        with urllib.request.urlopen(request, timeout=10) as response:
            return json.load(response), None
    except urllib.error.HTTPError:
        return None, "http_error"
    except urllib.error.URLError:
        return None, "connection_error"
    except json.JSONDecodeError:
        return None, "invalid_json_response"


def plan(descriptor, base_url, quiet=False):
    """Read-only reconciliation plan. Never loads, unloads, or restarts.

    Load-time drift (context_length, parallel, flash_attention,
    quantization, offload_kv_cache_to_gpu) can only be fixed by a
    Windows-local `lms load` reload, which this function never performs.
    Inference-time drift is per-request and needs no reload. GPU offload
    and inference settings are not exposed by the API, so they are
    reported UNVERIFIED, never assumed in sync.
    """
    payload, error_code = fetch_live_payload(base_url)
    if error_code:
        return fail(error_code)
    problems, unverified = compare_live_state(descriptor, payload)
    if not quiet:
        for note in unverified:
            print(f"{ICON_WARNING} UNVERIFIED: {note}")
    if problems:
        for problem in problems:
            print(f"{ICON_WARNING} DRIFT: {problem}")
        print(
            f"{ICON_INFO} PLAN: load-time drift detected. No change made. "
            "Reload on the Windows host only, with explicit approval, "
            "via tools/lmstudio/load-muse-glimmer.ps1 after "
            "-EstimateOnly. Inference-time settings need no reload."
        )
        return 1
    print(f"{ICON_OK} PLAN: no load-time drift; no action required (no reload).")
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--descriptor", required=True, help="Path to models.json")
    parser.add_argument(
        "--vscode-config", help="Optional path to tools/lmstudio/config.json"
    )
    parser.add_argument(
        "--check", action="store_true", help="Validate only (default behaviour)"
    )
    parser.add_argument(
        "--verify-live",
        action="store_true",
        help="Also GET /api/v1/models and compare observed vs. desired state",
    )
    parser.add_argument(
        "--plan",
        action="store_true",
        help="Read-only: validate, then GET /api/v1/models and report "
        "whether a load-time reload would be needed. Never loads, "
        "unloads, or restarts a model.",
    )
    parser.add_argument(
        "--base-url",
        default="http://10.89.12.50:1234",
        help="LM Studio base URL for --verify-live",
    )
    parser.add_argument(
        "--quiet",
        action="store_true",
        help="Suppress informational output (UNVERIFIED notes and the "
        "descriptor-valid line). Errors, mismatches, drift, and the "
        "final verdict always print. Make passes this unless VERBOSE >= 1.",
    )
    args = parser.parse_args(argv)

    try:
        descriptor = load_json(args.descriptor, "descriptor")
    except ValidationError as exc:
        return fail(exc.code)

    secret_error = scan_for_secrets(descriptor)
    if secret_error:
        return fail(secret_error)

    errors = validate_descriptor(descriptor)
    if args.vscode_config:
        try:
            vscode_config = load_json(args.vscode_config, "VS Code config")
        except ValidationError as exc:
            return fail(exc.code)
        errors.extend(cross_check_vscode_config(descriptor, vscode_config))
    if errors:
        for error in errors:
            print(f"{ICON_ERROR} ERROR: {error}", file=sys.stderr)
        return 1

    if not args.quiet:
        print(f"{ICON_OK} OK: {args.descriptor} is valid")
    if args.plan:
        return plan(descriptor, args.base_url, quiet=args.quiet)
    if args.verify_live:
        return verify_live(descriptor, args.base_url, quiet=args.quiet)
    return 0


if __name__ == "__main__":
    sys.exit(main())
