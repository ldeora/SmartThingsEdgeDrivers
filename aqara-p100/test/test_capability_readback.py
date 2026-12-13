#!/usr/bin/env python3
"""Offline tests for G4a comparison (no account access)."""
import copy
import importlib.util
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


class RegistrationLookupTests(unittest.TestCase):
    def run_fake_cli(self, status, verify_only):
        # The fake CLI is first on PATH; no real SmartThings calls are possible.
        with tempfile.TemporaryDirectory() as directory:
            directory = Path(directory)
            log = directory / "calls"
            cli = directory / "smartthings"
            cli.write_text(
                "#!/usr/bin/env bash\n"
                "printf '%s\\n' \"$*\" >> \"$P100_CALL_LOG\"\n"
                "if [[ \"$1\" == capabilities:namespaces ]]; then\n"
                "  echo oceancircle09600; exit 0\n"
                "fi\n"
                "echo \"Request failed with status code $P100_FAKE_STATUS\" >&2\n"
                "exit 1\n"
            )
            cli.chmod(0o755)
            env = dict(os.environ, PATH=str(directory) + os.pathsep + os.environ["PATH"],
                       P100_CALL_LOG=str(log), P100_FAKE_STATUS=str(status))
            command = ["bash", str(ROOT / "scripts" / "register_capabilities.sh")]
            if verify_only:
                command.append("--verify-only")
            result = subprocess.run(command, env=env, capture_output=True, text=True, timeout=20)
            return result, log.read_text().splitlines()

    def test_verify_only_missing_is_explicit_and_never_creates(self):
        result, calls = self.run_fake_cli(404, True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("absent (HTTP 404)", result.stderr)
        self.assertIn("verify-only makes no changes", result.stderr)
        self.assertEqual(len(calls), 2)
        self.assertNotIn("create", " ".join(calls))

    def test_other_lookup_failure_never_creates(self):
        for status in (401, 403, 429, 500):
            with self.subTest(status=status):
                result, calls = self.run_fake_cli(status, False)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("lookup failed", result.stderr)
                self.assertEqual(len(calls), 2)
                self.assertNotIn("create", " ".join(calls))


if __name__ == "__main__":
    unittest.main()
