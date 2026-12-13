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


class InventoryTests(unittest.TestCase):
    def setUp(self):
        self.identity = f"{module.NS}.aqaraP100Action"
        self.row = {"id": self.identity, "version": 1, "status": "proposed",
                    "ephemeral": False, "namespace": module.NS}

    def test_inventory_states(self):
        self.assertEqual(module.inventory_state(self.identity, []), "absent")
        self.assertEqual(module.inventory_state(self.identity, [self.row]), "present")
        other = dict(self.row, id=f"{module.NS}.computerCpuUsage")
        self.assertEqual(module.inventory_state(self.identity, [other]), "absent")

    def test_invalid_or_ambiguous_inventory(self):
        for rows in ({}, [None], [self.row, self.row],
                     [dict(self.row, namespace="other")],
                     [dict(self.row, version=True)], [dict(self.row, version=2)]):
            with self.subTest(rows=rows), self.assertRaises(ValueError):
                module.inventory_state(self.identity, rows)

    def test_readback_namespace(self):
        definition = module.load(ROOT / "capabilities" / "aqaraP100Action.json")
        actual = dict(definition, id=self.identity, version=1, namespace=module.NS)
        self.assertTrue(module.compare("definition", self.identity, definition, actual))
        actual["namespace"] = "other"
        with self.assertRaisesRegex(ValueError, "differs at namespace"):
            module.compare("definition", self.identity, definition, actual)


class RegistrationLookupTests(unittest.TestCase):
    # Stateful fake CLI rejects incorrect argument syntax and logs every call.
    # No account access: the fake executable is first on PATH.
    FAKE_CLI = r'''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
args = sys.argv[1:]
statefile = Path(os.environ["P100_FAKE_STATE"])
state = json.loads(statefile.read_text())
with open(os.environ["P100_CALL_LOG"], "a") as log:
    log.write(json.dumps(args) + "\n")
ns = "oceancircle09600"
root = Path(os.environ["P100_ROOT"])
scenario = os.environ["P100_SCENARIO"]
def fail(status):
    print(f"Request to API failed with status {status}", file=sys.stderr)
    sys.exit(1)
def require(condition):
    if not condition:
        print(f"unexpected fake CLI syntax: {args}", file=sys.stderr)
        sys.exit(2)
def definition(id):
    return json.loads((root / "capabilities" / (id.split(".")[-1] + ".json")).read_text())
def presentation(id):
    return json.loads((root / "presentations" / (id.split(".")[-1] + ".json")).read_text())
if args == ["capabilities:namespaces"]:
    print(ns)
elif args == ["capabilities", "--namespace", ns, "-j"]:
    if scenario == "inventory-error":
        fail(403)
    if scenario == "malformed":
        print('{"items": []}')
    else:
        print(json.dumps([{"id": id, "version": 1, "namespace": ns,
                           "status": "proposed", "ephemeral": False}
                          for id in state["definitions"]]))
elif args[0] == "capabilities:create":
    require(len(args) == 6 and args[1:4] == ["--namespace", ns, "-i"] and args[-1] == "-j")
    id = ns + "." + Path(args[4]).stem
    require(id not in state["definitions"])
    state["definitions"].append(id)
    statefile.write_text(json.dumps(state))
elif args[0] == "capabilities":
    require(len(args) == 5 and args[2:] == ["--capability-version", "1", "-j"])
    id = args[1]
    if id not in state["definitions"] or scenario == "definition-403":
        fail(403)
    contract = definition(id)
    for command in contract["commands"].values():
        command["sensitive"] = False
    print(json.dumps(dict(contract, id=id, version=1, namespace=ns,
                          status="proposed", ephemeral=False)))
elif args[0] == "capabilities:presentation":
    require(len(args) == 5 and args[2:] == ["--capability-version", "1", "-j"])
    id = args[1]
    if scenario == "presentation-403":
        fail(403)
    if id not in state["presentations"]:
        fail(404)
    print(json.dumps(presentation(id)))
elif args[0] == "capabilities:presentation:create":
    require(len(args) == 7 and args[2:5] == ["--capability-version", "1", "-i"] and args[-1] == "-j")
    id = args[1]
    require(id in state["definitions"] and id not in state["presentations"])
    state["presentations"].append(id)
    statefile.write_text(json.dumps(state))
else:
    require(False)
'''

    def run_fake_cli(self, scenario="normal", verify_only=False, existing=False):
        with tempfile.TemporaryDirectory() as directory:
            directory = Path(directory)
            log = directory / "calls"
            state = directory / "state.json"
            ids = sorted(f"{module.NS}.{name}" for name in module.NAMES) if existing else []
            state.write_text(json.dumps({"definitions": ids, "presentations": ids}))
            cli = directory / "smartthings"
            cli.write_text(self.FAKE_CLI)
            cli.chmod(0o755)
            env = dict(os.environ, PATH=str(directory) + os.pathsep + os.environ["PATH"],
                       P100_CALL_LOG=str(log), P100_FAKE_STATE=str(state),
                       P100_ROOT=str(ROOT), P100_SCENARIO=scenario)
            command = ["bash", str(ROOT / "scripts" / "register_capabilities.sh")]
            if verify_only:
                command.append("--verify-only")
            result = subprocess.run(command, env=env, capture_output=True, text=True, timeout=30)
            calls = [json.loads(line) for line in log.read_text().splitlines()]
            return result, calls

    @staticmethod
    def creates(calls):
        return [call for call in calls if call[0].endswith(":create")]

    def test_fresh_registration_exact_cli_syntax(self):
        result, calls = self.run_fake_cli()
        self.assertEqual(result.returncode, 0, result.stderr)
        creates = self.creates(calls)
        self.assertEqual([call[0] for call in creates],
                         ["capabilities:create"] * 6 + ["capabilities:presentation:create"] * 6)
        self.assertIn("All six capability definitions and presentations match", result.stdout)

    def test_existing_resources_and_verify_only(self):
        for verify_only in (False, True):
            with self.subTest(verify_only=verify_only):
                result, calls = self.run_fake_cli(verify_only=verify_only, existing=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(self.creates(calls), [])

    def test_verify_only_missing_never_creates(self):
        result, calls = self.run_fake_cli(verify_only=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("absent from namespace inventory", result.stderr)
        self.assertEqual(self.creates(calls), [])

    def test_failed_or_malformed_inventory_never_creates(self):
        for scenario in ("inventory-error", "malformed"):
            with self.subTest(scenario=scenario):
                result, calls = self.run_fake_cli(scenario)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(self.creates(calls), [])

    def test_existing_definition_403_never_creates(self):
        result, calls = self.run_fake_cli("definition-403", existing=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("definition readback failed", result.stderr)
        self.assertEqual(self.creates(calls), [])

    def test_created_definition_readback_failure_stops(self):
        result, calls = self.run_fake_cli("definition-403")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(len(self.creates(calls)), 1)

    def test_presentation_403_never_creates(self):
        result, calls = self.run_fake_cli("presentation-403", existing=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("presentation lookup failed", result.stderr)
        self.assertEqual(self.creates(calls), [])


if __name__ == "__main__":
    unittest.main()
