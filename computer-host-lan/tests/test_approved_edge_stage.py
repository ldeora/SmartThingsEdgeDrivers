"""Offline D8b2a/D9 evidence/staging tests; no SmartThings or public API calls."""
import base64
import copy
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import test_agent_update_inventory as fixtures
from scripts.ci import stage_edge_update_package as stage
from scripts.ci import generate_agent_update_inventory as inventory

COMMIT = fixtures.COMMIT
EVIDENCE = "b" * 40


class ApprovedStageTests(unittest.TestCase):
    def setUp(self):
        self.f = fixtures.UpdateInventoryTests()
        self.f.setUp()
        self.addCleanup(self.f.doCleanups)
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.f.linux("linux-arm64")
        self.f.seal()
        self.record = {
            "schema_version": 1, "source_commit": COMMIT, "tag": self.f.base,
            "track": "beta", "scope": "partial-beta", "manifest_sha256": self.f.pin,
            "qualification": {"run_id": 12, "run_attempt": 1, "artifact_id": 34,
                              "artifact_name": stage.ARTIFACT},
            "assets": {a["name"]: {"sha256": a["digest"][7:], "size": a["size"]}
                       for a in self.f.release["assets"]},
        }
        self.path = stage.record_path(self.f.manifest)
        self.pr = {"number": 45, "state": "closed", "merged": True, "merge_commit_sha": EVIDENCE,
                   "merged_at": "2026-12-04T20:00:00Z", "changed_files": 1,
                   "base": {"ref": "v1.1/development", "repo": {"id": stage.REPO_ID}}}
        self.run = {"id": 12, "run_attempt": 1, "head_sha": COMMIT, "path": stage.WORKFLOW,
                    "head_repository": {"id": stage.REPO_ID}, "event": "push",
                    "status": "completed", "conclusion": "success",
                    "updated_at": "2026-12-04T19:00:00Z"}
        # Metadata remains available even when the Actions artifact has expired.
        self.artifact = {"id": 34, "name": stage.ARTIFACT, "expired": True,
                         "workflow_run": {"id": 12, "head_sha": COMMIT}}
        self.tree = {"config.yaml": ("100644", b"name: Computer Host LAN\n"),
                     "src/init.lua": ("100644", b"return {}\n"),
                     "profiles/example.yaml": ("100644", b"name: example\n"),
                     stage.INVENTORY_PATH: ("100644", inventory.render("beta", {}).encode())}

    def fetch(self, endpoint):
        raw = stage.json_bytes(self.record)
        blob = hashlib.sha1(f"blob {len(raw)}\0".encode() + raw).hexdigest()
        if endpoint == "/pulls/45":
            return copy.deepcopy(self.pr)
        if endpoint == "/pulls/45/files?per_page=100":
            return [{"filename": self.path, "status": "added", "sha": blob}]
        if endpoint == "/contents/" + self.path + "?ref=" + EVIDENCE:
            return {"type": "file", "path": self.path, "encoding": "base64",
                    "size": len(raw), "sha": blob, "content": base64.b64encode(raw).decode()}
        if endpoint == "/actions/runs/12/attempts/1":
            return copy.deepcopy(self.run)
        if endpoint == "/actions/artifacts/34":
            return copy.deepcopy(self.artifact)
        return self.f.fetch(endpoint)

    def prepare(self, **kwargs):
        return stage.prepare(self.f.manifest, COMMIT, kwargs.get("evidence", EVIDENCE), 45,
                             self.f.directory, kwargs.get("fetch", self.fetch),
                             lambda commit: dict(self.tree))

    def test_partial_beta_stage_and_rederive(self):
        tree, raw, receipt = self.prepare()
        result = json.loads(receipt)
        self.assertEqual(result["targets"], {"linux": {"arm64": "0.5.0-beta.3"}})
        self.assertEqual(result["approval"]["commit"], EVIDENCE)
        self.assertEqual(result["approval"]["sha256"], stage.digest(raw))
        self.assertEqual(result["inventory_sha256"], stage.digest(tree[stage.INVENTORY_PATH][1]))
        self.assertEqual({name for name in tree if tree[name] != self.tree[name]}, {stage.INVENTORY_PATH})
        output = self.root / "stage"
        stage.materialize(output, tree, raw, receipt)
        stage.check_stage(output, *self.prepare())
        self.assertEqual((output / "approval.json").read_bytes(), raw)
        self.assertFalse((output / "edge-driver/receipt.json").exists())
        with self.assertRaises(FileExistsError):
            stage.materialize(output, tree, raw, receipt)
        stage.check_stage(output, *self.prepare())

    def test_stage_rejects_resealed_receipt_extra_paths_modes_and_missing_files(self):
        tree, raw, receipt = self.prepare()
        output = self.root / "stage"
        stage.materialize(output, tree, raw, receipt)
        path = output / "edge-driver/src/init.lua"
        original = path.read_bytes()
        path.write_bytes(b"tampered")
        forged = json.loads(receipt)
        forged["files"]["src/init.lua"]["sha256"] = stage.digest(b"tampered")
        (output / "receipt.json").write_bytes(stage.json_bytes(forged))
        with self.assertRaises(ValueError):
            stage.check_stage(output, *self.prepare())
        path.write_bytes(original)
        (output / "receipt.json").write_bytes(receipt)
        path.chmod(0o755)
        with self.assertRaises(ValueError):
            stage.check_stage(output, tree, raw, receipt)
        path.chmod(0o644)
        extra = output / "edge-driver/ignored"
        extra.mkdir()
        with self.assertRaises(ValueError):
            stage.check_stage(output, tree, raw, receipt)
        extra.rmdir()
        path.unlink()
        with self.assertRaises(ValueError):
            stage.check_stage(output, tree, raw, receipt)
        path.symlink_to(output / "receipt.json")
        with self.assertRaises(ValueError):
            stage.check_stage(output, tree, raw, receipt)

    def test_record_and_run_binding(self):
        for obj, field, value in (
            (self.pr, "merged", False), (self.pr, "merge_commit_sha", "c" * 40),
            (self.pr, "changed_files", 2), (self.pr, "merged_at", "2026-12-05T00:00:00Z"),
            (self.pr["base"], "ref", "main"), (self.pr["base"], "ref", "release-evidence"),
            (self.run, "head_sha", "c" * 40), (self.run, "conclusion", "failure"),
            (self.run, "run_attempt", 2), (self.run, "event", "pull_request"),
            (self.run, "updated_at", "2026-12-04T21:00:00Z"),
            (self.record, "source_commit", "c" * 40), (self.record, "track", "stable"),
            (self.record, "tag", "wrong"), (self.record, "scope", "complete"),
            (self.record, "manifest_sha256", "0" * 64),
        ):
            with self.subTest(field=field, value=value):
                old = obj[field]
                obj[field] = value
                try:
                    with self.assertRaises(ValueError):
                        self.prepare()
                finally:
                    obj[field] = old

    def test_expired_artifact_metadata_is_accepted(self):
        self.assertTrue(self.artifact["expired"])
        self.prepare()

    def test_artifact_identity_must_match_qualification(self):
        mutations = (
            (self.artifact, "id", 35),
            (self.artifact, "name", "different-artifact"),
            (self.artifact["workflow_run"], "id", 13),
            (self.artifact["workflow_run"], "head_sha", "c" * 40),
        )
        for obj, field, value in mutations:
            with self.subTest(field=field, value=value):
                original = obj[field]
                obj[field] = value
                try:
                    with self.assertRaisesRegex(ValueError, "artifact identity"):
                        self.prepare()
                finally:
                    obj[field] = original

    def test_public_asset_record_must_match_exactly(self):
        self.f.linux("linux-amd64")
        self.f.seal()
        with self.assertRaisesRegex(ValueError, "approved asset record"):
            self.prepare()

    def test_approval_record_blob_and_path_binding(self):
        for suffix, key, value in (
            ("/files?per_page=100", "filename", "wrong"),
            ("/files?per_page=100", "status", "modified"),
            ("/files?per_page=100", "sha", "c" * 40),
            ("?ref=" + EVIDENCE, "sha", "c" * 40),
        ):
            def fetch(endpoint):
                result = self.fetch(endpoint)
                if endpoint.endswith(suffix):
                    (result[0] if isinstance(result, list) else result)[key] = value
                return result
            with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                self.prepare(fetch=fetch)

    def test_full_stable_stage_and_partial_stable_refusal(self):
        for path in self.f.directory.iterdir():
            path.unlink()
        for field in ("integration", "agent", "windows_agent", "edge_driver"):
            self.f.manifest[field] = self.f.manifest[field].split("-")[0]
        self.f.base = "computer-host-lan-v" + self.f.manifest["integration"]
        self.f.manifest["release_candidate_tag"] = self.f.base
        self.f.tag["ref"] = "refs/tags/" + self.f.base
        self.f.release.update(tag_name=self.f.base, prerelease=False)
        self.path = stage.record_path(self.f.manifest)
        self.record.update(tag=self.f.base, track="stable", scope="complete")
        self.tree[stage.INVENTORY_PATH] = ("100644", inventory.render("stable", {}).encode())
        self.f.write_source_archive()

        def seal_record():
            self.f.seal()
            self.record["manifest_sha256"] = self.f.pin
            self.record["assets"] = {
                a["name"]: {"sha256": a["digest"][7:], "size": a["size"]}
                for a in self.f.release["assets"]}

        self.f.linux("linux-arm64")
        seal_record()
        with self.assertRaisesRegex(ValueError, "complete stable/approved"):
            self.prepare()
        self.f.linux("linux-amd64")
        self.f.windows()
        seal_record()
        tree, raw, receipt = self.prepare()
        self.assertEqual(json.loads(receipt)["targets"],
                         {"linux": {"amd64": "0.5.0", "arm64": "0.5.0"},
                          "windows": {"amd64": "0.3.0"}})
        self.assertIn(b'track = "stable"', tree[stage.INVENTORY_PATH][1])
        output = self.root / "stable-stage"
        stage.materialize(output, tree, raw, receipt)
        stage.check_stage(output, *self.prepare())

    def test_complete_rc_stage_and_partial_refusal(self):
        self.f.make_rc()
        self.path = stage.record_path(self.f.manifest)
        self.record.update(tag=self.f.base, track="rc", scope="complete")
        self.tree[stage.INVENTORY_PATH] = ("100644", inventory.render("rc", {}).encode())

        def seal_record():
            self.f.seal()
            self.record["manifest_sha256"] = self.f.pin
            self.record["assets"] = {
                a["name"]: {"sha256": a["digest"][7:], "size": a["size"]}
                for a in self.f.release["assets"]}

        self.f.linux("linux-arm64")
        seal_record()
        with self.assertRaisesRegex(ValueError, "complete RC publication"):
            self.prepare()
        self.f.linux("linux-amd64")
        self.f.windows()
        seal_record()
        tree, raw, receipt = self.prepare()
        result = json.loads(receipt)
        self.assertEqual(result["track"], "rc")
        self.assertEqual(result["targets"],
                         {"linux": {"amd64": "0.5.0-rc.1", "arm64": "0.5.0-rc.1"},
                          "windows": {"amd64": "0.3.0-rc.1"}})
        self.assertEqual({name for name in tree if tree[name] != self.tree[name]},
                         {stage.INVENTORY_PATH})
        self.assertIn(b'track = "rc"', tree[stage.INVENTORY_PATH][1])
        output = self.root / "rc-stage"
        stage.materialize(output, tree, raw, receipt)
        stage.check_stage(output, *self.prepare())
        for field, value in (("scope", "partial-beta"), ("track", "beta")):
            old = self.record[field]
            self.record[field] = value
            try:
                with self.assertRaises(ValueError):
                    self.prepare()
            finally:
                self.record[field] = old
        self.f.manifest["installer_channel"] = "stable"
        with self.assertRaisesRegex(ValueError, "Beta Testers"):
            self.prepare()
        self.f.manifest["installer_channel"] = "beta"
        self.tree[stage.INVENTORY_PATH] = tree[stage.INVENTORY_PATH]
        with self.assertRaisesRegex(ValueError, "committed inventory"):
            self.prepare()

    def test_stable_and_beta_coverage(self):
        full = {"linux": {"amd64": "0.5.0", "arm64": "0.5.0"}, "windows": {"amd64": "0.3.0"}}
        stage.require_coverage("stable", "complete", full)
        stage.require_coverage("beta", "complete", full)
        for targets in ({}, {"windows": full["windows"]}, {"linux": full["linux"]},
                        {"linux": {"amd64": "0.5.0", "arm64": "0.5.1"}, "windows": full["windows"]}):
            with self.subTest(targets=targets), self.assertRaises(ValueError):
                stage.require_coverage("stable", "complete", targets)
        with self.assertRaises(ValueError):
            stage.require_coverage("beta", "partial-beta", full)
        self.tree[stage.INVENTORY_PATH] = ("100644", b"return {}")
        with self.assertRaisesRegex(ValueError, "committed inventory"):
            self.prepare()

    def test_stage_failure_cleanup(self):
        tree, raw, receipt = self.prepare()
        output = self.root / "stage"
        with patch.object(stage, "check_stage", side_effect=ValueError("injected")):
            with self.assertRaises(ValueError):
                stage.materialize(output, tree, raw, receipt)
        self.assertFalse(output.exists())

    def test_source_tree_uses_committed_blobs_from_project_subdirectory(self):
        repo = self.root / "repo"
        repo.mkdir()

        def git(*args):
            return subprocess.check_output(["git", *args], cwd=repo, stderr=subprocess.STDOUT)

        git("init")
        git("config", "user.name", "Fixture")
        git("config", "user.email", "fixture@example.invalid")
        git("config", "commit.gpgsign", "false")
        for name, (_, data) in self.tree.items():
            path = repo / stage.PREFIX / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
        git("add", ".")
        git("commit", "-m", "fixture")
        commit = git("rev-parse", "HEAD").decode().strip()
        (repo / stage.PREFIX / "src/init.lua").write_bytes(b"uncommitted")
        (repo / stage.PREFIX / "ignored.lua").write_bytes(b"untracked")
        with patch.object(stage, "ROOT", repo / "computer-host-lan"):
            self.assertEqual(stage.source_tree(commit), self.tree)
            (repo / stage.PREFIX / "link.lua").symlink_to("config.yaml")
            git("add", ".")
            git("commit", "-m", "unsafe entry")
            with self.assertRaisesRegex(ValueError, "unsupported committed Edge"):
                stage.source_tree(git("rev-parse", "HEAD").decode().strip())


if __name__ == "__main__":
    unittest.main()
