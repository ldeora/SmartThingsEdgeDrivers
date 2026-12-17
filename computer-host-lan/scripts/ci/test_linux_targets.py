"""Tests for the architecture data shared by Linux release tooling."""
import unittest

from linux_targets import (
    TargetError, build_env, installer_name, load_targets, notices_name,
    target_for, workflow_matrices,
)


AMD64 = {
    "runtime": "linux-amd64", "goarch": "amd64",
    "goarch_level_key": "GOAMD64", "goarch_level_value": "v1",
    "asset_arch": "x64", "runner": "ubuntu-24.04",
}
ARM64 = {
    "runtime": "linux-arm64", "goarch": "arm64",
    "goarch_level_key": "GOARM64", "goarch_level_value": "v8.0",
    "asset_arch": "arm64", "runner": "ubuntu-24.04-arm",
}


def manifest(targets=None):
    return {
        "integration": "1.1.0-beta.1",
        "linux_installer": {"targets": list((AMD64, ARM64) if targets is None else targets)},
    }


class LinuxTargetTests(unittest.TestCase):
    def test_loads_both_reviewed_targets(self):
        self.assertEqual(load_targets(manifest()), [AMD64, ARM64])

    def test_target_environment_is_explicit_and_static(self):
        self.assertEqual(build_env(AMD64), {
            "GOOS": "linux", "GOARCH": "amd64", "GOAMD64": "v1",
            "CGO_ENABLED": "0", "GOFLAGS": "-mod=readonly",
        })
        self.assertEqual(build_env(ARM64), {
            "GOOS": "linux", "GOARCH": "arm64", "GOARM64": "v8.0",
            "CGO_ENABLED": "0", "GOFLAGS": "-mod=readonly",
        })

    def test_asset_names_are_architecture_specific(self):
        m = manifest()
        self.assertEqual(
            installer_name(m, target_for(m, "linux-amd64")),
            "computer-host-lan-v1.1.0-beta.1-linux-x64-unsigned-installer",
        )
        self.assertEqual(
            installer_name(m, target_for(m, "linux-arm64")),
            "computer-host-lan-v1.1.0-beta.1-linux-arm64-unsigned-installer",
        )
        self.assertEqual(
            notices_name(m, target_for(m, "linux-arm64")),
            "computer-host-lan-v1.1.0-beta.1-linux-arm64-third-party-notices.txt",
        )

    def test_workflow_matrices_include_two_independent_builds_per_target(self):
        build, targets = workflow_matrices(manifest())
        self.assertEqual(len(build["include"]), 4)
        self.assertEqual(len(targets["include"]), 2)
        self.assertEqual(
            {(row["runtime"], row["replica"]) for row in build["include"]},
            {("linux-amd64", "a"), ("linux-amd64", "b"),
             ("linux-arm64", "a"), ("linux-arm64", "b")},
        )

    def test_rejects_unknown_architecture_and_runner(self):
        for field, value in (("goarch", "arm"), ("runner", "self-hosted"),
                             ("goarch_level_value", "v9.9")):
            row = dict(ARM64)
            row[field] = value
            with self.subTest(field=field):
                with self.assertRaises(TargetError):
                    load_targets(manifest([row]))

    def test_rejects_duplicates_and_empty_target_list(self):
        with self.assertRaisesRegex(TargetError, "duplicate"):
            load_targets(manifest([AMD64, AMD64]))
        with self.assertRaisesRegex(TargetError, "non-empty"):
            load_targets(manifest([]))

    def test_rejects_unexpected_fields(self):
        row = {**ARM64, "experimental": True}
        with self.assertRaisesRegex(TargetError, "unexpected fields"):
            load_targets(manifest([row]))


if __name__ == "__main__":
    unittest.main()
