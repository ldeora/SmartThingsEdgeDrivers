"""Synthetic archive checks for the immutable pilot verifier; no executable runs."""
import hashlib
import json
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts" / "ci"))
import verify_published_arm64_pilot as verifier


class PublishedArm64PilotTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.archive = self.root / "fixture.zip"
        self.output = self.root / "verified"
        self.binary = b"synthetic executable bytes, never executed"
        self.sha = hashlib.sha256(self.binary).hexdigest()

    def files(self, **overrides):
        info = {"integration": "1.1.0-beta.1", "agent": "0.5.0-beta.1",
                "edge_driver": "0.5.0-beta.1", "agent_protocol": 2,
                "source_commit": verifier.SOURCE, "runtime": "linux-arm64",
                "goarch": "arm64", "goarch_level": "GOARM64=v8.0",
                "sha256": self.sha, "unsigned": True, "attested": False,
                "reproducible": True}
        info.update(overrides)
        files = {verifier.NAME: self.binary,
                 verifier.NAME + ".sha256": (self.sha + "  " + verifier.NAME + "\n").encode(),
                 verifier.NAME + ".build-info.json": json.dumps(info).encode(),
                 verifier.NOTICES: b"synthetic notices"}
        files["SHA256SUMS.txt"] = "".join(
            hashlib.sha256(raw).hexdigest() + "  " + name + "\n"
            for name, raw in files.items()).encode()
        return files

    def write(self, files, extra=None):
        with zipfile.ZipFile(self.archive, "w") as archive:
            for name, raw in files.items():
                archive.writestr(name, raw)
            if extra:
                archive.writestr(*extra)

    def verify_synthetic(self, *, installer_sha=None, zip_sha=None):
        raw = self.archive.read_bytes()
        with mock.patch.multiple(verifier, ZIP_SIZE=len(raw),
                                 ZIP_SHA=zip_sha or hashlib.sha256(raw).hexdigest(),
                                 INSTALLER_SHA=installer_sha or self.sha):
            verifier.verify(self.archive, self.output)

    def test_extracts_only_verified_members(self):
        self.write(self.files(), ("pilot-guide.md", b"fixture guide"))
        self.verify_synthetic()
        self.assertEqual({p.name for p in self.output.iterdir()}, verifier.REQUIRED)
        self.assertEqual((self.output / verifier.NAME).read_bytes(), self.binary)

    def test_outer_digest_and_inner_digest_are_independent(self):
        self.write(self.files())
        for pins in ({"zip_sha": "0" * 64}, {"installer_sha": "0" * 64}):
            with self.subTest(pins=pins), self.assertRaises(verifier.VerificationError):
                self.verify_synthetic(**pins)
            self.assertFalse(self.output.exists())

    def test_optimized_python_still_refuses_wrong_outer_digest(self):
        # Exercise the actual CLI under -O, with the correct pinned size
        # but wrong bytes. No synthetic monkeypatches in this process.
        self.archive.write_bytes(b"\0" * verifier.ZIP_SIZE)
        result = subprocess.run(
            [sys.executable, "-I", "-S", "-B", "-O", verifier.__file__,
             str(self.archive), str(self.output)],
            capture_output=True, text=True, timeout=15)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Published ZIP SHA-256 mismatch", result.stderr)
        self.assertFalse(self.output.exists())

    def test_wrong_source_target_and_type_rejected(self):
        for fields in ({"source_commit": "0" * 40}, {"runtime": "linux-amd64"},
                       {"agent_protocol": True}, {"attested": True}):
            with self.subTest(fields=fields):
                self.write(self.files(**fields))
                with self.assertRaises(verifier.VerificationError):
                    self.verify_synthetic()
                self.assertFalse(self.output.exists())

    def test_wrong_sidecar_or_manifest_rejected(self):
        for name in (verifier.NAME + ".sha256", "SHA256SUMS.txt", verifier.NOTICES):
            with self.subTest(name=name):
                files = self.files()
                files[name] += b"modified"
                self.write(files)
                with self.assertRaises(verifier.VerificationError):
                    self.verify_synthetic()
                self.assertFalse(self.output.exists())

    def test_missing_duplicate_traversal_and_link_rejected(self):
        files = self.files()
        missing = dict(files)
        del missing[verifier.NOTICES]
        self.write(missing)
        with self.assertRaises(verifier.VerificationError):
            self.verify_synthetic()
        for name in ("other/" + verifier.NAME, "../outside"):
            self.write(files, (name, b"fixture"))
            with self.assertRaises(verifier.VerificationError):
                self.verify_synthetic()
        link = zipfile.ZipInfo(verifier.NOTICES)
        link.create_system = 3
        link.external_attr = (stat.S_IFLNK | 0o777) << 16
        self.write(missing, (link, b"/etc/passwd"))
        with self.assertRaises(verifier.VerificationError):
            self.verify_synthetic()
        self.assertFalse(self.output.exists())


if __name__ == "__main__":
    unittest.main()
