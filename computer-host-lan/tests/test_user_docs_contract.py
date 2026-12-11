"""Documented preferences and states must track the actual profiles/capability."""
import json
from pathlib import Path
import re
import unittest

import yaml

ROOT = Path(__file__).resolve().parents[1]
GUIDE = ROOT / "docs/smartthings.md"


class UserDocsContract(unittest.TestCase):
    def test_preference_table(self):
        rows = {}
        for line in GUIDE.read_text(encoding="utf-8").splitlines():
            match = re.match(r"\| (.+) \(\x60([A-Za-z]+)\x60\) \| ([^|]+) \| ([^|]+) \|$", line)
            if match:
                title, name, default, explanation = match.groups()
                self.assertNotIn(name, rows)
                rows[name] = title, default.strip(), explanation.strip()
        for platform in ("linux", "linux-nowake", "windows"):
            profile = yaml.safe_load(
                (ROOT / f"edge-driver/profiles/computer-host-{platform}.yaml").read_text())
            prefs = {p["name"]: p for p in profile["preferences"]}
            self.assertEqual(set(rows), set(prefs), platform)
            for name, pref in prefs.items():
                with self.subTest(platform=platform, preference=name):
                    title, default, explanation = rows[name]
                    definition = pref["definition"]
                    expected = definition["default"]
                    expected = ("Empty" if expected == "" else
                                json.dumps(expected) if isinstance(expected, bool) else str(expected))
                    self.assertEqual(title, pref["title"])
                    self.assertEqual(default, expected)
                    if pref["preferenceType"] == "integer":
                        self.assertTrue(explanation.startswith(
                            f'{definition["minimum"]}–{definition["maximum"]};'))

    def test_no_wake_profile_and_documentation(self):
        profile = yaml.safe_load(
            (ROOT / "edge-driver/profiles/computer-host-linux-nowake.yaml").read_text())
        components = {component["id"]: component for component in profile["components"]}
        self.assertEqual(set(components), {"main", "reboot"})
        main_caps = {cap["id"] for cap in components["main"]["capabilities"]}
        self.assertIn("switch", main_caps)
        self.assertIn("firmwareUpdate", main_caps)
        self.assertNotIn("wake", components)
        self.assertNotIn("suspend", components)
        self.assertEqual(
            {cap["id"] for cap in components["reboot"]["capabilities"]},
            {"momentary"},
        )
        guide = GUIDE.read_text(encoding="utf-8")
        section = guide.split("## Linux hardware profiles and available controls", 1)[1]
        section = section.split("## Agent version and manual updates", 1)[0]
        for phrase in (
            "computer-host-linux-nowake",
            "both Wake-on-LAN and suspend explicitly unsupported",
            "Switch On is rejected",
            "magic packet",
            "Starting",
            "host power is explicitly enabled",
            "advertised action list",
        ):
            with self.subTest(phrase=phrase):
                self.assertIn(phrase, section)

        routines = guide.split("### Routines", 1)[1]
        routines = routines.split("## Optional power control", 1)[0]
        for phrase in (
            "If an existing device migrates to the Linux no-wake profile",
            "routines that use either component can no",
            "update or remove those routine actions",
        ):
            with self.subTest(routine_phrase=phrase):
                self.assertIn(phrase, routines)

    def test_firmware_update_documentation_matches_profiles_and_inventory(self):
        for profile_name in ("computer-host", "computer-host-linux",
                             "computer-host-linux-nowake", "computer-host-windows"):
            profile = yaml.safe_load(
                (ROOT / f"edge-driver/profiles/{profile_name}.yaml").read_text())
            main = next(component for component in profile["components"]
                        if component["id"] == "main")
            self.assertIn("firmwareUpdate",
                          {cap["id"] for cap in main["capabilities"]},
                          profile_name)
        inventory = (ROOT / "edge-driver/src/computerhost/agent_update_targets.lua").read_text()
        self.assertRegex(inventory, r"targets\s*=\s*\{\s*\}")
        guide = GUIDE.read_text(encoding="utf-8")
        section = guide.split("## Agent version and manual updates", 1)[1]
        section = section.split("## Host Status and the switch", 1)[0]
        section = " ".join(section.split())
        for phrase in ("eligible newer version", "update notice",
                       "Updating is manual", "verify its",
                       "does not download", "install an agent"):
            with self.subTest(phrase=phrase):
                self.assertIn(phrase, section)

    def test_manual_update_acknowledgement_timeout_documented(self):
        firmware = (ROOT / "edge-driver/src/computerhost/firmware.lua").read_text(
            encoding="utf-8")
        timeout = re.search(r"M\.REQUEST_TIMEOUT\s*=\s*(\d+)\s*\*\s*60\b", firmware)
        self.assertIsNotNone(timeout, "Update timeout must match documentation")
        guide = " ".join(GUIDE.read_text(encoding="utf-8").split())
        self.assertIn(f"about {int(timeout.group(1))} minutes", guide)
        self.assertIn("this is not a completed update", guide)

    def test_setup_screenshots_have_provenance_and_are_packaged(self):
        from scripts.ci.user_docs import USER_DOCS

        guide = (ROOT / "docs/install-windows.md").read_text(encoding="utf-8")
        prose = " ".join(guide.split())
        self.assertIn("Windows Setup from v1.1.0-beta.5", prose)
        self.assertIn("actions/runs/48292781622", prose)
        self.assertIn("192.0.2.20 is reserved for documentation", prose)
        self.assertIn("Do not copy the address from the image.", prose)
        referenced = {"docs/" + name for name in re.findall(
            r"\((images/windows-setup/[^)]+\.png)\)", guide)}
        packaged = {name for name in USER_DOCS
                    if name.startswith("docs/images/windows-setup/")}
        self.assertEqual(len(referenced), 8)
        self.assertEqual(referenced, packaged)
        for name in referenced:
            with self.subTest(screenshot=name):
                self.assertTrue((ROOT / name).read_bytes().startswith(
                    b"\x89PNG\r\n\x1a\n"))

    def test_all_host_status_values(self):
        section = GUIDE.read_text(encoding="utf-8").split("## Host Status and the switch", 1)[1]
        section = section.split("### Routines", 1)[0]
        rows = re.findall(r"^\| ([A-Z][a-z]+) \| [^|]+ \|$", section, re.M)
        capability = json.loads((ROOT / "edge-driver/custom-capabilities/computerHostStatus.json").read_text())
        states = capability["attributes"]["status"]["schema"]["properties"]["value"]["enum"]
        self.assertEqual(sorted(row.lower() for row in rows), sorted(states))


if __name__ == "__main__":
    unittest.main()
