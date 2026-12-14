"""Developer-only stand-in fixtures: no real server, root helper or network."""
import importlib.util
from dataclasses import replace
import ipaddress
import os
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock

PROJECT = Path(__file__).resolve().parents[2]


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


standin = load("pi_migration_standin_fixture",
               PROJECT / "experimental/scripts/pi_migration_standin.py")


class StandinTests(unittest.TestCase):
    def test_fixed_private_tree_and_exclusive_lock(self):
        with tempfile.TemporaryDirectory() as directory:
            root = standin.private_directory(Path(directory))
            with standin.exclusive_run(root):
                with self.assertRaisesRegex(RuntimeError, "another stand-in"):
                    with standin.exclusive_run(root):
                        self.fail("duplicate lock acquired")
                dt = standin.synthetic_tree(root)
                self.assertEqual((dt / "compatible").read_bytes(),
                                 b"raspberrypi,4-model-b\0brcm,bcm2711\0")
                self.assertEqual(standin.synthetic_tree(root), dt)
                (dt / "model").write_bytes(b"unexpected")
                with self.assertRaisesRegex(RuntimeError, "unexpected synthetic"):
                    standin.synthetic_tree(root)
            with standin.exclusive_run(root):
                pass

    def test_legacy_wire_fixture_suppresses_actual_wol_target(self):
        class State:
            enable_power = False

            def info(self):
                return {"hostname": "real-host", "features": ["wol-metadata"],
                        "power_actions": [], **agent.network_details(agent.default_interface())}

        agent = SimpleNamespace(AgentState=State, default_interface=lambda: "real",
                                network_details=lambda _: {"wol_mac": "real"},
                                request_power=lambda *_: self.fail("real helper called"))
        standin.configure(agent, "legacy", None)
        info = State().info()
        self.assertEqual(info["hostname"], standin.NAME)
        self.assertEqual(info["features"], ["wol-metadata"])
        self.assertIsNone(info["wol_mac"])
        self.assertIsNone(info["wol_broadcast"])
        self.assertEqual(info["power_actions"], [])
        with self.assertRaisesRegex(RuntimeError, "disabled"):
            agent.request_power("socket", "reboot")
        state = State()
        state.enable_power = True
        with self.assertRaisesRegex(RuntimeError, "enabled power"):
            state.info()

    def test_actual_marked_agent_probe_and_info(self):
        agent = load("standin_actual_marked_agent", PROJECT / "agent/linux_host_agent.py")
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            dt = standin.synthetic_tree(root)
            standin.configure(agent, "marked", dt)
            state = agent.AgentState("aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
                                     "0" * 64, False, str(root / "never.sock"), None, None)
            state.suspend._sample(hardware_only=True)
            result = state.info()
            self.assertIn("hardware-capabilities-v1", result["features"])
            self.assertEqual(result["hardware"]["wake_on_lan"], "unsupported")
            self.assertEqual(result["hardware"]["suspend"], "unsupported")
            self.assertEqual(result["hostname"], standin.NAME)
            self.assertEqual(result["power_actions"], [])
            self.assertNotIn("wol-metadata", result["features"])
            self.assertFalse(any(k.startswith("wol_") for k in result))

    def test_run_uses_fixed_safe_arguments_and_clears_environment(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            # Fake source intentionally inspects only launch arguments.
            source = root / "fixture.py"
            source.write_text(
                "import os\n"
                "VERSION='fixture'\n"
                "class AgentState:\n"
                "    def info(self): return {}\n"
                "def main(argv):\n"
                "    assert 'LINUX_HOST_ENABLE_POWER' not in os.environ\n"
                "    assert 'LINUX_HOST_WOL_INTERFACE' not in os.environ\n"
                "    return argv\n")
            with mock.patch.dict(os.environ, {"LINUX_HOST_ENABLE_POWER": "1",
                                              "LINUX_HOST_WOL_INTERFACE": "real"}):
                result = standin.run(SimpleNamespace(mode="legacy"), source,
                                     ipaddress.IPv4Address("127.0.0.1"), root)
            self.assertEqual(result, ["--bind", "127.0.0.1", "--port", "8766",
                                      "--state-dir", str(root / "state"),
                                      "--helper-socket", str(root / "never-create-power.sock")])
            (root / "never-create-power.sock").touch()
            with self.assertRaisesRegex(RuntimeError, "helper socket must not exist"):
                standin.run(SimpleNamespace(mode="legacy"), source,
                            ipaddress.IPv4Address("127.0.0.1"), root)

    def test_fresh_fixture_is_fixed_and_separate(self):
        migration = standin.MIGRATION_FIXTURE
        fresh = standin.FRESH_FIXTURE
        self.assertEqual((migration.root, migration.port, migration.name),
                         (standin.ROOT, 8766, standin.NAME))
        self.assertEqual(fresh.root.parent, migration.root.parent)
        self.assertEqual(fresh.root.name, "computer-host-lan-pi-fresh-standin")
        self.assertEqual(fresh.port, 8767)
        self.assertNotEqual(fresh.name, migration.name)
        with tempfile.TemporaryDirectory() as directory:
            migration_root = standin.private_directory(Path(directory) / "migration")
            fresh_root = standin.private_directory(Path(directory) / "fresh")
            with standin.exclusive_run(migration_root):
                with standin.exclusive_run(fresh_root):
                    with self.assertRaisesRegex(RuntimeError, "another stand-in"):
                        with standin.exclusive_run(fresh_root):
                            self.fail("duplicate fresh lock acquired")

    def test_fresh_cli_dispatch_and_legacy_refusal(self):
        fresh = standin.FRESH_FIXTURE
        with tempfile.TemporaryDirectory() as directory:
            fixture = replace(fresh, root=Path(directory) / "fresh")
            args = ["--agent-tree", str(PROJECT.parent), "--fixture", "fresh"]
            with mock.patch.dict(standin.FIXTURES, {"fresh": fixture}), \
                    mock.patch.object(standin.os, "getuid", return_value=os.getuid()), \
                    mock.patch.object(standin.os, "geteuid", return_value=os.geteuid()):
                with self.assertRaises(SystemExit) as failure:
                    standin.main(args + ["--mode", "legacy"])
                self.assertEqual(failure.exception.code, 2)
                self.assertFalse(fixture.root.exists())
            # Patch the directory/lock functions to avoid root-dependent
            # permissions when exercising only the CLI dispatch.
            with mock.patch.dict(standin.FIXTURES, {"fresh": fixture}), \
                    mock.patch.object(standin.os, "getuid", return_value=1000), \
                    mock.patch.object(standin.os, "geteuid", return_value=1000), \
                    mock.patch.object(standin.os, "umask"), \
                    mock.patch.object(standin, "private_directory", return_value=fixture.root) as private, \
                    mock.patch.object(standin, "exclusive_run"), \
                    mock.patch.object(standin, "run", return_value=0) as run:
                self.assertEqual(standin.main(args + ["--mode", "marked"]), 0)
                private.assert_called_once_with(fixture.root)
                self.assertEqual(run.call_args.args[2], ipaddress.IPv4Address("127.0.0.1"))
                self.assertEqual(run.call_args.args[3], fixture.root)
                self.assertEqual(run.call_args.kwargs["fixture"], fixture)

    def test_fresh_run_has_distinct_fixed_endpoint_and_state(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "marked.py"
            source.write_text(
                "VERSION='fixture'\n"
                "DT_ROOTS=()\n"
                "HARDWARE_FEATURE='hardware-capabilities-v1'\n"
                "class AgentState:\n"
                "    enable_power=False\n"
                "    def info(self): return {'power_actions': []}\n"
                "def installation_id(path): return 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'\n"
                "def main(argv):\n"
                "    installation_id(None)\n"
                "    return argv, AgentState().info()\n")
            with mock.patch.object(standin, "read_peer_identity", return_value=None):
                args, info = standin.run(SimpleNamespace(mode="marked"), source,
                                        ipaddress.IPv4Address("127.0.0.1"), root,
                                        fixture=standin.FRESH_FIXTURE)
            self.assertEqual(args, ["--bind", "127.0.0.1", "--port", "8767",
                                   "--state-dir", str(root / "state"),
                                   "--helper-socket", str(root / "never-create-power.sock")])
            self.assertEqual(info["hostname"], "Pi fresh stand-in")
            self.assertEqual(info["power_actions"], [])

    def test_fresh_identity_guard_rejects_migration_and_production_duplicates(self):
        identifier = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
        other = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
        for peers in ([identifier], [other, identifier], [other, None, identifier]):
            with self.subTest(peers=peers):
                agent = SimpleNamespace(installation_id=mock.Mock(return_value=identifier))
                original = agent.installation_id
                standin.guard_fresh_identity(agent)
                with mock.patch.object(standin, "read_peer_identity", side_effect=peers):
                    with self.assertRaisesRegex(RuntimeError, "identity collides"):
                        agent.installation_id(Path("fresh-id"))
                original.assert_called_once_with(Path("fresh-id"))
        agent = SimpleNamespace(installation_id=lambda _: identifier)
        standin.guard_fresh_identity(agent)
        with mock.patch.object(standin, "read_peer_identity",
                               side_effect=[other, None, None]) as read:
            self.assertEqual(agent.installation_id(Path("fresh-id")), identifier)
            self.assertFalse(read.call_args_list[0].kwargs["allow_unreadable"])
            self.assertTrue(read.call_args_list[1].kwargs["allow_unreadable"])

    def test_read_peer_identity_is_read_only_and_refuses_symlink(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "installation-id"
            self.assertIsNone(standin.read_peer_identity(path))
            self.assertFalse(path.exists())
            identifier = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
            path.write_text(identifier + "\n")
            self.assertEqual(standin.read_peer_identity(path), identifier)
            self.assertEqual(path.read_text(), identifier + "\n")
            link = path.with_name("link")
            link.symlink_to(path)
            with self.assertRaises(OSError):
                standin.read_peer_identity(link)
            with mock.patch.object(standin.os, "open", side_effect=PermissionError):
                self.assertIsNone(standin.read_peer_identity(path, allow_unreadable=True))
                with self.assertRaises(PermissionError):
                    standin.read_peer_identity(path)

    def test_symlink_state_refused_and_mode_checked(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            state = standin.private_directory(root / "state")
            target = root / "unrelated"
            target.write_text("unchanged")
            (state / "installation-id").symlink_to(target)
            with self.assertRaisesRegex(RuntimeError, "state cannot be a symlink"):
                standin.run(SimpleNamespace(mode="legacy"), root / "unused.py",
                            ipaddress.IPv4Address("127.0.0.1"), root)
            self.assertEqual(target.read_text(), "unchanged")
            with self.assertRaisesRegex(RuntimeError, "checkout does not match"):
                standin.configure(SimpleNamespace(), "marked", root)


if __name__ == "__main__":
    unittest.main()
