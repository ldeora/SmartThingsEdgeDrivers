"""D3 wire producer tests. All board/model bytes and IDs are synthetic."""
import json
from pathlib import Path
import sys
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "agent"))
import linux_host_agent as agent

FIXTURES = {case["name"]: case for case in json.loads(
    (ROOT / "shared/hardware-capabilities-v1-fixtures.json").read_text())["cases"]}
NETWORK = {"wol_mac": "02:42:ac:11:00:05", "wol_broadcast": "192.0.2.255",
           "wol_interface": "eth0"}


class HardwareMetadataTests(unittest.TestCase):
    def state(self, enabled=False, interface="eth0"):
        return agent.AgentState("aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
                                "01"*32, enabled, "/unused", interface, None)

    def wire(self, state):
        with mock.patch.object(agent.socket, "gethostname", return_value="fixture"), \
             mock.patch.object(agent, "os_label", return_value="Linux"), \
             mock.patch.object(agent, "network_details", return_value=NETWORK) as network:
            info = state.info()
        self.assertEqual(network.call_count, int("wol-metadata" in info["features"]))
        return info

    def observe(self, state, *, pi=None, machine="x86_64", size=8,
                model=None, policy=None, root="unknown"):
        files = {"/sys/power/state": b"freeze mem disk\n",
                 "/sys/power/mem_sleep": b"s2idle [deep]\n"}
        if pi is not None:
            files[agent.DT_ROOTS[0]+"/compatible"] = pi
        if model is not None:
            files[agent.DT_ROOTS[0]+"/model"] = model
        def read(path, limit):
            if path not in files:
                raise FileNotFoundError(path)
            return files[path][:limit+1]
        raw = agent.probe_hardware(read, machine_reader=lambda: machine,
                                   pointer_size_reader=lambda: size)
        if policy is None:
            policy = ({"virtualization": "not_checked", "logind": "not_checked"}
                      if raw["suspend"] == "unsupported" else
                      {"virtualization": "none_detected", "logind": "challenge"})
        with mock.patch.object(agent, "probe_hardware", return_value=raw), \
             mock.patch.object(agent, "suspend_policy_observation", return_value=policy), \
             mock.patch.object(agent, "query_suspend_eligibility", return_value=root) as query:
            state.suspend._sample()
        return query

    def assert_fixture(self, state, name):
        expected = dict(FIXTURES[name]["info"])
        # The extension does not couple semantics to a release version.
        expected["agent_version"] = agent.VERSION
        self.assertEqual(self.wire(state), expected)

    def test_startup_is_unknown_and_never_advertises_possible_pi_target(self):
        state = self.state()
        with mock.patch.object(agent, "probe_hardware") as probe, \
             mock.patch.object(agent, "suspend_policy_observation") as policy, \
             mock.patch.object(agent, "query_suspend_eligibility") as root, \
             mock.patch.object(agent, "default_interface") as route:
            self.assert_fixture(state, "startup-unknown")
            probe.assert_not_called()
            policy.assert_not_called()
            root.assert_not_called()
            route.assert_not_called()

    def test_pi_no_wol_even_with_explicit_interface_and_power_opt_in(self):
        for enabled, fixture in ((False, "pi-monitoring"), (True, "pi-enabled")):
            for suffix in (b"4-model-b", b"5-model-b", b"compute-module",
                           b"model-zero-2-w", b"unknown-future-model"):
                with self.subTest(enabled=enabled, suffix=suffix):
                    state = self.state(enabled)
                    query = self.observe(state, pi=b"raspberrypi,"+suffix+b"\0",
                                         machine="aarch64", model=b"Synthetic Pi\0")
                    query.assert_not_called()
                    self.assert_fixture(state, fixture)
                    self.assertFalse(state.suspend.available())
                    with mock.patch.object(agent, "network_details") as network, \
                         mock.patch.object(agent, "default_interface") as route:
                        info = state.info()
                        self.assertFalse(any(k.startswith("wol_") for k in info))
                        network.assert_not_called()
                        route.assert_not_called()

    def test_pi_denial_sticky_through_failed_or_conflicting_sample(self):
        state = self.state(True)
        self.observe(state, root="supported")
        self.assertTrue(state.suspend.available())
        self.observe(state, pi=b"raspberrypi,future\0", machine="aarch64")
        self.assertEqual(self.wire(state)["hardware"]["wake_on_lan"], "unsupported")
        with mock.patch.object(agent, "probe_hardware", side_effect=OSError()):
            state.suspend._sample()
        self.assertEqual(self.wire(state)["hardware"]["suspend"], "unsupported")
        query = self.observe(state, pi=b"vendor,other-board\0", root="supported")
        query.assert_not_called()
        info = self.wire(state)
        self.assertEqual(info["hardware"]["wake_on_lan"], "unsupported")
        self.assertEqual(info["power_actions"], ["reboot", "shutdown"])
        self.assertNotIn("wol-metadata", info["features"])

    def test_pc_unknown_wol_keeps_existing_metadata_and_actions(self):
        for enabled, fixture in ((False, "pc-monitoring"), (True, "pc-supported")):
            state = self.state(enabled)
            query = self.observe(state, root="supported")
            self.assertEqual(query.call_count, int(enabled))
            self.assert_fixture(state, fixture)

    def test_arm64_target_and_32bit_userspace_are_separate(self):
        state = self.state()
        self.observe(state, machine="aarch64", size=4)
        self.assert_fixture(state, "arm64-32bit-userspace")
        self.observe(state, machine="armv7l", size=4)
        self.assert_fixture(state, "unsupported-target")
        self.observe(state, machine="riscv64", size=8)
        info = self.wire(state)["hardware"]
        self.assertNotIn("architecture", info)
        self.assertEqual(info["architecture_state"], "unsupported")
        self.assertEqual(info["userspace_bits"], 64)
        self.observe(state, machine=None, size=None)
        info = self.wire(state)["hardware"]
        self.assertEqual(info["architecture_state"], "unknown")
        self.assertNotIn("architecture", info)
        self.assertNotIn("userspace_bits", info)

    def test_model_bounded_sanitized_and_never_classifies_pi(self):
        for model, expected in ((b"Raspberry Pi marketing text\0", "Raspberry Pi marketing text"),
                                (b"  Board  \0", "Board"),
                                (b"x"*255+b"\0", "x"*255),
                                (b"x"*256+b"\0", None),
                                (b"x\x00y\0", None),
                                (b"x\ny\0", None),
                                (b"\xff\0", None),
                                (b"unterminated", None)):
            state = self.state()
            self.observe(state, pi=b"vendor,other-board\0", model=model)
            info = self.wire(state)
            self.assertEqual(info["hardware"].get("model"), expected)
            self.assertEqual(info["hardware"]["wake_on_lan"], "unknown")
            self.assertIn("wol-metadata", info["features"])

    def test_inconclusive_dt_withholds_target_not_explicit_denial(self):
        state = self.state()
        self.observe(state, pi=b"unterminated")
        info = self.wire(state)
        self.assertEqual(info["hardware"]["wake_on_lan"], "unknown")
        self.assertNotIn("wol-metadata", info["features"])
        self.observe(state, pi=b"vendor,board\0")
        self.assertIn("wol-metadata", self.wire(state)["features"])

    def test_monitoring_only_worker_retries_unknown_until_classified(self):
        for recovered in ("absent", "pi"):
            with self.subTest(recovered=recovered):
                state = self.state()
                cache = state.suspend
                raw = {"pi": recovered, "architecture": "amd64",
                       "architecture_state": "supported", "userspace_bits": 64,
                       "suspend": "unsupported" if recovered == "pi" else "supported"}
                with mock.patch.object(agent, "probe_hardware",
                                       side_effect=[OSError(), OSError(), raw]) as probe, \
                     mock.patch.object(agent, "suspend_policy_observation") as policy, \
                     mock.patch.object(agent, "query_suspend_eligibility") as root, \
                     mock.patch.object(cache._stop, "wait", return_value=False) as wait, \
                     mock.patch("builtins.print"):
                    cache._run()
                    self.assertEqual(probe.call_count, 3)
                    self.assertEqual(wait.call_args_list, [mock.call(30), mock.call(30)])
                    policy.assert_not_called()
                    root.assert_not_called()
                info = self.wire(state)
                self.assertEqual(info["hardware"]["wake_on_lan"],
                                 "unsupported" if recovered == "pi" else "unknown")
                self.assertEqual("wol-metadata" in info["features"], recovered != "pi")
                self.assertEqual(info["power_actions"], [])

    def test_monitoring_only_inconclusive_startup_has_no_repeated_policy_queries(self):
        state = self.state()
        cache = state.suspend
        unknown = {"pi": "unknown", "suspend": "unknown"}
        recovered = {"pi": "non_pi", "suspend": "supported",
                     "architecture": "arm64", "architecture_state": "supported",
                     "userspace_bits": 64}
        with mock.patch.object(agent, "probe_hardware",
                               side_effect=[unknown, unknown, recovered]) as probe, \
             mock.patch.object(agent, "suspend_policy_observation", return_value={
                 "virtualization": "unknown", "logind": "unknown"}) as policy, \
             mock.patch.object(agent, "query_suspend_eligibility") as root, \
             mock.patch.object(cache._stop, "wait", return_value=False), \
             mock.patch("builtins.print"):
            cache._run()
            self.assertEqual(probe.call_count, 3)
            policy.assert_called_once_with("unknown")
            root.assert_not_called()
        self.assertIn("wol-metadata", self.wire(state)["features"])

    def test_static_metadata_visible_before_policy_and_root_query(self):
        state = self.state(True)
        raw = {"pi": "absent", "suspend": "supported",
               "architecture": "amd64", "architecture_state": "supported",
               "userspace_bits": 64}
        def assert_initial_view():
            info = self.wire(state)
            self.assertEqual(info["hardware"]["architecture"], "amd64")
            self.assertIn("wol-metadata", info["features"])
            self.assertEqual(info["hardware"]["suspend"], "unknown")
            self.assertEqual(info["power_actions"], ["reboot", "shutdown"])
        def policy(_):
            assert_initial_view()
            return {"virtualization": "none_detected", "logind": "challenge"}
        def root(_):
            assert_initial_view()
            return "supported"
        with mock.patch.object(agent, "probe_hardware", return_value=raw), \
             mock.patch.object(agent, "suspend_policy_observation", side_effect=policy), \
             mock.patch.object(agent, "query_suspend_eligibility", side_effect=root):
            state.suspend._sample()
        self.assertEqual(self.wire(state)["hardware"]["suspend"], "supported")
        self.assertIn("suspend", self.wire(state)["power_actions"])

    def test_local_pi_denial_revokes_positive_lease_before_policy_finishes(self):
        state = self.state(True)
        self.observe(state, root="supported")
        raw = {"pi": "pi", "suspend": "unsupported",
               "architecture": "arm64", "architecture_state": "supported"}
        def policy(kernel):
            self.assertEqual(kernel, "unsupported")
            info = self.wire(state)
            self.assertEqual(info["hardware"]["wake_on_lan"], "unsupported")
            self.assertEqual(info["hardware"]["suspend"], "unsupported")
            self.assertNotIn("suspend", info["power_actions"])
            self.assertNotIn("wol-metadata", info["features"])
            return {"virtualization": "not_checked", "logind": "not_checked"}
        with mock.patch.object(agent, "probe_hardware", return_value=raw), \
             mock.patch.object(agent, "suspend_policy_observation", side_effect=policy) as check, \
             mock.patch.object(agent, "query_suspend_eligibility") as root:
            state.suspend._sample()
            check.assert_called_once_with("unsupported")
            root.assert_not_called()
        self.assertFalse(state.suspend.available())

    def test_kernel_denial_survives_startup_diagnostic_failure(self):
        state = self.state(True)
        self.observe(state, root="supported")
        raw = {"pi": "absent", "suspend": "unsupported",
               "architecture": "amd64", "architecture_state": "supported"}
        with mock.patch.object(agent, "probe_hardware", return_value=raw), \
             mock.patch.object(agent, "suspend_policy_observation") as policy, \
             mock.patch("builtins.print", side_effect=[OSError(), None]):
            state.suspend._sample(first=True)
            policy.assert_not_called()
        info = self.wire(state)
        self.assertEqual(info["hardware"]["suspend"], "unsupported")
        self.assertNotIn("suspend", info["power_actions"])

    def test_vm_unknown_and_explicit_os_negative_are_distinct(self):
        state = self.state(True)
        query = self.observe(state, policy={"virtualization":"detected","logind":"yes"})
        query.assert_not_called()
        info = self.wire(state)
        self.assertEqual(info["hardware"]["suspend"], "unknown")
        self.assertEqual(info["power_actions"], ["reboot", "shutdown"])
        self.observe(state, root="unsupported")
        self.assertEqual(self.wire(state)["hardware"]["suspend"], "unsupported")
        self.observe(state, root="ineligible")
        self.assertEqual(self.wire(state)["hardware"]["suspend"], "unknown")

    def test_one_snapshot_and_expiry_evaluation_per_info(self):
        state = self.state(True)
        with mock.patch.object(agent, "suspend_clock_ns", return_value=10):
            self.observe(state, root="supported")
        expiry = state.suspend._snapshot.expires
        with mock.patch.object(agent, "suspend_clock_ns",
                               side_effect=[expiry-1, expiry]) as clock:
            info = self.wire(state)
            self.assertEqual(info["hardware"]["suspend"], "supported")
            self.assertIn("suspend", info["power_actions"])
            clock.assert_called_once_with()
            expired = self.wire(state)
            self.assertEqual(expired["hardware"]["suspend"], "unknown")
            self.assertNotIn("suspend", expired["power_actions"])

    def test_model_does_not_enter_startup_journal(self):
        state = self.state()
        raw = {"pi":"non_pi", "suspend":"unknown", "model":"private-label",
               "architecture_state":"unknown"}
        with mock.patch.object(agent, "probe_hardware", return_value=raw), \
             mock.patch.object(agent, "suspend_policy_observation", return_value={
                 "virtualization":"unknown","logind":"unknown"}), \
             mock.patch("builtins.print") as output:
            state.suspend._sample(first=True)
            self.assertNotIn("private-label", repr(output.call_args_list))
        self.assertEqual(self.wire(state)["hardware"]["model"], "private-label")

    def test_schema_and_fixture_expectations(self):
        schema = json.loads((ROOT / "shared/contract-v2.json").read_text())
        ext = schema["info_extensions"][agent.HARDWARE_FEATURE]
        self.assertEqual(ext["required_fields"], ["wake_on_lan", "suspend"])
        self.assertEqual(ext["optional_fields"]["userspace_bits"]["values"], [32,64])
        # These are reusable consumer expectations, not a second production
        # parser. D6/D8 must consume the vectors through the actual Lua path.
        for name, case in FIXTURES.items():
            with self.subTest(name=name):
                info = case["info"]
                marker = agent.HARDWARE_FEATURE in info["features"]
                obj = info.get("hardware")
                policy_valid = (isinstance(obj, dict) and
                    all(obj.get(key) in ext["capability_values"] for key in ext["required_fields"]))
                expected = case["classification"]
                self.assertEqual(marker, expected != "legacy")
                if marker:
                    self.assertEqual(policy_valid, expected != "malformed-policy")


if __name__ == "__main__":
    unittest.main()
