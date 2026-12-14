"""Power-helper acknowledgement and systemctl resolution tests."""
from pathlib import Path
import json
import os
import runpy
import socket
import threading
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "agent"))
import power_helper


class FakeConnection:
    def __init__(self, uid, payload, events):
        self.uid = uid
        self.payload = payload
        self.events = events

    def settimeout(self, seconds):
        self.events.append(("timeout", seconds))

    def getsockopt(self, level, option, length):
        assert level == socket.SOL_SOCKET
        assert option == socket.SO_PEERCRED
        assert length == struct.calcsize("3i")
        return struct.pack("3i", 1234, self.uid, self.uid)

    def recv(self, size):
        assert 0 < size <= 33
        result, self.payload = self.payload[:size], self.payload[size:]
        return result

    def sendall(self, payload):
        self.events.append(("send", payload))


class SystemctlResolutionTests(unittest.TestCase):
    def test_resolves_absolute_executable_from_trusted_search_path(self):
        with tempfile.TemporaryDirectory() as directory:
            executable = Path(directory) / "systemctl"
            executable.write_text("#!/bin/sh\nexit 0\n", encoding="ascii")
            executable.chmod(0o755)
            with mock.patch.object(power_helper.shutil, "which", return_value=str(executable)) as which:
                self.assertEqual(power_helper.resolve_systemctl(), str(executable.resolve()))
            which.assert_called_once_with(
                "systemctl", path=power_helper.SYSTEMCTL_SEARCH_PATH
            )

    def test_missing_systemctl_fails_closed(self):
        with mock.patch.object(power_helper.shutil, "which", return_value=None):
            with self.assertRaisesRegex(RuntimeError, "not found"):
                power_helper.resolve_systemctl()

    def test_non_executable_resolution_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            candidate = Path(directory) / "systemctl"
            candidate.write_text("not executable", encoding="ascii")
            candidate.chmod(0o600)
            with mock.patch.object(power_helper.shutil, "which", return_value=str(candidate)):
                with self.assertRaisesRegex(RuntimeError, "not an executable"):
                    power_helper.resolve_systemctl()


class HelperAcknowledgementTests(unittest.TestCase):
    @staticmethod
    def invoke(conn, executor, events, sleeper=None):
        # Tests must never execute a real power operation, or depend on the
        # test runner having systemctl installed at a specific path.
        with mock.patch.object(power_helper.Path, "is_file", return_value=True), \
             mock.patch.object(power_helper.os, "access", return_value=True):
            return power_helper.handle_connection(
                conn, 1001, "/usr/bin/systemctl", executor,
                sleeper or (lambda seconds: events.append(("sleep", seconds))),
            )

    def test_shutdown_acknowledged_before_delay_and_execution(self):
        events = []
        conn = FakeConnection(1001, b"shutdown\n", events)

        def executor(command):
            events.append(("execute", command))

        self.assertTrue(self.invoke(conn, executor, events))
        self.assertEqual(events[-3:], [
            ("send", b"OK\n"),
            ("sleep", power_helper.SHUTDOWN_ACK_GRACE_SECONDS),
            ("execute", ["/usr/bin/systemctl", "--no-block", "poweroff"]),
        ])
        self.assertGreaterEqual(power_helper.SHUTDOWN_ACK_GRACE_SECONDS, 0.5)

    def test_reboot_uses_the_same_acknowledgement_grace(self):
        events = []
        conn = FakeConnection(1001, b"reboot\n", events)

        def executor(command):
            events.append(("execute", command))

        self.assertTrue(self.invoke(conn, executor, events))
        self.assertEqual(events[-3:], [
            ("send", b"OK\n"),
            ("sleep", power_helper.SHUTDOWN_ACK_GRACE_SECONDS),
            ("execute", ["/usr/bin/systemctl", "--no-block", "reboot"]),
        ])

    def test_delayed_failure_cannot_be_turned_into_a_false_second_reply(self):
        events = []
        conn = FakeConnection(1001, b"reboot\n", events)

        def executor(command):
            events.append(("execute", command))
            raise FileNotFoundError("systemctl disappeared")

        self.assertFalse(self.invoke(conn, executor, events))
        self.assertEqual([item[1] for item in events if item[0] == "send"], [b"OK\n"])
        self.assertEqual(events[-2][0], "sleep")

    def test_legacy_undated_suspend_never_executes(self):
        events = []
        conn = FakeConnection(1001, b"suspend\n", events)
        executor = mock.Mock()
        self.assertFalse(self.invoke(conn, executor, events))
        executor.assert_not_called()
        self.assertEqual(events[-1], ("send", b"REFUSED\n"))

    def test_missing_systemctl_before_shutdown_is_rejected(self):
        events = []
        conn = FakeConnection(1001, b"shutdown\n", events)
        executor = mock.Mock()
        with mock.patch.object(power_helper.Path, "is_file", return_value=False):
            self.assertFalse(power_helper.handle_connection(
                conn, 1001, "/missing/systemctl", executor,
                sleeper=lambda seconds: events.append(("sleep", seconds)),
            ))
        self.assertIn(("send", b"ERROR\n"), events)
        executor.assert_not_called()
        self.assertFalse(any(item[0] == "sleep" for item in events))

    def test_unauthorized_peer_is_denied_without_running_systemctl(self):
        events = []
        conn = FakeConnection(2002, b"shutdown\n", events)
        executor = mock.Mock()
        self.assertFalse(self.invoke(conn, executor, events))
        self.assertIn(("send", b"DENIED\n"), events)
        executor.assert_not_called()

    def test_systemctl_runner_waits_for_job_acceptance_without_blocking_poweroff(self):
        with mock.patch.object(power_helper.subprocess, "run") as run:
            power_helper.run_systemctl([
                "/usr/bin/systemctl", "--no-block", "poweroff"
            ])
        self.assertEqual(power_helper.SYSTEMCTL_TIMEOUT_SECONDS, 2.5)
        run.assert_called_once_with(
            ["/usr/bin/systemctl", "--no-block", "poweroff"],
            check=True,
            timeout=power_helper.SYSTEMCTL_TIMEOUT_SECONDS,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            close_fds=True,
        )


class SuspendStatusTests(unittest.TestCase):
    def test_shared_probe_source_is_identical(self):
        def region(path):
            text = path.read_text(encoding="utf-8")
            start = "# BEGIN SHARED READ-ONLY HARDWARE PROBE\n"
            end = "# END SHARED READ-ONLY HARDWARE PROBE\n"
            self.assertEqual(text.count(start), 1)
            self.assertEqual(text.count(end), 1)
            return text.split(start, 1)[1].split(end, 1)[0]
        self.assertEqual(region(ROOT / "agent/linux_host_agent.py"),
                         region(ROOT / "agent/power_helper.py"))

    def test_sync_generator_changes_only_marked_region_and_rejects_bad_markers(self):
        tool = runpy.run_path(str(ROOT / "scripts/sync_hardware_probe.py"))
        start, end = tool["START"], tool["END"]
        sync = tool["synchronized"]
        canonical = "agent prefix\n" + start + "new probe\n" + end + "agent suffix\n"
        helper = "helper prefix\n" + start + "old probe\n" + end + "helper suffix\n"
        expected = "helper prefix\n" + start + "new probe\n" + end + "helper suffix\n"
        self.assertEqual(sync(canonical, helper), expected)
        self.assertEqual(sync(canonical, expected), expected)
        for malformed in ("no markers\n", end + start, start + start + end,
                          start + end + end):
            with self.subTest(malformed=malformed), self.assertRaises(ValueError):
                sync(canonical, malformed)

    def test_root_policy_distinguishes_stable_and_transient_evidence(self):
        for kernel, virtual, logind, eligibility, dispatch in (
                ("supported", "none_detected", "yes", "supported", "clear"),
                ("supported", "none_detected", "inhibited", "supported", "blocked"),
                ("supported", "none_detected", "inhibitor-blocked", "supported", "blocked"),
                ("supported", "none_detected", "challenge-inhibitor-blocked", "supported", "blocked"),
                ("supported", "none_detected", "no", "unknown", "clear"),
                ("supported", "none_detected", "challenge", "unknown", "clear"),
                ("supported", "none_detected", "na", "unsupported", "clear"),
                ("supported", "detected", "yes", "unknown", "clear"),
                ("supported", "unknown", "yes", "unknown", "clear"),
                ("unknown", "none_detected", "yes", "unknown", "not_checked"),
                ("unsupported", "not_checked", "not_checked", "unsupported", "not_checked")):
            with self.subTest(kernel=kernel, virtual=virtual, logind=logind):
                result = power_helper.root_suspend_status(
                    hardware_reader=lambda: {"suspend": kernel},
                    policy_reader=lambda _: {"virtualization": virtual, "logind": logind},
                    lock_reader=lambda _: "blocked" if logind in power_helper._BLOCKED_LOGIND else "clear")
                self.assertEqual(result, {"kernel": kernel, "virtualization": virtual,
                                          "logind": logind, "eligibility": eligibility,
                                          "inhibitor_observation": dispatch})

    def test_status_uses_properties_not_root_yes_to_classify_blockers(self):
        for locks, eligibility in (("clear", "supported"), ("blocked", "supported"),
                                   ("unknown", "unknown")):
            result = power_helper.root_suspend_status(
                hardware_reader=lambda: {"suspend": "supported"},
                policy_reader=lambda _: {"virtualization": "none_detected", "logind": "yes"},
                lock_reader=lambda _: locks)
            self.assertEqual(result["eligibility"], eligibility)
            self.assertEqual(result["inhibitor_observation"], locks)

    def test_confirmed_older_systemd_is_definite_negative(self):
        result = power_helper.root_suspend_status(
            hardware_reader=lambda: {"suspend": "supported"},
            policy_reader=lambda _: {"virtualization": "none_detected", "logind": "yes"},
            lock_reader=lambda _: "unsupported")
        self.assertEqual(result["eligibility"], "unsupported")
        self.assertEqual(result["inhibitor_observation"], "not_checked")

    def test_unexpected_or_invalid_probe_is_fixed_unknown(self):
        for reader in (mock.Mock(side_effect=TypeError("private detail")),
                       lambda: {"suspend": "private detail"}):
            result = power_helper.root_suspend_status(hardware_reader=reader)
            self.assertEqual(set(result.values()), {"unknown"})

    def test_status_query_is_read_only_and_credential_checked(self):
        status = {"kernel": "supported", "virtualization": "detected",
                  "logind": "yes", "eligibility": "unknown", "inhibitor_observation": "clear"}
        for uid in (1001, 2002):
            events = []
            conn = FakeConnection(uid, power_helper.SUSPEND_STATUS_REQUEST, events)
            executor = mock.Mock()
            sleeper = mock.Mock()
            with mock.patch.object(power_helper, "root_suspend_status", return_value=status) as probe:
                self.assertEqual(power_helper.handle_connection(
                    conn, 1001, "/unused/systemctl", executor, sleeper), uid == 1001)
                if uid == 1001:
                    probe.assert_called_once_with()
                    reply = events[-1][1]
                    self.assertLessEqual(len(reply), power_helper.SUSPEND_STATUS_MAX_REPLY)
                    self.assertEqual(json.loads(reply), status)
                else:
                    probe.assert_not_called()
                    self.assertEqual(events[-1], ("send", b"DENIED\n"))
            executor.assert_not_called()
            sleeper.assert_not_called()
        self.assertIsNone(power_helper.authorize_and_parse(
            1001, 1001, power_helper.SUSPEND_STATUS_REQUEST))
        self.assertEqual(set(power_helper.ALLOWED), {"shutdown", "reboot"})

    def test_malformed_status_query_does_not_run_probe(self):
        for payload in (b"suspend-status", b"suspend-status\nextra",
                        b"suspend-status\n\n", b"suspend-status \n"):
            events = []
            conn = FakeConnection(1001, payload, events)
            executor = mock.Mock()
            with mock.patch.object(power_helper, "root_suspend_status") as probe:
                self.assertFalse(power_helper.handle_connection(
                    conn, 1001, "/unused/systemctl", executor))
                probe.assert_not_called()
            executor.assert_not_called()
            self.assertEqual(events[-1], ("send", b"DENIED\n"))


class SocketAcknowledgementTests(unittest.TestCase):
    def test_agent_receives_shutdown_ok_before_systemctl_is_invoked(self):
        """Exercise the actual Unix socket handshake without powering off."""
        import linux_host_agent as agent

        with tempfile.TemporaryDirectory() as directory:
            path = str(Path(directory) / "power.sock")
            executable = Path(directory) / "systemctl"
            executable.write_text("#!/bin/sh\nexit 0\n", encoding="ascii")
            executable.chmod(0o755)

            listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            listener.bind(path)
            listener.listen(1)
            sleeping = threading.Event()
            release = threading.Event()
            executed = []
            results = []

            def grace_period(seconds):
                self.assertEqual(seconds, power_helper.SHUTDOWN_ACK_GRACE_SECONDS)
                sleeping.set()
                if not release.wait(timeout=3):
                    raise AssertionError("test did not release the grace period")

            def run_helper():
                conn, _ = listener.accept()
                with conn:
                    results.append(power_helper.handle_connection(
                        conn, os.getuid(), str(executable),
                        executor=lambda command: executed.append(command),
                        sleeper=grace_period,
                    ))

            worker = threading.Thread(target=run_helper)
            worker.start()
            try:
                # The agent must complete the full OK handshake while the
                # helper's grace period still prevents systemctl invocation.
                agent.request_power(path, "shutdown", timeout=2)
                self.assertTrue(sleeping.wait(timeout=2))
                self.assertEqual(executed, [])
            finally:
                release.set()
                worker.join(timeout=3)
                listener.close()
            self.assertFalse(worker.is_alive())
            self.assertEqual(results, [True])
            self.assertEqual(executed, [[
                str(executable), "--no-block", "poweroff"
            ]])


if __name__ == "__main__":
    unittest.main()
