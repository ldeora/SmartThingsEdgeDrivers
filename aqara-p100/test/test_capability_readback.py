#!/usr/bin/env python3
"""Offline tests for G4a comparison (no account access)."""
import copy
import importlib.util
import json
import os
import subprocess
import tempfile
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

    def test_ephemeral_metadata(self):
        self.assertTrue(module.compare("definition", self.identity, self.definition, self.actual))
        self.actual["ephemeral"] = False
        self.assertTrue(module.compare("definition", self.identity, self.definition, self.actual))
        for value in (True, 0, 0.0, None, "false", [], {}):
            with self.subTest(value=value):
                self.actual["ephemeral"] = value
                with self.assertRaisesRegex(ValueError, "differs at ephemeral"):
                    module.compare("definition", self.identity, self.definition, self.actual)
        presentation = dict(self.presentation, ephemeral=False)
        with self.assertRaisesRegex(ValueError, "unexpected top-level keys"):
            module.compare("presentation", self.identity, self.presentation, presentation)

    def test_command_sensitive_false_service_default(self):
        for command in self.actual["commands"].values():
            command["sensitive"] = False
        before = copy.deepcopy(self.actual)
        self.assertEqual(len(self.actual["commands"]), 7)
        self.assertTrue(module.compare("definition", self.identity, self.definition, self.actual))
        self.assertEqual(self.actual, before)
        self.assertTrue(all("sensitive" not in command for command in self.definition["commands"].values()))

    def test_command_sensitive_other_values_rejected(self):
        for value in (True, 0, 0.0, None, "false", [], {}):
            with self.subTest(value=value):
                actual = copy.deepcopy(self.actual)
                actual["commands"]["confirmOperatingMode"]["sensitive"] = value
                with self.assertRaisesRegex(ValueError, "differs at commands"):
                    module.compare("definition", self.identity, self.definition, actual)

    def test_command_normalization_does_not_hide_drift(self):
        for change in ("extra", "missing", "argument", "unknown-field", "nested"):
            with self.subTest(change=change):
                actual = copy.deepcopy(self.actual)
                for command in actual["commands"].values():
                    command["sensitive"] = False
                commands = actual["commands"]
                if change == "extra":
                    commands["unexpected"] = {"name": "unexpected", "arguments": [], "sensitive": False}
                elif change == "missing":
                    del commands["retryPending"]
                elif change == "argument":
                    commands["confirmOperatingMode"]["arguments"][0]["schema"]["enum"].reverse()
                elif change == "unknown-field":
                    commands["retryPending"]["unknown"] = False
                else:
                    commands["confirmOperatingMode"]["arguments"][0]["sensitive"] = False
                with self.assertRaisesRegex(ValueError, "differs at commands"):
                    module.compare("definition", self.identity, self.definition, actual)

    def test_explicit_reviewed_sensitive_is_not_normalized(self):
        expected = copy.deepcopy(self.definition)
        expected["commands"]["retryPending"]["sensitive"] = True
        actual = copy.deepcopy(self.actual)
        actual["commands"]["retryPending"]["sensitive"] = False
        with self.assertRaisesRegex(ValueError, "differs at commands"):
            module.compare("definition", self.identity, expected, actual)

    def test_nested_contract_drift(self):
        self.actual["commands"]["confirmOperatingMode"]["arguments"][0]["schema"]["enum"].reverse()
        with self.assertRaises(ValueError) as caught:
            module.compare("definition", self.identity, self.definition, self.actual)
        message = str(caught.exception)
        self.assertIn("differs at commands", message)
        self.assertIn("--- reviewed", message)
        self.assertIn("+++ readback", message)
        self.assertIn('-            "doorWindow",', message)
        self.assertIn('+            "object",', message)

    def test_missing_field_diff(self):
        actual = dict(self.actual)
        del actual["commands"]
        with self.assertRaises(ValueError) as caught:
            module.compare("definition", self.identity, self.definition, actual)
        self.assertIn("+<missing>", str(caught.exception))

    def test_diff_is_bounded(self):
        with self.assertRaises(ValueError) as caught:
            module.mismatch(self.identity, "definition", "attributes",
                            {"attributes": list(range(200))},
                            {"attributes": list(range(200, 400))})
        lines = str(caught.exception).splitlines()
        self.assertLessEqual(len(lines), 82)
        self.assertIn("further diff lines omitted", lines[-1])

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


class PresentationDefaultsTests(unittest.TestCase):
    @staticmethod
    def service_defaults(presentation):
        actual = copy.deepcopy(presentation)
        actual["dashboard"]["panelItems"] = actual["dashboard"].pop("basicPlus")
        for condition in actual["automation"]["conditions"]:
            condition["list"]["multiSelectable"] = False
        for item in actual["detailView"]:
            command = item.get("list", {}).get("command", {})
            if command.get("name") == "confirmOperatingMode":
                for alternative in command["alternatives"]:
                    alternative["type"] = "active"
        return actual

    def setUp(self):
        self.identity = f"{module.NS}.aqaraP100Configuration"
        self.expected = module.load(ROOT / "presentations" / "aqaraP100Configuration.json")
        self.actual = self.service_defaults(self.expected)

    def test_all_six_observed_service_shapes(self):
        for name in module.NAMES:
            with self.subTest(name=name):
                expected = module.load(ROOT / "presentations" / f"{name}.json")
                actual = self.service_defaults(expected)
                before = copy.deepcopy(actual)
                reviewed = copy.deepcopy(expected)
                self.assertTrue(module.compare("presentation", f"{module.NS}.{name}", expected, actual))
                self.assertEqual(actual, before)
                self.assertEqual(expected, reviewed)

    def test_dashboard_rename_only_when_both_empty(self):
        for value in (None, {}, False, [1]):
            with self.subTest(value=value):
                actual = copy.deepcopy(self.actual)
                actual["dashboard"]["panelItems"] = value
                with self.assertRaisesRegex(ValueError, "differs at dashboard"):
                    module.compare("presentation", self.identity, self.expected, actual)
        actual = copy.deepcopy(self.actual)
        actual["dashboard"]["basicPlus"] = []
        with self.assertRaisesRegex(ValueError, "differs at dashboard"):
            module.compare("presentation", self.identity, self.expected, actual)
        expected = copy.deepcopy(self.expected)
        expected["dashboard"]["basicPlus"] = [{"label": "required"}]
        with self.assertRaisesRegex(ValueError, "differs at dashboard"):
            module.compare("presentation", self.identity, expected, self.actual)

    def test_condition_default_is_literal_false_and_only_on_reviewed_path(self):
        for value in (True, 0, 0.0, None, "false", [], {}):
            with self.subTest(value=value):
                actual = copy.deepcopy(self.actual)
                actual["automation"]["conditions"][0]["list"]["multiSelectable"] = value
                with self.assertRaisesRegex(ValueError, "differs at automation"):
                    module.compare("presentation", self.identity, self.expected, actual)
        actual = copy.deepcopy(self.actual)
        actual["detailView"][0]["list"]["multiSelectable"] = False
        with self.assertRaisesRegex(ValueError, "differs at detailView"):
            module.compare("presentation", self.identity, self.expected, actual)

    def test_command_type_default_and_alternative_drift(self):
        for change in ("inactive", "null", "reorder", "extra", "missing", "label", "unknown", "state"):
            with self.subTest(change=change):
                actual = copy.deepcopy(self.actual)
                listing = actual["detailView"][0]["list"]
                alternatives = listing["command"]["alternatives"]
                if change == "inactive":
                    alternatives[0]["type"] = "inactive"
                elif change == "null":
                    alternatives[0]["type"] = None
                elif change == "reorder":
                    alternatives.reverse()
                elif change == "extra":
                    alternatives.append({"key": "other", "value": "Other", "type": "active"})
                elif change == "missing":
                    alternatives.pop()
                elif change == "label":
                    alternatives[0]["value"] = "Unexpected"
                elif change == "unknown":
                    alternatives[0]["unexpected"] = True
                else:
                    listing["state"]["alternatives"][0]["type"] = "active"
                with self.assertRaisesRegex(ValueError, "differs at detailView"):
                    module.compare("presentation", self.identity, self.expected, actual)

    def test_explicit_reviewed_defaults_remain_strict(self):
        expected = copy.deepcopy(self.expected)
        expected["automation"]["conditions"][0]["list"]["multiSelectable"] = True
        with self.assertRaisesRegex(ValueError, "differs at automation"):
            module.compare("presentation", self.identity, expected, self.actual)
        expected = copy.deepcopy(self.expected)
        expected["detailView"][0]["list"]["command"]["alternatives"][0]["type"] = "inactive"
        with self.assertRaisesRegex(ValueError, "differs at detailView"):
            module.compare("presentation", self.identity, expected, self.actual)

    def test_readback_namespace(self):
        identity = f"{module.NS}.aqaraP100Action"
        definition = module.load(ROOT / "capabilities" / "aqaraP100Action.json")
        actual = dict(definition, id=identity, version=1, namespace=module.NS)
        self.assertTrue(module.compare("definition", identity, definition, actual))
        actual["namespace"] = "other"
        with self.assertRaisesRegex(ValueError, "differs at namespace"):
            module.compare("definition", identity, definition, actual)


class RegistrationLookupTests(unittest.TestCase):
    # Reject every operation other than direct, read-only CLI calls.
    FAKE_CLI = r'''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
args = sys.argv[1:]
with open(os.environ["P100_CALL_LOG"], "a") as log:
    log.write(json.dumps(args) + "\n")
ns = "oceancircle09600"
root = Path(os.environ["P100_ROOT"])
scenario = os.environ["P100_SCENARIO"]
if args == ["capabilities:namespaces"]:
    print(ns)
    sys.exit(0)
if len(args) != 5 or args[0] not in ("capabilities", "capabilities:presentation") or args[2:] != ["--capability-version", "1", "-j"]:
    print("Unexpected CLI invocation", file=sys.stderr)
    sys.exit(2)
id = args[1]
folder = "capabilities" if args[0] == "capabilities" else "presentations"
if scenario.startswith(folder + "-"):
    status = scenario.split("-")[-1]
    if status == "malformed":
        print('{"bad":')
        sys.exit(0)
    print(f"Request to API failed with status {status}", file=sys.stderr)
    if folder == "presentations" and status == "403":
        print("Response: " + json.dumps({"error": {"code": "4040000", "message":
            f"Capability Presentation is not found for id : {id}, version : 1"}}), file=sys.stderr)
    sys.exit(1)
contract = json.loads((root / folder / (id.split(".")[-1] + ".json")).read_text())
if folder == "capabilities":
    for command in contract["commands"].values():
        command["sensitive"] = False
    contract.update(id=id, version=1, status="proposed", ephemeral=False)
else:
    contract["dashboard"]["panelItems"] = contract["dashboard"].pop("basicPlus")
    for condition in contract["automation"]["conditions"]:
        condition["list"]["multiSelectable"] = False
    for item in contract["detailView"]:
        command = item.get("list", {}).get("command", {})
        if command.get("name") == "confirmOperatingMode":
            for alt in command["alternatives"]:
                alt["type"] = "active"
print(json.dumps(contract))
'''

    def run_fake_cli(self, scenario="normal", args=()):
        with tempfile.TemporaryDirectory() as directory:
            directory = Path(directory)
            log = directory / "calls"
            cli = directory / "smartthings"
            cli.write_text(self.FAKE_CLI)
            cli.chmod(0o755)
            env = dict(os.environ, PATH=str(directory) + os.pathsep + os.environ["PATH"],
                       P100_CALL_LOG=str(log), P100_ROOT=str(ROOT), P100_SCENARIO=scenario)
            result = subprocess.run(["bash", str(ROOT / "scripts" / "register_capabilities.sh"), *args],
                                    env=env, capture_output=True, text=True, timeout=30)
            calls = [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []
            return result, calls

    def test_default_and_verify_only_direct_reads_no_inventory_or_mutations(self):
        ids = sorted(f"{module.NS}.{name}" for name in module.NAMES)
        expected = [["capabilities:namespaces"]] + [
            [cmd, id, "--capability-version", "1", "-j"]
            for cmd in ("capabilities", "capabilities:presentation") for id in ids]
        for args in ((), ("--verify-only",)):
            with self.subTest(args=args):
                result, calls = self.run_fake_cli(args=args)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(calls, expected)
                self.assertIn("All six capability definitions and presentations match", result.stdout)

    def test_all_lookup_failures_and_malformed_json_are_read_only(self):
        for folder in ("capabilities", "presentations"):
            for status in ("401", "403", "404", "422", "429", "500", "malformed"):
                with self.subTest(folder=folder, status=status):
                    result, calls = self.run_fake_cli(f"{folder}-{status}")
                    self.assertNotEqual(result.returncode, 0)
                    self.assertEqual(len(calls), 2 if folder == "capabilities" else 8)
                    self.assertTrue(all(call[0] in ("capabilities:namespaces", "capabilities",
                                                  "capabilities:presentation") for call in calls))
                    self.assertTrue(all("--namespace" not in call for call in calls))

    def test_create_option_rejected_without_cli(self):
        result, calls = self.run_fake_cli(args=("--create",))
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(calls, [])


if __name__ == "__main__":
    unittest.main()
