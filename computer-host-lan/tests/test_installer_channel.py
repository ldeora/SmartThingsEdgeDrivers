"""Release metadata is the only authority for installer channel selection."""
import copy
import json
from pathlib import Path
import tempfile
import unittest
from zipfile import ZipFile

from scripts.ci.build_windows_kit import build
from scripts.ci.generate_installer_channel import (
    INVITATION, TEMPLATE, PLACEHOLDER, invitation_url, render_generated,
    synchronize, check_generated,
)

ROOT = Path(__file__).resolve().parents[1]
STABLE = "https://bestow-regional.api.smartthings.com/invite/StableFixture1"
BETA = "https://bestow-regional.api.smartthings.com/invite/BetaFixture2"


def fixture(version="1.1.0-beta.5", stage="beta", channel="beta"):
    return {
        "integration": version,
        "release_stage": f"{stage}-candidate-v{version}",
        "installer_channel": channel,
        "smartthings_stable_channel": {"invitation_url": STABLE},
        "smartthings_beta_channel": {"invitation_url": BETA},
        "last_published": {"tag": "computer-host-lan-v1.0.0"},
    }


class InstallerChannelTests(unittest.TestCase):
    def test_explicit_track_selection_not_last_publication(self):
        for version, stage, channel, expected in (
            ("1.1.0-beta.5", "beta", "beta", BETA),
            ("1.1.0", "stable", "stable", STABLE),
            ("1.1.0-rc.1", "rc", "beta", BETA),
            ("1.1.0-rc.1", "rc", "stable", STABLE),
        ):
            with self.subTest(version=version, channel=channel):
                manifest = fixture(version, stage, channel)
                self.assertEqual(invitation_url(manifest), expected)
                manifest["release_stage"] = f"{stage}-published-v{version}"
                self.assertEqual(invitation_url(manifest), expected)
                for data in render_generated(manifest, f'<a href="{PLACEHOLDER}">Join</a>\n').values():
                    self.assertEqual(INVITATION.findall(data), [expected])
        manifest = fixture("1.1.0", "stable", "stable")
        del manifest["smartthings_beta_channel"]
        self.assertEqual(invitation_url(manifest), STABLE)

    def test_invalid_missing_or_cross_track_metadata_refused(self):
        for field in ("integration", "release_stage", "installer_channel",
                      "smartthings_beta_channel", "smartthings_stable_channel"):
            with self.subTest(field=field):
                m = fixture()
                del m[field]
                with self.assertRaises(ValueError):
                    invitation_url(m)
        for value in ("stable", "private", "", None):
            m = fixture()
            m["installer_channel"] = value
            with self.assertRaises(ValueError):
                invitation_url(m)
        m = fixture("1.1.0", "stable", "beta")
        with self.assertRaises(ValueError):
            invitation_url(m)
        m = fixture()
        m["release_stage"] = "stable-published-v1.0.0"
        with self.assertRaises(ValueError):
            invitation_url(m)
        for value in (STABLE, None, 42, "http://bestow-regional.api.smartthings.com/invite/Beta",
                      BETA + "\n", BETA + "?redirect=x", BETA + "/extra",
                      "https://other.example/invite/Beta", BETA + '"'):
            with self.subTest(url=value):
                m = fixture()
                m["smartthings_beta_channel"]["invitation_url"] = value
                with self.assertRaises(ValueError):
                    invitation_url(m)

    def test_template_and_drift_checks(self):
        manifest = fixture()
        for template in ("", PLACEHOLDER * 2, STABLE + PLACEHOLDER):
            with self.assertRaises(ValueError):
                render_generated(manifest, template)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "linux-installer").mkdir()
            (root / TEMPLATE).parent.mkdir(parents=True)
            (root / TEMPLATE).write_text(f'<a href="{PLACEHOLDER}">Join</a>\n')
            (root / "release.json").write_text(json.dumps(manifest))
            self.assertEqual(len(synchronize(root, check=True)), 3)
            self.assertFalse((root / "linux-installer/channel_invitation.go").exists())
            self.assertEqual(len(synchronize(root, check=False)), 3)
            check_generated(root)
            self.assertEqual(synchronize(root, check=False), [])
            target = root / "linux-installer/channel_invitation.go"
            original = target.read_text()
            target.write_bytes(original.replace("\n", "\r\n").encode())
            check_generated(root)  # Windows checkout line endings are not drift.
            target.write_text(original.replace(BETA, STABLE))
            with self.assertRaisesRegex(ValueError, "Stale installer"):
                check_generated(root)
            self.assertIn(STABLE, target.read_text())
            self.assertEqual(synchronize(root, check=False),
                             ["linux-installer/channel_invitation.go"])
            changed = copy.deepcopy(manifest)
            changed["smartthings_beta_channel"]["invitation_url"] = "bad"
            (root / "release.json").write_text(json.dumps(changed))
            before = target.read_bytes()
            with self.assertRaises(ValueError):
                synchronize(root, check=False)
            self.assertEqual(before, target.read_bytes())

    def test_current_generated_sources_and_fallback_archive(self):
        check_generated(ROOT)
        manifest = json.loads((ROOT / "release.json").read_text())
        selected = invitation_url(manifest)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            publish = root / "publish"
            publish.mkdir()
            (publish / "ComputerHost.WindowsAgent.exe").write_bytes(b"fixture")
            (publish / "appsettings.json").write_text("{}")
            kit = build(publish, root / "out", "win-x64", "a" * 40)
            with ZipFile(kit) as archive:
                readme = archive.read("README.md").decode("utf-8")
                self.assertEqual(INVITATION.findall(readme), [selected])
                self.assertLess(readme.index(selected),
                                readme.index("Install-WindowsAgent.ps1 -WhatIf"))


if __name__ == "__main__":
    unittest.main()
