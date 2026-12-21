#!/usr/bin/env python3
"""Unit tests for scripts/authentik-code-server.py (stdlib unittest only).

The script's API layer (api/list_all/find_by_name) is mocked, so these
tests exercise only the provisioning logic — no live authentik calls.
"""

import importlib.util
import os
import unittest
from unittest import mock

SCRIPT = os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
    "scripts", "authentik-code-server.py",
)

spec = importlib.util.spec_from_file_location("authentik_code_server", SCRIPT)
acs = importlib.util.module_from_spec(spec)
spec.loader.exec_module(acs)

GROUP_PK = "8a209213-7232-42fb-b04a-9747d00fedf0"
POLICY_PK = "72d02591-a0d4-4f4c-8e85-93129ece78f5"
APP_PBM = "54623e84-88e1-405f-8093-4b0240346845"
EXPRESSION = f'return request.user.all_groups().filter(pk="{GROUP_PK}",).exists()'


def paged(results):
    # list_all() returns the bare results list, not the paged envelope.
    return results


class ResolveGroupTests(unittest.TestCase):
    def test_missing_group_aborts(self):
        with mock.patch.object(acs, "list_all", return_value=paged([])) as list_all:
            with self.assertRaises(SystemExit) as ctx:
                acs.resolve_group("code-server")
        self.assertIn("not found", str(ctx.exception))
        list_all.assert_called_once_with("/core/groups/", {"search": "code-server"})

    def test_substring_match_is_not_accepted(self):
        # search= is a substring query; only an exact name match counts.
        with mock.patch.object(
            acs, "list_all",
            return_value=paged([{"name": "code-server-admins", "pk": "other"}]),
        ):
            with self.assertRaises(SystemExit):
                acs.resolve_group("code-server")

    def test_exact_match_returned(self):
        group = {"name": "code-server", "pk": GROUP_PK}
        with mock.patch.object(acs, "list_all", return_value=paged([group])):
            self.assertEqual(acs.resolve_group("code-server"), group)


class EnsurePolicyTests(unittest.TestCase):
    def test_creates_when_absent(self):
        with mock.patch.object(acs, "find_by_name", return_value=None), \
             mock.patch.object(acs, "api", return_value={"pk": POLICY_PK}) as api:
            policy = acs.ensure_policy("p", EXPRESSION)
        self.assertEqual(policy["pk"], POLICY_PK)
        api.assert_called_once_with(
            "POST", "/policies/expression/", {"name": "p", "expression": EXPRESSION})

    def test_updates_stale_expression(self):
        existing = {"pk": POLICY_PK, "expression": "return True"}
        with mock.patch.object(acs, "find_by_name", return_value=existing), \
             mock.patch.object(acs, "api", return_value=existing) as api:
            acs.ensure_policy("p", EXPRESSION)
        api.assert_called_once_with(
            "PATCH", f"/policies/expression/{POLICY_PK}/", {"expression": EXPRESSION})

    def test_reuses_matching_policy_without_mutation(self):
        existing = {"pk": POLICY_PK, "expression": EXPRESSION}
        with mock.patch.object(acs, "find_by_name", return_value=existing), \
             mock.patch.object(acs, "api") as api:
            self.assertEqual(acs.ensure_policy("p", EXPRESSION), existing)
        api.assert_not_called()


class EnsureBindingTests(unittest.TestCase):
    def test_creates_enabled_binding_when_absent(self):
        with mock.patch.object(acs, "list_all", return_value=paged([])), \
             mock.patch.object(acs, "api") as api:
            acs.ensure_binding(APP_PBM, POLICY_PK)
        api.assert_called_once_with("POST", "/policies/bindings/", {
            "target": APP_PBM, "policy": POLICY_PK, "order": 0, "enabled": True})

    def test_reenables_disabled_binding(self):
        binding = {"pk": "b1", "target": APP_PBM, "policy": POLICY_PK,
                   "enabled": False}
        with mock.patch.object(acs, "list_all", return_value=paged([binding])), \
             mock.patch.object(acs, "api") as api:
            acs.ensure_binding(APP_PBM, POLICY_PK)
        api.assert_called_once_with("PATCH", "/policies/bindings/b1/", {"enabled": True})

    def test_enabled_binding_left_untouched(self):
        binding = {"pk": "b1", "target": APP_PBM, "policy": POLICY_PK,
                   "enabled": True}
        with mock.patch.object(acs, "list_all", return_value=paged([binding])), \
             mock.patch.object(acs, "api") as api:
            acs.ensure_binding(APP_PBM, POLICY_PK)
        api.assert_not_called()

    def test_binding_for_other_policy_does_not_satisfy(self):
        # A binding exists for the target, but references a different
        # policy: the expected policy must still be bound.
        other = {"pk": "b1", "target": APP_PBM, "policy": "someone-else",
                 "enabled": True}
        with mock.patch.object(acs, "list_all", return_value=paged([other])), \
             mock.patch.object(acs, "api") as api:
            acs.ensure_binding(APP_PBM, POLICY_PK)
        api.assert_called_once_with("POST", "/policies/bindings/", {
            "target": APP_PBM, "policy": POLICY_PK, "order": 0, "enabled": True})

    def test_binding_for_other_target_does_not_satisfy(self):
        other = {"pk": "b1", "target": "other-app", "policy": POLICY_PK,
                 "enabled": True}
        with mock.patch.object(acs, "list_all", return_value=paged([other])), \
             mock.patch.object(acs, "api") as api:
            acs.ensure_binding(APP_PBM, POLICY_PK)
        api.assert_called_once_with("POST", "/policies/bindings/", {
            "target": APP_PBM, "policy": POLICY_PK, "order": 0, "enabled": True})


class MainFailClosedTests(unittest.TestCase):
    def test_missing_group_aborts_before_any_mutation(self):
        with mock.patch.object(acs, "TOKEN", "test-token"), \
             mock.patch.object(acs, "resolve_group",
                               side_effect=SystemExit("group not found")), \
             mock.patch.object(acs, "api") as api, \
             mock.patch.object(acs, "find_by_name") as find_by_name, \
             mock.patch.object(acs, "list_all") as list_all:
            with self.assertRaises(SystemExit):
                acs.main()
        api.assert_not_called()
        find_by_name.assert_not_called()
        list_all.assert_not_called()


if __name__ == "__main__":
    unittest.main()
