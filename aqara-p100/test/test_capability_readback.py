#!/usr/bin/env python3
"""Offline tests for G4a comparison (no account access)."""
import copy
import importlib.util
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("compare_capabilities", ROOT / "scripts" / "compare_capabilities.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class ReadbackTests(unittest.TestCase):
    def setUp(self):
        self.identity = f"{module.NS}.aqaraP100Configuration"
        self.definition = module.load(ROOT / "capabilities" / "aqaraP100Configuration.json")
        self.actual = dict(copy.deepcopy(self.definition), id=self.identity, version=1, status="proposed")
        self.presentation = module.load(ROOT / "presentations" / "aqaraP100Configuration.json")

    def test_inventory_and_all_contracts(self):
        module.preflight(ROOT)
        for name in module.NAMES:
            identity = f"{module.NS}.{name}"
            definition = module.load(ROOT / "capabilities" / f"{name}.json")
            presentation = module.load(ROOT / "presentations" / f"{name}.json")
            self.assertTrue(module.compare("definition", identity, definition,
                dict(copy.deepcopy(definition), id=identity, version=1, status="proposed")))
            self.assertTrue(module.compare("presentation", identity, presentation, copy.deepcopy(presentation)))

    def test_identity_version_and_schema_drift(self):
        for key, value in (("id", "other.id"), ("version", 2), ("version", True),
                           ("commands", {}), ("attributes", {}), ("name", "wrong"),
                           ("unexpected", {})):
            with self.subTest(key=key):
                actual = dict(self.actual, **{key: value})
                with self.assertRaises(ValueError):
                    module.compare("definition", self.identity, self.definition, actual)

    def test_nested_contract_drift(self):
        self.actual["commands"]["confirmOperatingMode"]["arguments"][0]["schema"]["enum"].reverse()
        with self.assertRaises(ValueError):
            module.compare("definition", self.identity, self.definition, self.actual)

    def test_presentation_order_and_routine_actions(self):
        for change in ("order", "actions", "missing"):
            with self.subTest(change=change):
                actual = copy.deepcopy(self.presentation)
                if change == "order":
                    actual["detailView"].reverse()
                elif change == "actions":
                    actual["automation"]["actions"] = [{"label": "unexpected"}]
                else:
                    del actual["dashboard"]
                with self.assertRaises(ValueError):
                    module.compare("presentation", self.identity, self.presentation, actual)

    def test_object_key_order(self):
        actual = dict(reversed(list(self.actual.items())))
        self.assertTrue(module.compare("definition", self.identity, self.definition, actual))


if __name__ == "__main__":
    unittest.main()
