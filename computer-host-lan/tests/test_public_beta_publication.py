"""Publication and channel separation in the canonical distribution docs."""
import json
from pathlib import Path
import unittest

from scripts.ci.build_windows_kit import release_kind
from scripts.ci.user_docs import notes_path
from scripts.ci.generate_installer_channel import INVITATION, invitation_url, check_generated

BASE = Path(__file__).resolve().parents[1]
MANIFEST = json.loads((BASE / "release.json").read_text(encoding="utf-8"))
VERSION = MANIFEST["integration"]
STABLE_CHANNEL = MANIFEST["smartthings_stable_channel"]["invitation_url"]
BETA_CHANNEL = MANIFEST["smartthings_beta_channel"]["invitation_url"]
SELECTED = invitation_url(MANIFEST)
RELEASE = f"https://github.com/ldeora/SmartThingsEdgeDrivers/releases/tag/computer-host-lan-v{VERSION}"
RELEASES = "https://github.com/ldeora/SmartThingsEdgeDrivers/releases"
PUBLISHED = MANIFEST["release_stage"] == f"{release_kind(VERSION)}-published-v{VERSION}"
NOTES = BASE / notes_path(VERSION)


class PublicBetaPublicationTests(unittest.TestCase):
    def test_invite_in_distribution_docs(self):
        # The landing page and SmartThings guide may compare both channels.
        # The current installation instructions must point only to the
        # channel chosen by release metadata, including explicitly routed RCs.
        for file in (BASE / "README.md", BASE / "docs/smartthings.md", NOTES):
            with self.subTest(document=file):
                invites = set(INVITATION.findall(file.read_text(encoding="utf-8")))
                self.assertIn(SELECTED, invites)
                self.assertLessEqual(invites, {STABLE_CHANNEL, BETA_CHANNEL})
                if release_kind(VERSION) == "stable":
                    self.assertEqual(invites, {SELECTED})
                elif file != NOTES:
                    self.assertIn(STABLE_CHANNEL, invites)
                if file == NOTES and release_kind(VERSION) == "rc":
                    self.assertEqual(invites, {SELECTED})

    def test_enrollment_precedes_agent_and_uses_matching_channel(self):
        for name in ("docs/install-linux.md", "docs/install-windows.md",
                     "docs/testing.md"):
            with self.subTest(document=name):
                content = " ".join((BASE / name).read_text(encoding="utf-8").split())
                self.assertEqual(set(INVITATION.findall(content)), {SELECTED})
                if name != "docs/testing.md":
                    # Retain the explicit driver-first safety instruction,
                    # independent of line wrapping or channel names.
                    self.assertRegex(content, r"first,.*?only then upgrade the agent")
                    self.assertLess(content.index(SELECTED),
                                    content.index("only then upgrade the agent"))

    def test_generated_sources_match_selected_channel(self):
        check_generated(BASE)

    def test_release_link_in_distribution_docs(self):
        # Published releases use their versioned URL. Private candidates link
        # only to the Releases index and must not advertise a nonexistent tag.
        for file in (BASE / "README.md", BASE / "docs/install-linux.md",
                     BASE / "docs/install-windows.md", BASE / "docs/testing.md",
                     BASE / "SECURITY.md", NOTES):
            content = file.read_text(encoding="utf-8")
            if PUBLISHED:
                self.assertIn(RELEASE, content, str(file))
            else:
                self.assertIn(RELEASES, content, str(file))
                self.assertNotIn(RELEASE, content, str(file))

    def test_release_stage_never_enables_power(self):
        self.assertEqual(MANIFEST["power_control_default"], "disabled")
        self.assertIsNotNone(INVITATION.fullmatch(STABLE_CHANNEL))
        self.assertIsNotNone(INVITATION.fullmatch(BETA_CHANNEL))
        # Independent pins prevent a typo or swapped channels in release.json
        # from propagating consistently through all generated files and docs.
        self.assertEqual(STABLE_CHANNEL, "https://bestow-regional.api.smartthings.com/invite/1J2Qy7ZkxL20")
        self.assertEqual(BETA_CHANNEL, "https://bestow-regional.api.smartthings.com/invite/KajaobWDLW23")
        self.assertNotEqual(STABLE_CHANNEL, BETA_CHANNEL)
        self.assertEqual(MANIFEST["smartthings_stable_channel"]["driver_id"],
                         MANIFEST["smartthings_beta_channel"]["driver_id"])
        self.assertNotEqual(MANIFEST["last_published"]["url"], BETA_CHANNEL)
        self.assertIn("separate", NOTES.read_text(encoding="utf-8").lower())

    def test_no_angle_bracket_powershell_hub_placeholder(self):
        for file in (BASE / "docs/install-windows.md", BASE / "docs/upgrade.md",
                     BASE / "docs/troubleshooting.md"):
            self.assertNotIn("-HubIPv4 <", file.read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
