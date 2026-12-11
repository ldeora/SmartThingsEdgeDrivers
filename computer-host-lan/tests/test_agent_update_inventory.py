"""Offline publication-gate fixtures; no real release or installer execution."""
import copy
import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from zipfile import ZipFile

from scripts.ci import generate_agent_update_inventory as inventory
from scripts.ci.linux_release_metadata import asset_name, expected_fields, target_notices_name
from scripts.ci.linux_targets import SUPPORTED_TARGETS

ROOT = Path(__file__).resolve().parents[1]
COMMIT = "a" * 40


def digest(data):
    return hashlib.sha256(data).hexdigest()


class UpdateInventoryTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name)
        self.manifest = {
            "integration": "1.1.0-beta.3", "agent": "0.5.0-beta.3",
            "windows_agent": "0.3.0-beta.3", "edge_driver": "0.5.0-beta.3",
            "agent_protocol": 2, "release_candidate_tag": "computer-host-lan-v1.1.0-beta.3",
            "linux_installer": {
                "unsigned": True, "reproducible_build_required": True, "go_version": "1.25.14",
                "targets": [{"runtime": runtime, **spec} for runtime, spec in SUPPORTED_TARGETS.items()],
            },
        }
        self.base = self.manifest["release_candidate_tag"]
        self.tag = {"ref": "refs/tags/" + self.base, "object": {"type": "commit", "sha": COMMIT}}
        self.release = {"id": 123, "tag_name": self.base, "draft": False,
                        "prerelease": True, "published_at": "2026-12-05T00:00:00Z", "assets": []}
        self.write_source_archive()

    def write_source_archive(self, *, release_manifest=None, omit=(), overrides=None, include_manifest=True):
        entries = {
            "release.json": (json.dumps(self.manifest).encode()
                             if release_manifest is None else release_manifest),
            "scripts/ci/generate_agent_update_inventory.py":
                (ROOT / "scripts/ci/generate_agent_update_inventory.py").read_bytes(),
            "scripts/ci/stage_edge_update_package.py":
                (ROOT / "scripts/ci/stage_edge_update_package.py").read_bytes(),
        }
        entries.update(overrides or {})
        for name in omit:
            entries.pop(name, None)
        if include_manifest:
            entries["FILES.sha256"] = "".join(
                f"{digest(data)}  {name}\n" for name, data in sorted(entries.items())
            ).encode()
        with ZipFile(self.directory / (self.base + "-source.zip"), "w") as archive:
            for name, data in sorted(entries.items()):
                archive.writestr(self.base + "/" + name, data)

    def linux(self, runtime):
        name = asset_name(self.manifest, runtime)
        raw = ("fixture " + runtime).encode()
        sha = digest(raw)
        (self.directory / name).write_bytes(raw)
        (self.directory / (name + ".sha256")).write_text(f"{sha}  {name}\n")
        expected = expected_fields(self.manifest, COMMIT, sha, runtime)
        level, value = expected["goarch_level"].split("=")
        info = "installer: go1.25.14\n" + "".join(
            f"\tbuild\t{k}={v}\n" for k, v in (
                ("GOOS", "linux"), ("GOARCH", expected["goarch"]), (level, value),
                ("CGO_ENABLED", "0"), ("-trimpath", "true"), ("vcs", "git"),
                ("vcs.revision", COMMIT), ("vcs.modified", "false"))) + (
            "\tdep\texample.com/mod\tv1.0.0\th1:fixture=\n")
        (self.directory / (name + ".build-info.json")).write_text(
            json.dumps({**expected, "go_build_info": info}))
        (self.directory / target_notices_name(self.manifest, runtime)).write_text(
            "Go standard library and runtime\nModule: example.com/mod v1.0.0\n")
        return name

    def windows(self):
        entries = {
            "BUILD-INFO.json": json.dumps({"integration": self.manifest["integration"],
                "windows_agent": self.manifest["windows_agent"], "runtime": "win-x64",
                "source_commit": COMMIT, "unsigned": True, "hardware_validated": False,
                "release_state": f"unsigned-{inventory.package_track(self.manifest)}-package"}).encode(),
            "publish/win-x64/ComputerHost.WindowsAgent.exe": b"fixture exe",
            "publish/win-x64/appsettings.json": b"{}",
        }
        entries["FILES.sha256"] = "".join(f"{digest(data)}  {name}\n"
                                           for name, data in entries.items()).encode()
        with ZipFile(self.directory / (self.base + "-windows-x64-unsigned.zip"), "w") as archive:
            for name, data in entries.items():
                archive.writestr(name, data)
        (self.directory / (self.base + "-windows-x64-unsigned-setup.exe")).write_bytes(b"fixture setup")

    def seal(self):
        sums = self.directory / "SHA256SUMS.txt"
        sums.write_text("".join(f"{digest(p.read_bytes())}  {p.name}\n"
                                for p in sorted(self.directory.iterdir()) if p != sums))
        self.pin = digest(sums.read_bytes())
        self.release["assets"] = [
            {"name": p.name, "digest": "sha256:" + digest(p.read_bytes()),
             "size": p.stat().st_size, "state": "uploaded"}
            for p in sorted(self.directory.iterdir())]

    def fetch(self, endpoint):
        if endpoint == "/releases/tags/" + self.base:
            return copy.deepcopy(self.release)
        if endpoint == "/git/ref/tags/" + self.base:
            return copy.deepcopy(self.tag)
        if endpoint == "/git/tags/" + "b" * 40:
            return {"sha": "b" * 40, "object": {"type": "commit", "sha": COMMIT}}
        self.fail("unexpected public API endpoint")

    def verify(self, **kwargs):
        return inventory.verify_publication(self.manifest, kwargs.get("commit", COMMIT),
                    kwargs.get("pin", self.pin), self.directory, kwargs.get("fetch", self.fetch))

    def test_tracked_inventory_is_empty_and_offline(self):
        manifest = json.loads((ROOT / "release.json").read_text())
        with patch.object(inventory, "public_snapshot", side_effect=AssertionError("network lookup")):
            with patch("sys.argv", ["generate_agent_update_inventory.py", "--check"]):
                inventory.main()
            self.assertEqual(inventory.TARGET.read_text(),
                             inventory.render(inventory.package_track(manifest), {}))
            generated = self.directory / "empty.lua"
            with patch.object(inventory, "TARGET", generated):
                with patch("sys.argv", ["generate_agent_update_inventory.py", "--empty"]):
                    inventory.main()
                self.assertEqual(generated.read_text(),
                                 inventory.render(inventory.package_track(manifest), {}))
                generated.write_text('return {track="beta", targets={linux={arm64="0.5.0-beta.3"}}}')
                with patch("sys.argv", ["generate_agent_update_inventory.py", "--check"]):
                    with self.assertRaisesRegex(ValueError, "generated and empty"):
                        inventory.main()
        self.assertNotIn("track =", inventory.render("rc", {}))
        with self.assertRaises(ValueError):
            inventory.render("rc", {"linux": {"arm64": "0.5.0-rc.1"}})

    def make_rc(self):
        for path in self.directory.iterdir():
            path.unlink()
        for field in ("integration", "agent", "windows_agent", "edge_driver"):
            self.manifest[field] = self.manifest[field].split("-")[0] + "-rc.1"
        self.manifest["installer_channel"] = "beta"
        self.base = "computer-host-lan-v" + self.manifest["integration"]
        self.manifest["release_candidate_tag"] = self.base
        self.tag["ref"] = "refs/tags/" + self.base
        self.release.update(tag_name=self.base, prerelease=True)
        self.write_source_archive()
        with ZipFile(self.directory / (self.base + "-documentation.zip"), "w") as archive:
            archive.writestr("computer-host-lan-docs-v" + self.manifest["integration"]
                             + "/release.json", json.dumps(self.manifest))

    def test_rc_complete_publication_and_refusals(self):
        self.make_rc()
        self.linux("linux-arm64")
        self.seal()
        with self.assertRaisesRegex(ValueError, "complete RC publication"):
            self.verify()
        self.linux("linux-amd64")
        self.windows()
        self.seal()
        self.assertEqual(len(self.release["assets"]), 13)
        targets = self.verify()
        self.assertEqual(targets, {"linux": {"amd64": "0.5.0-rc.1", "arm64": "0.5.0-rc.1"},
                                   "windows": {"amd64": "0.3.0-rc.1"}})
        self.assertIn('track = "rc"', inventory.render("rc", targets))
        for field, value in (("draft", True), ("prerelease", False),
                             ("published_at", None), ("tag_name", "wrong")):
            with self.subTest(field=field):
                old = self.release[field]
                self.release[field] = value
                try:
                    with self.assertRaises(ValueError):
                        self.verify()
                finally:
                    self.release[field] = old
        with self.assertRaises(ValueError):
            self.verify(commit="c" * 40)
        with self.assertRaises(ValueError):
            self.verify(pin="0" * 64)
        self.manifest["installer_channel"] = "stable"
        with self.assertRaisesRegex(ValueError, "Beta Testers"):
            self.verify()
        self.manifest["installer_channel"] = "beta"
        (self.directory / (self.base + "-documentation.zip")).unlink()
        self.seal()
        with self.assertRaisesRegex(ValueError, "complete RC publication"):
            self.verify()

    def test_rc_render_requires_complete_same_track_targets(self):
        full = {"linux": {"amd64": "0.5.0-rc.1", "arm64": "0.5.0-rc.1"},
                "windows": {"amd64": "0.3.0-rc.1"}}
        self.assertIn('track = "rc"', inventory.render("rc", full))
        for invalid in (
            {"linux": full["linux"]},
            {**full, "linux": {"amd64": "0.5.0-rc.1", "arm64": "0.5.0-rc.2"}},
            {**full, "windows": {"amd64": "0.3.0-beta.5"}},
            {**full, "windows": {"arm64": "0.3.0-rc.1"}},
        ):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                inventory.render("rc", invalid)

    def test_complete_and_partial_direct_publication(self):
        self.linux("linux-arm64")
        self.seal()
        self.assertEqual(self.verify(), {"linux": {"arm64": "0.5.0-beta.3"}})
        self.linux("linux-amd64")
        self.windows()
        self.seal()
        targets = self.verify()
        self.assertEqual(targets, {"linux": {"arm64": "0.5.0-beta.3", "amd64": "0.5.0-beta.3"},
                                   "windows": {"amd64": "0.3.0-beta.3"}})
        self.assertIn('amd64 = "0.3.0-beta.3"', inventory.render("beta", targets))
        self.tag["object"] = {"type": "tag", "sha": "b" * 40}
        self.assertEqual(self.verify(), targets)

    def test_stable_complete_publication(self):
        (self.directory / (self.base + "-source.zip")).unlink()
        for field in ("integration", "agent", "windows_agent", "edge_driver"):
            self.manifest[field] = self.manifest[field].split("-")[0]
        self.base = "computer-host-lan-v" + self.manifest["integration"]
        self.manifest["release_candidate_tag"] = self.base
        self.tag["ref"] = "refs/tags/" + self.base
        self.release.update(tag_name=self.base, prerelease=False)
        self.write_source_archive()
        self.linux("linux-amd64")
        self.linux("linux-arm64")
        self.windows()
        self.seal()
        targets = self.verify()
        self.assertEqual(targets, {"linux": {"amd64": "0.5.0", "arm64": "0.5.0"},
                                   "windows": {"amd64": "0.3.0"}})
        self.assertIn('track = "stable"', inventory.render("stable", targets))

    def test_source_archive_requires_both_update_tools(self):
        self.linux("linux-arm64")
        self.seal()
        self.assertEqual(self.verify(), {"linux": {"arm64": "0.5.0-beta.3"}})

        for missing in inventory.UPDATE_TOOL_PATHS:
            with self.subTest(missing=missing):
                self.write_source_archive(omit=(missing,))
                self.seal()
                with self.assertRaisesRegex(ValueError, "source archive missing update tooling"):
                    self.verify()

    def test_source_archive_requires_checksum_manifest(self):
        self.linux("linux-arm64")
        self.seal()
        self.assertEqual(self.verify(), {"linux": {"arm64": "0.5.0-beta.3"}})

        self.write_source_archive(include_manifest=False)
        self.seal()
        with self.assertRaisesRegex(ValueError, "checksum manifest missing"):
            self.verify()

    def test_source_archive_tools_must_match_exact_checkout(self):
        self.linux("linux-arm64")
        self.seal()
        self.assertEqual(self.verify(), {"linux": {"arm64": "0.5.0-beta.3"}})

        tool = "scripts/ci/stage_edge_update_package.py"
        self.write_source_archive(overrides={tool: b"altered verifier"})
        self.seal()
        with self.assertRaisesRegex(ValueError, "does not match exact source commit"):
            self.verify()

    def test_draft_track_tag_pin_and_public_asset_fail_closed(self):
        self.linux("linux-arm64")
        self.seal()
        for field, value in (("draft", True), ("prerelease", False), ("published_at", None),
                             ("tag_name", "wrong")):
            with self.subTest(field=field):
                previous = self.release[field]
                self.release[field] = value
                with self.assertRaises(ValueError):
                    self.verify()
                self.release[field] = previous
        with self.assertRaises(ValueError):
            self.verify(commit="c" * 40)
        with self.assertRaises(ValueError):
            self.verify(pin="0" * 64)
        self.release["assets"][0]["digest"] = None
        with self.assertRaises(ValueError):
            self.verify()

    def test_missing_group_and_local_tampering(self):
        name = self.linux("linux-arm64")
        self.seal()
        (self.directory / name).write_bytes(b"changed")
        with self.assertRaisesRegex(ValueError, "digest/size"):
            self.verify()
        self.linux("linux-arm64")
        (self.directory / (name + ".build-info.json")).unlink()
        self.seal()
        with self.assertRaisesRegex(ValueError, "incomplete published Linux"):
            self.verify()

    def test_wrong_source_and_linux_metadata_even_if_resealed(self):
        name = self.linux("linux-arm64")
        path = self.directory / (name + ".build-info.json")
        info = json.loads(path.read_text())
        info["runtime"] = "linux-amd64"
        path.write_text(json.dumps(info))
        self.seal()
        with self.assertRaisesRegex(ValueError, "runtime mismatch"):
            self.verify()
        self.linux("linux-arm64")
        with ZipFile(self.directory / (self.base + "-source.zip"), "w") as archive:
            archive.writestr(self.base + "/release.json", "{}")
        self.seal()
        with self.assertRaisesRegex(ValueError, "manifest mismatch"):
            self.verify()

    def test_windows_group_and_metadata(self):
        self.windows()
        self.seal()
        self.assertEqual(self.verify(), {"windows": {"amd64": "0.3.0-beta.3"}})
        path = self.directory / (self.base + "-windows-x64-unsigned.zip")
        with ZipFile(path) as archive:
            entries = {name: archive.read(name) for name in archive.namelist()}
        entries["publish/win-x64/ComputerHost.WindowsAgent.exe"] = b"changed inner executable"
        with ZipFile(path, "w") as archive:
            for name, data in entries.items():
                archive.writestr(name, data)
        self.seal()
        with self.assertRaisesRegex(ValueError, "Windows internal checksum mismatch"):
            self.verify()
        self.windows()
        (self.directory / (self.base + "-windows-x64-unsigned-setup.exe")).unlink()
        self.seal()
        with self.assertRaisesRegex(ValueError, "incomplete published Windows"):
            self.verify()

    def test_manifest_coverage_and_duplicate_metadata(self):
        name = self.linux("linux-arm64")
        self.seal()
        sums = self.directory / "SHA256SUMS.txt"
        sums.write_text(sums.read_text() + sums.read_text().splitlines()[0] + "\n")
        self.pin = digest(sums.read_bytes())
        for asset in self.release["assets"]:
            if asset["name"] == sums.name:
                asset.update(digest="sha256:" + self.pin, size=sums.stat().st_size)
        with self.assertRaisesRegex(ValueError, "duplicate checksum"):
            self.verify()
        info = self.directory / (name + ".build-info.json")
        info.write_text(info.read_text()[:-1] + ', "runtime": "linux-arm64"}')
        self.seal()
        with self.assertRaisesRegex(ValueError, "duplicate JSON"):
            self.verify()

    def test_validation_reads_only_verified_private_snapshot(self):
        name = self.linux("linux-arm64")
        self.windows()
        self.seal()
        validate = inventory.validate_metadata
        snapshots = []

        def mutate_downloads(staging, manifest, commit, runtime):
            self.assertNotEqual(staging, self.directory)
            self.assertEqual((staging / name).read_bytes(),
                             (self.directory / name).read_bytes())
            snapshots.append(staging)
            # Replace originals after the digest-checked copy. Neither the
            # Linux validator nor the later Windows validator may use them.
            for path in self.directory.iterdir():
                path.write_bytes(b"changed after snapshot")
            return validate(staging, manifest, commit, runtime)

        with patch.object(inventory, "validate_metadata", side_effect=mutate_downloads):
            self.assertEqual(self.verify(), {"linux": {"arm64": "0.5.0-beta.3"},
                                             "windows": {"amd64": "0.3.0-beta.3"}})
        self.assertEqual(len(snapshots), 1)
        self.assertFalse(snapshots[0].exists())

    def test_invalid_snapshot_is_removed_without_validation(self):
        name = self.linux("linux-arm64")
        self.seal()
        (self.directory / name).write_bytes(b"bad")
        snapshots = []
        copy_asset = inventory.copy_verified_asset

        def record(source, destination, digest, size):
            snapshots.append(destination.parent)
            return copy_asset(source, destination, digest, size)

        with patch.object(inventory, "copy_verified_asset", side_effect=record):
            with patch.object(inventory, "validate_metadata",
                              side_effect=AssertionError("unverified asset used")):
                with self.assertRaisesRegex(ValueError, "digest/size"):
                    self.verify()
        self.assertTrue(snapshots)
        self.assertTrue(all(not path.exists() for path in snapshots))

    def test_publication_change_and_unsupported_envelope(self):
        self.linux("linux-arm64")
        self.seal()
        calls = 0

        def changed(endpoint):
            nonlocal calls
            result = self.fetch(endpoint)
            if endpoint.startswith("/releases/"):
                calls += 1
                if calls > 1:
                    result["id"] = 456
            return result
        with self.assertRaisesRegex(ValueError, "publication changed"):
            self.verify(fetch=changed)
        (self.directory / "raspberry-pi-pilot.zip").write_bytes(b"nested envelope")
        self.seal()
        with self.assertRaisesRegex(ValueError, "unsupported publication"):
            self.verify()

    def test_rejects_bad_version_and_cross_track_rendering(self):
        for track, targets in (
            ("stable", {"linux": {"arm64": "0.5.0-beta.3"}}),
            ("beta", {"windows": {"arm64": "0.3.0-beta.3"}}),
            ("beta", {"linux": {"arm64": "0.05.0-beta.3"}}),
            ("beta", {"linux": {"arm64": '0.5.0-beta.3"\n'}}),
        ):
            with self.subTest(track=track, targets=targets), self.assertRaises(ValueError):
                inventory.render(track, targets)
        with self.assertRaises(ValueError):
            inventory.strict_json('{"track":"beta","track":"stable"}')


if __name__ == "__main__":
    unittest.main()
