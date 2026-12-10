"""Git-backed promotion fixtures; the real historical replay runs in release CI."""
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "scripts/ci/stable_promotion_gate.py"
SPEC = importlib.util.spec_from_file_location("stable_promotion_gate", SCRIPT)
G = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(G)


class StablePromotionTests(unittest.TestCase):
    def git(self, *args):
        return subprocess.check_output(["git", "-C", str(self.repo), *args],
                                       stderr=subprocess.PIPE).decode().strip()

    def write(self, name, content):
        path = self.repo / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8", newline="\n")

    def commit(self):
        self.git("add", "-A")
        self.git("commit", "-m", "fixture")
        return self.git("rev-parse", "HEAD")

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.repo = Path(self.temp.name)
        self.git("init")
        self.git("config", "user.name", "Fixture")
        self.git("config", "user.email", "fixture@example.invalid")
        self.git("config", "core.autocrlf", "false")
        self.git("config", "core.filemode", "true")
        self.old = {"integration": "1.1.0-rc.1", "agent": "0.5.0-rc.1",
                    "edge_driver": "0.5.0-rc.1", "windows_agent": "0.3.0-rc.1",
                    "agent_protocol": 2, "release_stage": "rc-candidate-v1.1.0-rc.1",
                    "release_candidate_tag": G.PREFIX + "1.1.0-rc.1", "installer_channel": "beta",
                    "smartthings_beta_channel": {"invitation_url": "https://bestow-regional.api.smartthings.com/invite/Beta"},
                    "smartthings_stable_channel": {"invitation_url": "https://bestow-regional.api.smartthings.com/invite/Stable"},
                    "linux_installer": {"go_version": "1.25.14"}}
        self.tag = self.old["release_candidate_tag"]
        self.write(G.MANIFEST, json.dumps(self.old))
        self.files = {
            "agent/linux_host_agent.py": 'VERSION = "0.5.0-rc.1"\nprint("unchanged")\n',
            "linux-installer/bundle/agent/linux_host_agent.py": 'VERSION = "0.5.0-rc.1"\n',
            "edge-driver/src/computerhost/constants.lua":
                'M.DRIVER_VERSION = "0.5.0-rc.1"\nM.PROFILE_MIGRATION_VERSION = "0.5.0-rc.1"\n',
            "windows-agent/ComputerHost.WindowsAgent/AgentContract.cs":
                '    public const string AgentVersion = "0.3.0-rc.1";\n',
            "windows-agent/ComputerHost.WindowsAgent/ComputerHost.WindowsAgent.csproj":
                '    <Version>0.3.0-rc.1</Version>\n',
            "windows-agent/installer/ComputerHostLAN.iss":
                '#define IntegrationVersion "1.1.0-rc.1"\n#define WindowsAgentVersion "0.3.0-rc.1"\n',
        }
        for path, data in self.files.items():
            self.write(G.ROOT + path, data)
        self.template = b"<a href='@INSTALLER_CHANNEL_INVITATION@'>Link</a>\n"
        self.write(G.TEMPLATE, self.template.decode())
        for path, data in G.generated(self.old, self.template).items():
            self.write(path, data.decode())
        self.write(".github/workflows/release.yml", "original workflow\n")
        self.write(G.ROOT + "dependency.lock", "original dependency\n")
        self.write(G.ROOT + "README.md", "RC notes\n")
        self.candidate = self.commit()
        self.git("tag", self.tag, self.candidate)
        self.new = dict(self.old)
        for name in G.COMPONENTS:
            self.new[name] = self.old[name].removesuffix("-rc.1")
        self.new.update(release_stage="stable-candidate-v1.1.0",
                        release_candidate_tag=G.PREFIX + "1.1.0", installer_channel="stable",
                        stable_promotion={"candidate_tag": self.tag, "candidate_sha": self.candidate})
        self.write(G.MANIFEST, json.dumps(self.new))
        for path, data in self.files.items():
            self.write(G.ROOT + path, data.replace("-rc.1", ""))
        for path, data in G.generated(self.new, self.template).items():
            self.write(path, data.decode())
        self.write(G.ROOT + "README.md", "Stable notes\n")
        self.write(G.ROOT + "docs/release-notes/v1.1.0.md", "Release notes\n")

    def check(self):
        return G.check(self.repo, self.tag, self.candidate, self.commit())

    def test_allowed_promotion_and_workflow(self):
        result = self.check()
        self.assertEqual(result["status"], "passed")
        self.assertEqual(result, G.workflow_check(self.repo, result["promotion_sha"]))

    def test_extra_functional_line(self):
        self.write(G.ROOT + "agent/linux_host_agent.py",
                   'VERSION = "0.5.0"\nprint("unchanged")\nprint("new")\n')
        with self.assertRaisesRegex(ValueError, "unexpected source"):
            self.check()

    def test_version_only_not_global_replacement(self):
        self.write(G.ROOT + "edge-driver/src/computerhost/constants.lua",
                   'M.DRIVER_VERSION = "0.5.0"\nM.PROFILE_MIGRATION_VERSION = nil\n')
        with self.assertRaises(ValueError):
            self.check()

    def test_mode_change(self):
        self.git("add", "-A")
        self.git("update-index", "--chmod=+x", G.ROOT + "README.md")
        self.git("commit", "-m", "mode change")
        with self.assertRaisesRegex(ValueError, "mode/type"):
            G.check(self.repo, self.tag, self.candidate, self.git("rev-parse", "HEAD"))

    def test_unlisted_ci_file(self):
        self.write(G.ROOT + "scripts/ci/new-test.py", "print('test')\n")
        with self.assertRaisesRegex(ValueError, "unexpected new path"):
            self.check()

    def test_workflow_change(self):
        self.write(".github/workflows/release.yml", "changed workflow\n")
        with self.assertRaisesRegex(ValueError, "unapproved changed path"):
            self.check()

    def test_rename(self):
        (self.repo / (G.ROOT + "README.md")).rename(self.repo / (G.ROOT + "renamed.md"))
        with self.assertRaises(ValueError):
            self.check()

    def test_dependency_change(self):
        self.write(G.ROOT + "dependency.lock", "changed dependency\n")
        with self.assertRaisesRegex(ValueError, "unapproved changed path"):
            self.check()

    def test_manifest_build_change(self):
        self.new["linux_installer"] = {"go_version": "1.26"}
        self.write(G.MANIFEST, json.dumps(self.new))
        with self.assertRaisesRegex(ValueError, "non-release manifest"):
            self.check()

    def test_invitation_content_change(self):
        path = G.GENERATED[0]
        self.write(path, G.generated(self.new, self.template)[path].decode() + "var extra = true\n")
        with self.assertRaisesRegex(ValueError, "unexpected source"):
            self.check()

    def test_invitation_identity_change(self):
        self.new["smartthings_stable_channel"] = {"invitation_url":
            "https://bestow-regional.api.smartthings.com/invite/Other"}
        self.write(G.MANIFEST, json.dumps(self.new))
        with self.assertRaisesRegex(ValueError, "non-release manifest"):
            self.check()

    def test_missing_pin(self):
        del self.new["stable_promotion"]
        self.write(G.MANIFEST, json.dumps(self.new))
        with self.assertRaisesRegex(ValueError, "stable release requires"):
            G.workflow_check(self.repo, self.commit())

    def test_tag_moved(self):
        head = self.commit()
        self.git("tag", "-f", self.tag, head)
        with self.assertRaisesRegex(ValueError, "tag does not resolve"):
            G.check(self.repo, self.tag, self.candidate, head)

    def test_historical_exceptions_not_reusable(self):
        head = self.commit()
        with self.assertRaisesRegex(ValueError, "historical exceptions"):
            G.check(self.repo, self.tag, self.candidate, head, historical=True)


@unittest.skipUnless(os.environ.get("CHL_HISTORICAL_PROMOTION_REPLAY") == "1",
                     "real history replay requires full Git history")
class HistoricalReplay(unittest.TestCase):
    def test_actual_promotion_and_functional_mutation(self):
        repo = SCRIPT.parents[3]
        tag = G.PREFIX + "1.0.0-rc.5"
        result = G.check(repo, tag, G.HISTORICAL_RC, G.HISTORICAL_STABLE, historical=True)
        self.assertEqual(result["status"], "passed")
        # Use a private index; no checkout, working-tree mutation, ref or tag change.
        with tempfile.TemporaryDirectory() as work:
            env = dict(os.environ, GIT_INDEX_FILE=str(Path(work) / "index"),
                       GIT_AUTHOR_NAME="Fixture", GIT_AUTHOR_EMAIL="fixture@example.invalid",
                       GIT_COMMITTER_NAME="Fixture", GIT_COMMITTER_EMAIL="fixture@example.invalid")
            def git(*args, data=None):
                return subprocess.check_output(["git", "-C", str(repo), *args],
                                               input=data, env=env).strip().decode()
            git("read-tree", G.HISTORICAL_STABLE)
            path = G.ROOT + "agent/linux_host_agent.py"
            data = G.git(repo, "show", G.HISTORICAL_STABLE + ":" + path) + b"\nprint('unexpected')\n"
            oid = git("hash-object", "-w", "--stdin", data=data)
            git("update-index", "--cacheinfo", "100644," + oid + "," + path)
            tree = git("write-tree")
            commit = git("commit-tree", tree, "-p", G.HISTORICAL_STABLE, "-m", "negative fixture")
            with self.assertRaisesRegex(ValueError, "unexpected source"):
                G.check(repo, tag, G.HISTORICAL_RC, commit, historical=True)


if __name__ == "__main__":
    unittest.main()
