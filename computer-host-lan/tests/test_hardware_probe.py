"""D1 fixtures: all DT bytes here are synthetic, not physical board captures."""
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "agent"))
import linux_host_agent as agent
import power_helper as helper

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import install_core as core


class HardwareProbeTests(unittest.TestCase):
    def probe(self, *, files=None, machine="aarch64", size=8):
        values = {"/sys/power/state": b"freeze mem disk\n",
                  "/sys/power/mem_sleep": b"s2idle [deep]\n"}
        values.update(files or {})
        calls = []

        def read(path, limit):
            calls.append((path, limit))
            value = values.get(path, FileNotFoundError())
            if isinstance(value, Exception):
                raise value
            return value[:limit + 1] if isinstance(value, bytes) else value

        result = agent.probe_hardware(read, machine_reader=lambda: machine,
                                      pointer_size_reader=lambda: size)
        roots = agent.DT_ROOTS if isinstance(values.get(agent.DT_ROOTS[0] + "/compatible",
                                                        FileNotFoundError()), FileNotFoundError) else agent.DT_ROOTS[:1]
        self.assertEqual(len(calls), 2 * len(roots) + 2)
        self.assertEqual(set(p for p, _ in calls),
                         {root + "/" + field for root in roots
                          for field in ("compatible", "model")} |
                         {"/sys/power/state", "/sys/power/mem_sleep"})
        self.assertTrue(all(limit <= agent.PROBE_LIMIT for _, limit in calls))
        # The same established DT fixture is exercised by all three
        # consumers, not a second hand-written classification table.
        dt_calls = [(p, n) for p, n in calls if not p.startswith("/sys/power/")]
        expected = (result["pi"], result["model"],
                    {k: v for k, v in result["access"].items()
                     if k not in ("power_state", "mem_sleep")})
        for consumer in (helper, core):
            calls.clear()
            self.assertEqual(consumer.probe_device_tree(read), expected)
            self.assertEqual(calls, dt_calls)
        return result

    def test_synthetic_pi_prefix_not_model_allowlist(self):
        for suffix in (b"4-model-b", b"5-model-b", b"4-compute-module",
                       b"model-zero-2-w", b"future-board"):
            with self.subTest(suffix=suffix):
                result = self.probe(files={
                    agent.DT_ROOTS[0] + "/compatible":
                        b"raspberrypi," + suffix + b"\0brcm,bcm2711\0",
                    agent.DT_ROOTS[0] + "/model": b"Synthetic Pi\0"})
                self.assertEqual(result["pi"], "pi")
                self.assertEqual(result["model"], "Synthetic Pi")
                self.assertEqual(result["suspend"], "unsupported")
                self.assertEqual(result["wake_on_lan"], "unsupported")

    def test_non_pi_and_absent_dt(self):
        for raw in (b"vendor,raspberrypi,4-model-b\0",
                    b"vendor,arm-board\0"):
            with self.subTest(raw=raw):
                r = self.probe(files={agent.DT_ROOTS[0] + "/compatible": raw})
                self.assertEqual(r["pi"], "non_pi")
                self.assertEqual(r["suspend"], "supported")
                self.assertEqual(r["wake_on_lan"], "unknown")
        r = self.probe(machine="x86_64")
        self.assertEqual(r["pi"], "absent")
        self.assertEqual(r["suspend"], "supported")

    def test_primary_fallback_only_for_absence(self):
        first, second = (root + "/compatible" for root in agent.DT_ROOTS)
        r = self.probe(files={second: b"raspberrypi,future\0"})
        self.assertEqual(r["pi"], "pi")
        self.assertEqual(r["access"]["compatible_1"], "read")
        r = self.probe(files={first: b"raspberrypi,new\0", second: PermissionError()})
        self.assertEqual(r["pi"], "pi")
        self.assertEqual(r["access"]["compatible_1"], "not_read")
        r = self.probe(files={first: b"vendor,one\0", second: b"vendor,two\0"})
        self.assertEqual(r["pi"], "non_pi")
        self.assertEqual(r["access"]["compatible_1"], "not_read")
        for bad in (PermissionError(), b"broken", b""):
            r = self.probe(files={first: bad, second: b"raspberrypi,new\0"})
            self.assertEqual(r["pi"], "unknown")
            self.assertEqual(r["suspend"], "unknown")
            self.assertEqual(r["access"]["compatible_1"], "not_read")

    def test_truncated_invalid_and_oversized_dt(self):
        path = agent.DT_ROOTS[0] + "/compatible"
        for raw in (b"raspberrypi,new", b"", b"bad token\0", b"x" * 4097,
                    b"\xff\0", b"vendor,a\0\0", b"raspberrypi,\0"):
            with self.subTest(raw=raw[:30]):
                r = self.probe(files={path: raw})
                self.assertEqual(r["pi"], "unknown")
                self.assertEqual(r["access"]["compatible_0"], "invalid")
                self.assertEqual(r["suspend"], "unknown")
        # A complete positive token still forces conservative denial.
        r = self.probe(files={path: b"raspberrypi,new\0bad tail"})
        self.assertEqual(r["pi"], "pi")
        self.assertEqual(r["suspend"], "unsupported")

    def test_model_is_display_only_and_sanitized(self):
        first, second = (root + "/model" for root in agent.DT_ROOTS)
        for raw in (b"Pi\nInjected\0", b"Pi\0junk\0", b"Pi", b"\xff\0",
                    b"X" * 257, b" \0"):
            self.assertIsNone(self.probe(files={first: raw})["model"])
        r = self.probe(files={first: b"Raspberry Pi\0", second: b"Other\0"})
        self.assertIsNone(r["model"])
        self.assertEqual(r["pi"], "unknown")
        r = self.probe(files={first: b"Raspberry Pi\0"})
        self.assertEqual(r["pi"], "unknown")
        self.assertEqual(r["suspend"], "unknown")

    def test_sleep_observations(self):
        for state, modes, expected in (
                (b"freeze mem disk\n", b"[s2idle] deep\n", "supported"),
                (b"mem\n", b"s2idle [deep]\n", "supported"),
                (b"mem\n", b"[shallow]\n", "supported"),
                (b"disk\n", FileNotFoundError(), "unsupported"),
                (b"freeze\n", b"[s2idle]\n", "unknown"),
                (b"standby\n", b"[shallow]\n", "unknown"),
                (b"memory\n", b"[deep]\n", "unknown"),
                (b"mem mem\n", b"[deep]\n", "unknown"),
                (b"mem\n", b"s2idle deep\n", "unknown"),
                (b"mem\n", b"[s2idle] [deep]\n", "unknown"),
                (b"mem\n", b"[future]\n", "unknown"),
                (b"mem\n", b"[deep] deep\n", "unknown"),
                (b"mem\n", PermissionError(), "unknown"),
                (b"mem\n", FileNotFoundError(), "unknown"),
                (PermissionError(), b"[deep]\n", "unknown"),
                (b"mem\x00\n", b"[deep]\n", "unknown"),
                (b"\xff", b"[deep]\n", "unknown")):
            with self.subTest(state=state, modes=modes):
                r = self.probe(files={"/sys/power/state": state,
                                      "/sys/power/mem_sleep": modes})
                self.assertEqual(r["suspend"], expected)

    def test_kernel_architecture_separate_from_userspace(self):
        for machine, size, arch, status, bits in (
                ("x86_64", 8, "amd64", "supported", 64),
                ("aarch64", 8, "arm64", "supported", 64),
                ("aarch64", 4, "arm64", "supported", 32),
                ("x86_64", 4, "amd64", "supported", 32),
                ("armv7l", 4, None, "unsupported", 32),
                ("riscv64", 8, None, "unsupported", 64),
                ("", 0, None, "unknown", None),
                (None, None, None, "unknown", None),
                ("bad\nname", 8, None, "unknown", 64)):
            with self.subTest(machine=machine, size=size):
                r = self.probe(machine=machine, size=size)
                self.assertEqual((r["architecture"], r["architecture_state"],
                                  r["userspace_bits"]), (arch, status, bits))

    def test_unavailable_machine_and_pointer_probe(self):
        with mock.patch.object(agent.os, "uname", side_effect=OSError()), \
                mock.patch.object(agent.struct, "calcsize", side_effect=ValueError()):
            r = agent.probe_hardware(lambda path, limit: b"disk\n")
        self.assertEqual(r["architecture_state"], "unknown")
        self.assertIsNone(r["userspace_bits"])

    def test_real_reader_is_bounded_and_read_only(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "fixture"
            path.write_bytes(b"x" * 100)
            self.assertEqual(agent.read_hardware_bytes(str(path), 8), b"x" * 9)
            self.assertEqual(path.read_bytes(), b"x" * 100)
            self.assertEqual(agent._probe_read(agent.read_hardware_bytes, str(path), 8),
                             ("invalid", None))

    def test_unexpected_probe_reader_failure_does_not_prevent_monitoring(self):
        reader = mock.Mock(side_effect=ValueError("private diagnostic detail"))
        original_probe = agent.probe_hardware
        with (
            tempfile.TemporaryDirectory() as directory,
            mock.patch.object(agent, "probe_hardware",
                              side_effect=lambda: original_probe(reader)),
            mock.patch.object(agent, "BoundedHTTPServer") as server,
            mock.patch.object(agent, "AgentState") as state,
            mock.patch("builtins.print") as output,
        ):
            self.assertEqual(agent.main(["--state-dir", directory]), 0)
            reader.assert_called_once_with(agent.DT_ROOTS[0] + "/compatible",
                                           agent.PROBE_LIMIT)
            state.return_value.metrics.start.assert_called_once_with()
            server.return_value.serve_forever.assert_called_once_with(poll_interval=0.5)
            state.return_value.metrics.close.assert_called_once_with()
            server.return_value.server_close.assert_called_once_with()
            output.assert_any_call("Computer Host hardware probe failed", flush=True)
            self.assertNotIn("private diagnostic detail", repr(output.call_args_list))

    def test_summary_never_contains_model_or_raw_kernel_values(self):
        r = self.probe(files={agent.DT_ROOTS[0] + "/model": b"private-label\0"})
        with mock.patch.object(agent, "probe_hardware", return_value=r):
            summary = agent.hardware_probe_summary()
        self.assertNotIn("model", summary)
        self.assertNotIn("private-label", json.dumps(summary))


if __name__ == "__main__":
    unittest.main()
