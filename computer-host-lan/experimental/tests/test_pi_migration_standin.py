"""Developer-only stand-in fixtures: no real server, root helper or network."""
import importlib.util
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
