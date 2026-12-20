#!/usr/bin/env python3
"""Tests for scripts/lmstudio-models.py.

Uses the actual LM Studio 0.4.3.2 GET /api/v1/models response shape:

    {"models": [{"key": ..., "quantization": {"name": ...},
                 "loaded_instances": [{"id": ..., "config": {...}}]}]}

Read-only and offline: no network access, no model is loaded or unloaded.
"""

import copy
import importlib.util
import io
import json
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parent.parent
SCRIPT_PATH = REPO_ROOT / "scripts" / "lmstudio-models.py"
DESCRIPTOR_PATH = REPO_ROOT / "tools" / "lmstudio" / "models.json"

_spec = importlib.util.spec_from_file_location("lmstudio_models", SCRIPT_PATH)
lmstudio_models = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(lmstudio_models)

# The actual GET /api/v1/models response for the running Glimmer instance.
ACTUAL_RESPONSE = {
    "models": [
        {
            "key": "meta/muse-glimmer-1.5",
            "quantization": {"name": "Q4_K"},
            "loaded_instances": [
                {
                    "id": "meta/muse-glimmer-1.5",
                    "config": {
                        "context_length": 131072,
                        "parallel": 1,
                        "flash_attention": "auto",
                        "offload_kv_cache_to_gpu": True,
                    },
                }
            ],
        }
    ]
}


def load_descriptor():
    with open(DESCRIPTOR_PATH, encoding="utf-8") as handle:
        return json.load(handle)


class CompareLiveStateTests(unittest.TestCase):
    def setUp(self):
        self.descriptor = load_descriptor()
        self.payload = copy.deepcopy(ACTUAL_RESPONSE)

    def test_actual_response_matches_descriptor(self):
        problems, unverified = lmstudio_models.compare_live_state(
            self.descriptor, self.payload
        )
        self.assertEqual(problems, [])
        self.assertEqual(len(unverified), 1)
        self.assertIn("gpuOffload", unverified[0])
        self.assertIn("UNVERIFIED", unverified[0])

    def test_context_length_mismatch(self):
        self.payload["models"][0]["loaded_instances"][0]["config"][
            "context_length"
        ] = 32768
        problems, _ = lmstudio_models.compare_live_state(self.descriptor, self.payload)
        self.assertTrue(any("context_length" in p for p in problems))

    def test_parallel_mismatch(self):
        self.payload["models"][0]["loaded_instances"][0]["config"]["parallel"] = 2
        problems, _ = lmstudio_models.compare_live_state(self.descriptor, self.payload)
        self.assertTrue(any("parallel" in p for p in problems))

    def test_flash_attention_mismatch(self):
        self.payload["models"][0]["loaded_instances"][0]["config"][
            "flash_attention"
        ] = "enabled"
        problems, _ = lmstudio_models.compare_live_state(self.descriptor, self.payload)
        self.assertTrue(any("flash_attention" in p for p in problems))

    def test_quantization_mismatch(self):
        self.payload["models"][0]["quantization"]["name"] = "Q8_0"
        problems, _ = lmstudio_models.compare_live_state(self.descriptor, self.payload)
        self.assertTrue(any("quantization" in p for p in problems))

    def test_offload_kv_cache_mismatch(self):
        self.payload["models"][0]["loaded_instances"][0]["config"][
            "offload_kv_cache_to_gpu"
        ] = False
        problems, _ = lmstudio_models.compare_live_state(self.descriptor, self.payload)
        self.assertTrue(any("offload_kv_cache_to_gpu" in p for p in problems))

    def test_missing_field_is_mismatch_not_pass(self):
        del self.payload["models"][0]["loaded_instances"][0]["config"]["parallel"]
        problems, _ = lmstudio_models.compare_live_state(self.descriptor, self.payload)
        self.assertTrue(any("parallel" in p for p in problems))

    def test_model_not_present(self):
        self.payload["models"] = []
        problems, _ = lmstudio_models.compare_live_state(self.descriptor, self.payload)
        self.assertTrue(any("not present" in p for p in problems))

    def test_no_loaded_instances(self):
        self.payload["models"][0]["loaded_instances"] = []
        problems, _ = lmstudio_models.compare_live_state(self.descriptor, self.payload)
        self.assertTrue(any("no loaded instances" in p for p in problems))

    def test_loaded_instance_id_mismatch(self):
        self.payload["models"][0]["loaded_instances"][0]["id"] = "other-instance"
        problems, _ = lmstudio_models.compare_live_state(self.descriptor, self.payload)
        self.assertTrue(any("no loaded instance with id" in p for p in problems))

    def test_malformed_root(self):
        problems, _ = lmstudio_models.compare_live_state(self.descriptor, {})
        self.assertEqual(len(problems), 1)

    def test_gpu_offload_always_unverified(self):
        # Even a perfect match must not claim GPU offload is verified.
        _, unverified = lmstudio_models.compare_live_state(
            self.descriptor, self.payload
        )
        self.assertTrue(all("UNVERIFIED" in note for note in unverified))


class FlashAttentionMatchTests(unittest.TestCase):
    def test_string_auto_matches(self):
        self.assertTrue(lmstudio_models._flash_attention_matches("auto", "auto"))

    def test_string_auto_does_not_match_boolean(self):
        self.assertFalse(lmstudio_models._flash_attention_matches("auto", True))

    def test_boolean_matches_enabled_disabled(self):
        self.assertTrue(lmstudio_models._flash_attention_matches("enabled", True))
        self.assertTrue(lmstudio_models._flash_attention_matches("disabled", False))
        self.assertFalse(lmstudio_models._flash_attention_matches("enabled", False))


class ValidateDescriptorTests(unittest.TestCase):
    def test_real_descriptor_is_valid(self):
        self.assertEqual(lmstudio_models.validate_descriptor(load_descriptor()), [])

    def test_missing_offload_kv_cache_to_gpu_rejected(self):
        descriptor = load_descriptor()
        del descriptor["models"][0]["offloadKvCacheToGpu"]
        errors = lmstudio_models.validate_descriptor(descriptor)
        self.assertTrue(any("offloadKvCacheToGpu" in e for e in errors))

    def test_non_boolean_offload_kv_cache_to_gpu_rejected(self):
        descriptor = load_descriptor()
        descriptor["models"][0]["offloadKvCacheToGpu"] = "true"
        errors = lmstudio_models.validate_descriptor(descriptor)
        self.assertTrue(any("offloadKvCacheToGpu" in e for e in errors))

    def test_parallel_boolean_rejected(self):
        descriptor = load_descriptor()
        descriptor["models"][0]["parallel"] = True
        errors = lmstudio_models.validate_descriptor(descriptor)
        self.assertTrue(any("parallel" in e for e in errors))

    def test_parallel_zero_rejected(self):
        descriptor = load_descriptor()
        descriptor["models"][0]["parallel"] = 0
        errors = lmstudio_models.validate_descriptor(descriptor)
        self.assertTrue(any("parallel" in e for e in errors))

    def test_parallel_negative_rejected(self):
        descriptor = load_descriptor()
        descriptor["models"][0]["parallel"] = -1
        errors = lmstudio_models.validate_descriptor(descriptor)
        self.assertTrue(any("parallel" in e for e in errors))

    def test_parallel_missing_rejected(self):
        descriptor = load_descriptor()
        del descriptor["models"][0]["parallel"]
        errors = lmstudio_models.validate_descriptor(descriptor)
        self.assertTrue(any("parallel" in e for e in errors))

    def test_parallel_string_rejected(self):
        descriptor = load_descriptor()
        descriptor["models"][0]["parallel"] = "1"
        errors = lmstudio_models.validate_descriptor(descriptor)
        self.assertTrue(any("parallel" in e for e in errors))

    def test_parallel_positive_integer_accepted(self):
        descriptor = load_descriptor()
        descriptor["models"][0]["parallel"] = 2
        self.assertEqual(lmstudio_models.validate_descriptor(descriptor), [])


class PowerShellLoaderTests(unittest.TestCase):
    """Structural checks for tools/lmstudio/load-muse-glimmer.ps1.

    PowerShell is not available on the Linux host, so the script cannot be
    executed here. These tests assert the required behavior is present in
    the source: parallel is read/validated/passed, and a real load is
    guarded against an already-running model without ever unloading.
    """

    @classmethod
    def setUpClass(cls):
        cls.script = (
            REPO_ROOT / "tools" / "lmstudio" / "load-muse-glimmer.ps1"
        ).read_text(encoding="utf-8")

    def test_reads_parallel_from_descriptor(self):
        self.assertIn("$model.parallel", self.script)

    def test_validates_parallel_as_positive_integer_rejecting_booleans(self):
        self.assertIn("$model.parallel -is [bool]", self.script)
        self.assertIn("$model.parallel -le 0", self.script)

    def test_passes_parallel_to_lms_load(self):
        self.assertIn("'--parallel', $model.parallel", self.script)

    def test_already_running_guard_before_load(self):
        guard = self.script.index("Test-ModelRunning")
        load = self.script.index("'load', $model.id")
        self.assertLess(guard, load)
        self.assertIn("if (-not $EstimateOnly)", self.script)

    def test_guard_fails_safely_without_unloading(self):
        self.assertIn("is already running", self.script)
        self.assertIn("Could not determine whether", self.script)
        self.assertNotIn("lms unload", self.script)
        self.assertNotIn("'unload'", self.script)

    def test_estimate_only_skips_guard(self):
        guard_block = self.script[
            self.script.index("if (-not $EstimateOnly)"):self.script.index("$args = @('load'")
        ]
        self.assertIn("Test-ModelRunning", guard_block)
        self.assertIn("'--estimate-only'", self.script)

    def test_ps_json_parser_is_testable_and_deterministic(self):
        self.assertIn("function Test-ModelRunning", self.script)
        # Verified LM Studio 0.4.3.2 shape: a JSON array matched on the
        # exact `identifier` field only.
        self.assertIn("$parsed -isnot [System.Array]", self.script)
        self.assertIn("$entry.PSObject.Properties['identifier']", self.script)
        self.assertIn("$identifierProperty.Value -eq $ModelId", self.script)
        # No recursive any-string matching and no text fallback.
        self.assertNotIn("Test-EntryMatchesModelId", self.script)
        self.assertNotIn("Test-ModelRunningInText", self.script)
        self.assertNotIn("& lms ps 2>$null", self.script)
        # Malformed/unexpected output must yield $null (unknown), not a guess.
        self.assertIn("return $null", self.script)

    def test_ps_json_exit_code_checked_immediately(self):
        guard_block = self.script[
            self.script.index("if (-not $EstimateOnly)"):self.script.index("$args = @('load'")
        ]
        ps_call = guard_block.index("& lms ps --json")
        exit_check = guard_block.index("if ($LASTEXITCODE -ne 0)")
        parse_call = guard_block.index("Test-ModelRunning")
        self.assertLess(ps_call, exit_check)
        self.assertLess(exit_check, parse_call)
        self.assertIn("'lms ps --json' failed with exit code", guard_block)

    def test_empty_array_is_valid_not_running(self):
        # The parser must not reject an empty array as unknown: the
        # loop over $parsed simply finds no match and returns $false.
        parser = self.script[
            self.script.index("function Test-ModelRunning"):self.script.index(
                "$descriptorPath = Join-Path"
            )
        ]
        self.assertNotIn("$parsed.Count -eq 0", parser)
        self.assertNotIn("$entries.Count -eq 0", parser)
        self.assertIn("return $false", parser)


class _FakeResponse(io.StringIO):
    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()
        return False


class FailErrorCodeTests(unittest.TestCase):
    """fail() must only ever print fixed messages, never caller data."""

    def test_fail_prints_fixed_message_and_returns_1(self):
        stderr = io.StringIO()
        with mock.patch.object(sys, "stderr", stderr):
            self.assertEqual(lmstudio_models.fail("missing_token"), 1)
        self.assertEqual(
            stderr.getvalue(),
            "ERROR: LM_STUDIO_API_TOKEN is not configured\n",
        )

    def test_fail_unknown_code_falls_back_to_generic_message(self):
        stderr = io.StringIO()
        with mock.patch.object(sys, "stderr", stderr):
            self.assertEqual(lmstudio_models.fail("attacker-controlled"), 1)
        self.assertNotIn("attacker-controlled", stderr.getvalue())
        self.assertIn("ERROR:", stderr.getvalue())

    def test_load_json_missing_file_raises_fixed_code(self):
        with self.assertRaises(lmstudio_models.ValidationError) as ctx:
            lmstudio_models.load_json("/nonexistent/models.json", "descriptor")
        self.assertEqual(ctx.exception.code, "file_not_found")

    def test_scan_for_secrets_returns_fixed_code(self):
        self.assertEqual(
            lmstudio_models.scan_for_secrets({"note": "api_key=hunter2"}),
            "credential_in_descriptor",
        )
        self.assertIsNone(lmstudio_models.scan_for_secrets({"id": "model"}))


class VerifyLiveTests(unittest.TestCase):
    def test_verify_live_reports_unverified_gpu_offload(self):
        def fake_urlopen(request, timeout=None):
            self.assertEqual(request.get_method(), "GET")
            self.assertTrue(request.full_url.endswith("/api/v1/models"))
            self.assertTrue(request.headers.get("Authorization", "").startswith("Bearer "))
            return _FakeResponse(json.dumps(ACTUAL_RESPONSE))

        with mock.patch.dict(os.environ, {"LM_STUDIO_API_TOKEN": "test-token"}), mock.patch.object(
            lmstudio_models.urllib.request, "urlopen", fake_urlopen
        ):
            self.assertEqual(
                lmstudio_models.verify_live(load_descriptor(), "http://10.89.12.50:1234"),
                0,
            )

    def test_verify_live_requires_token(self):
        with mock.patch.dict(os.environ, {}, clear=True):
            self.assertEqual(
                lmstudio_models.verify_live(load_descriptor(), "http://10.89.12.50:1234"),
                1,
            )


if __name__ == "__main__":
    unittest.main()
