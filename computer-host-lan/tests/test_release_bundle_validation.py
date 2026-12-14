"""Check source-commit and component-version validation for release bundles."""
import json
from pathlib import Path
import tempfile
import unittest
from zipfile import ZipFile

from scripts.ci.verify_release_bundle import validate_bundle


class VersionedBundleTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.path = Path(self.temp.name)
        self.commit = "a" * 40
        self.manifest = {
            "integration": "0.5.5-beta.1",
            "windows_agent": "0.2.4-beta.1",
            "agent": "0.4.3-beta.1",
            "edge_driver": "0.4.3-beta.1",
        }
        name = "computer-host-lan-v0.5.5-beta.1"
        self.windows = self.path / f"{name}-windows-x64-unsigned.zip"
        self.source = self.path / f"{name}-source.zip"
        self.docs = self.path / f"{name}-documentation.zip"
        (self.path / f"{name}-windows-x64-unsigned-setup.exe").write_bytes(b"stub")
        with ZipFile(self.windows, "w") as z:
            z.writestr("BUILD-INFO.json", json.dumps({
                "integration": self.manifest["integration"],
                "windows_agent": self.manifest["windows_agent"],
                "runtime": "win-x64", "source_commit": self.commit,
                "unsigned": True,
            }))
        with ZipFile(self.source, "w") as z:
            z.writestr(f"{name}/release.json", json.dumps(self.manifest))
        with ZipFile(self.docs, "w") as z:
            z.writestr("computer-host-lan-docs-v0.5.5-beta.1/release.json", json.dumps(self.manifest))

    def test_consistent_bundle(self):
        validate_bundle(self.path, self.manifest, self.commit)

    def test_new_channel_manifest_checks_assembled_sources_and_fallback(self):
        from scripts.ci.generate_installer_channel import TEMPLATE, PLACEHOLDER, render_generated
        self.manifest.update({
            "release_stage": "beta-candidate-v0.5.5-beta.1",
            "installer_channel": "beta",
            "smartthings_stable_channel": {
                "invitation_url": "https://bestow-regional.api.smartthings.com/invite/StableFixture"
            },
            "smartthings_beta_channel": {
                "invitation_url": "https://bestow-regional.api.smartthings.com/invite/BetaFixture"
            },
        })
        prefix = "computer-host-lan-v0.5.5-beta.1/"
        template = f'<a href="{PLACEHOLDER}">Join</a>\n'
        rendered = render_generated(self.manifest, template)
        with ZipFile(self.source, "w") as archive:
            archive.writestr(prefix + "release.json", json.dumps(self.manifest))
            archive.writestr(prefix + TEMPLATE, template)
            for path, content in rendered.items():
                archive.writestr(prefix + path, content)
        with ZipFile(self.docs, "w") as archive:
            archive.writestr("computer-host-lan-docs-v0.5.5-beta.1/release.json",
                             json.dumps(self.manifest))
        with ZipFile(self.windows) as archive:
            metadata = archive.read("BUILD-INFO.json")
        for track in ("beta", "stable"):
            with ZipFile(self.windows, "w") as archive:
                archive.writestr("BUILD-INFO.json", metadata)
                archive.writestr("README.md", self.manifest[f"smartthings_{track}_channel"]["invitation_url"])
            if track == "beta":
                validate_bundle(self.path, self.manifest, self.commit)
            else:
                with self.assertRaisesRegex(ValueError, "fallback invitation mismatch"):
                    validate_bundle(self.path, self.manifest, self.commit)

    def test_rejects_wrong_commit_even_if_zips_integrity_is_valid(self):
        with self.assertRaisesRegex(ValueError, "source_commit mismatch"):
            validate_bundle(self.path, self.manifest, "b" * 40)

    def test_rejects_wrong_agent_version_even_if_checksum_valid(self):
        m = dict(self.manifest)
        m["windows_agent"] = "0.2.3-beta.1"
        with self.assertRaisesRegex(ValueError, "windows_agent mismatch"):
            validate_bundle(self.path, m, self.commit)

    def test_rejects_wrong_archive_name(self):
        self.docs.rename(self.path / "incorrect-documentation.zip")
        with self.assertRaisesRegex(ValueError, "wrong versioned ZIP set"):
            validate_bundle(self.path, self.manifest, self.commit)

    def test_rejects_wrong_source_manifest(self):
        m = dict(self.manifest)
        m["edge_driver"] = "0.4.4-beta.1"
        with self.assertRaisesRegex(ValueError, "manifest mismatch"):
            validate_bundle(self.path, m, self.commit)


class LinuxReleaseTests(unittest.TestCase):
    def setUp(self):
        import hashlib
        from scripts.ci.linux_release_metadata import asset_name
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.commit = "a" * 40
        self.manifest = {
            "integration": "1.0.0-rc.3", "agent": "0.4.7-rc.3",
            "edge_driver": "0.4.7-rc.3", "windows_agent": "0.2.8-rc.3",
            "agent_protocol": 2,
            "linux_installer": {
                "targets": [{
                    "runtime": "linux-amd64", "goarch": "amd64",
                    "goarch_level_key": "GOAMD64", "goarch_level_value": "v1",
                    "asset_arch": "x64", "runner": "ubuntu-24.04",
                }],
                "go_version": "1.25.14", "unsigned": True,
                "reproducible_build_required": True,
            },
        }
        self.name = asset_name(self.manifest)
        self.a, self.b, self.out = (self.root / p for p in ("a", "b", "out"))
        data = b"fixture not an executable"
        digest = hashlib.sha256(data).hexdigest()
        info = "installer: go1.25.14\n" + "".join(
            f"\tbuild\t{k}={v}\n" for k, v in (
                ("GOOS", "linux"), ("GOARCH", "amd64"), ("GOAMD64", "v1"),
                ("CGO_ENABLED", "0"), ("-trimpath", "true"), ("vcs", "git"),
                ("vcs.revision", self.commit), ("vcs.modified", "false"))) + (
            "\tdep\texample.com/mod\tv1.0.0\th1:fixture=\n")
        self.notices = self.root / "THIRD-PARTY-NOTICES.txt"
        self.notices.write_text("Go standard library and runtime\n"
                                "Module: example.com/mod v1.0.0\n")
        for folder in (self.a, self.b):
            folder.mkdir()
            (folder / self.name).write_bytes(data)
            (folder / f"{self.name}.sha256").write_text(f"{digest}  {self.name}\n")
            (folder / "go-build-info.txt").write_text(info)

    def assemble(self):
        from scripts.ci.linux_release_metadata import assemble
        assemble(self.a, self.b, self.out, self.manifest, self.commit, self.notices)

    def test_equal_replicas_and_metadata(self):
        from scripts.ci.linux_release_metadata import validate_metadata
        self.assemble()
        validate_metadata(self.out, self.manifest, self.commit)
        self.assertEqual((self.out / self.name).read_bytes(),
                         (self.a / self.name).read_bytes())

    def test_arm64_target_build_and_metadata_are_validated(self):
        import hashlib
        from scripts.ci.linux_release_metadata import (
            asset_name, assemble, target_notices_name, validate_metadata,
        )

        manifest = dict(self.manifest)
        manifest["linux_installer"] = {
            **self.manifest["linux_installer"],
            "targets": [{
                "runtime": "linux-arm64", "goarch": "arm64",
                "goarch_level_key": "GOARM64", "goarch_level_value": "v8.0",
                "asset_arch": "arm64", "runner": "ubuntu-24.04-arm",
            }],
        }
        name = asset_name(manifest, "linux-arm64")
        a, b, out = (self.root / p for p in ("arm-a", "arm-b", "arm-out"))
        data = b"arm64 fixture not an executable"
        digest = hashlib.sha256(data).hexdigest()
        info = "installer: go1.25.14\n" + "".join(
            f"\tbuild\t{k}={v}\n" for k, v in (
                ("GOOS", "linux"), ("GOARCH", "arm64"), ("GOARM64", "v8.0"),
                ("CGO_ENABLED", "0"), ("-trimpath", "true"), ("vcs", "git"),
                ("vcs.revision", self.commit), ("vcs.modified", "false"))) + (
            "\tdep\texample.com/mod\tv1.0.0\th1:fixture=\n")
        notices = self.root / "THIRD-PARTY-NOTICES-arm64.txt"
        notices.write_text("Go standard library and runtime\n"
                           "Module: example.com/mod v1.0.0\n")
        for folder in (a, b):
            folder.mkdir()
            (folder / name).write_bytes(data)
            (folder / f"{name}.sha256").write_text(f"{digest}  {name}\n")
            (folder / "go-build-info.txt").write_text(info)

        assemble(a, b, out, manifest, self.commit, notices, "linux-arm64")
        validate_metadata(out, manifest, self.commit, "linux-arm64")
        self.assertTrue((out / name).is_file())
        self.assertTrue((out / target_notices_name(manifest, "linux-arm64")).is_file())


    def test_complete_two_target_bundle_and_rejections(self):
        import hashlib
        from scripts.ci.linux_release_metadata import assemble, asset_name, target_notices_name
        from scripts.ci.linux_targets import SUPPORTED_TARGETS

        manifest = {**self.manifest, "linux_installer": {
            **self.manifest["linux_installer"], "targets": [
                {"runtime": runtime, **target}
                for runtime, target in SUPPORTED_TARGETS.items()
            ],
        }}
        name = f"computer-host-lan-v{manifest['integration']}"
        bundle = self.root / "complete"
        for runtime, target in SUPPORTED_TARGETS.items():
            filename = asset_name(manifest, runtime)
            a, b = (self.root / f"{runtime}-{replica}" for replica in ("a", "b"))
            data = runtime.encode()
            digest = hashlib.sha256(data).hexdigest()
            info = "installer: go1.25.14\n" + "".join(
                f"\tbuild\t{k}={v}\n" for k, v in (
                    ("GOOS", "linux"), ("GOARCH", target["goarch"]),
                    (target["goarch_level_key"], target["goarch_level_value"]),
                    ("CGO_ENABLED", "0"), ("-trimpath", "true"), ("vcs", "git"),
                    ("vcs.revision", self.commit), ("vcs.modified", "false"))) + (
                "\tdep\texample.com/mod\tv1.0.0\th1:fixture=\n")
            for folder in (a, b):
                folder.mkdir()
                (folder / filename).write_bytes(data)
                (folder / f"{filename}.sha256").write_text(f"{digest}  {filename}\n")
                (folder / "go-build-info.txt").write_text(info)
            out = self.root / f"{runtime}-output"
            assemble(a, b, out, manifest, self.commit, self.notices, runtime)
            bundle.mkdir(exist_ok=True)
            for asset in out.iterdir():
                asset.rename(bundle / asset.name)

        with ZipFile(bundle / f"{name}-source.zip", "w") as archive:
            archive.writestr(f"{name}/release.json", json.dumps(manifest))
        with ZipFile(bundle / f"{name}-documentation.zip", "w") as archive:
            archive.writestr(f"computer-host-lan-docs-v{manifest['integration']}/release.json",
                             json.dumps(manifest))
        with ZipFile(bundle / f"{name}-windows-x64-unsigned.zip", "w") as archive:
            archive.writestr("BUILD-INFO.json", json.dumps({
                "integration": manifest["integration"], "windows_agent": manifest["windows_agent"],
                "runtime": "win-x64", "source_commit": self.commit, "unsigned": True,
            }))
        (bundle / f"{name}-windows-x64-unsigned-setup.exe").write_bytes(b"fixture")
        sums = bundle / "SHA256SUMS.txt"

        def refresh_sums():
            entries = sorted(p for p in bundle.iterdir() if p != sums)
            sums.write_text("".join(
                f"{hashlib.sha256(p.read_bytes()).hexdigest()}  {p.name}\n" for p in entries))

        refresh_sums()
        self.assertEqual(len(sums.read_text().splitlines()), 12)
        self.assertEqual(len(list(bundle.iterdir())), 13)
        validate_bundle(bundle, manifest, self.commit)

        # A checksum-valid bundle with an incorrect ARM instruction baseline
        # must fail; a missing ARM asset and an extra checksum entry must fail.
        arm = asset_name(manifest, "linux-arm64")
        metadata = bundle / (arm + ".build-info.json")
        original = metadata.read_text()
        wrong = json.loads(original)
        wrong["go_build_info"] = wrong["go_build_info"].replace("GOARM64=v8.0", "GOARM64=v9.0")
        metadata.write_text(json.dumps(wrong))
        refresh_sums()
        with self.assertRaisesRegex(ValueError, "GOARM64"):
            validate_bundle(bundle, manifest, self.commit)
        metadata.write_text(original)
        arm_notices = bundle / target_notices_name(manifest, "linux-arm64")
        original_notices = arm_notices.read_bytes()
        arm_notices.unlink()
        refresh_sums()
        with self.assertRaisesRegex(ValueError, "missing Linux third-party notices"):
            validate_bundle(bundle, manifest, self.commit)
        arm_notices.write_bytes(original_notices)
        (bundle / "unexpected.txt").write_bytes(b"extra")
        refresh_sums()
        with self.assertRaisesRegex(ValueError, "exact release asset set"):
            validate_bundle(bundle, manifest, self.commit)

    def test_notices_asset_matches_linked_modules(self):
        from scripts.ci.linux_release_metadata import notices_name, validate_metadata
        self.assemble()
        asset = self.out / notices_name(self.manifest)
        self.assertEqual(asset.name,
                         "computer-host-lan-v1.0.0-rc.3-linux-x64-third-party-notices.txt")
        self.assertEqual(asset.read_text(), self.notices.read_text())
        asset.write_text("Go standard library and runtime\n")
        with self.assertRaisesRegex(ValueError, "third-party notices.*example.com/mod"):
            validate_metadata(self.out, self.manifest, self.commit)
        asset.unlink()
        with self.assertRaisesRegex(ValueError, "missing Linux third-party notices"):
            validate_metadata(self.out, self.manifest, self.commit)

    def test_reject_notices_missing_a_linked_module(self):
        self.notices.write_text("Go standard library and runtime\n"
                                "Module: example.com/other v1.0.0\n")
        with self.assertRaisesRegex(ValueError, "missing \\['example.com/mod v1.0.0'\\]"):
            self.assemble()
        self.assertFalse(self.out.exists())

    def test_reject_different_replicas(self):
        (self.b / self.name).write_bytes(b"different")
        with self.assertRaisesRegex(ValueError, "replicas differ"):
            self.assemble()
        self.assertFalse(self.out.exists())

    def test_reject_wrong_source_and_toolchain(self):
        for folder in (self.a, self.b):
            path = folder / "go-build-info.txt"
            path.write_text(path.read_text().replace(self.commit, "b" * 40))
        with self.assertRaisesRegex(ValueError, "vcs.revision"):
            self.assemble()

    def test_reject_dirty_build(self):
        for folder in (self.a, self.b):
            path = folder / "go-build-info.txt"
            path.write_text(path.read_text().replace("modified=false", "modified=true"))
        with self.assertRaisesRegex(ValueError, "vcs.modified"):
            self.assemble()

    def test_reject_modified_asset_and_metadata(self):
        from scripts.ci.linux_release_metadata import validate_metadata
        self.assemble()
        path = self.out / f"{self.name}.build-info.json"
        original = json.loads(path.read_text())
        for field, value in (("agent", "old"), ("source_commit", "b" * 40),
                             ("unsigned", False), ("reproducible", False),
                             ("attested", True), ("sha256", "0" * 64)):
            with self.subTest(field=field):
                path.write_text(json.dumps({**original, field: value}))
                with self.assertRaisesRegex(ValueError, field):
                    validate_metadata(self.out, self.manifest, self.commit)
        path.write_text(json.dumps(original))
        (self.out / self.name).write_bytes(b"tampered")
        with self.assertRaisesRegex(ValueError, "checksum"):
            validate_metadata(self.out, self.manifest, self.commit)


if __name__ == "__main__":
    unittest.main()
