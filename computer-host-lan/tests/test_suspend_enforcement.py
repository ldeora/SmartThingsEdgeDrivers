"""D2b2 tests: native suspend is always injected, never invoked on CI."""
import json
from pathlib import Path
import socket
import subprocess
import sys
import threading
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "agent"))
import linux_host_agent as agent
import power_helper as helper


class RootDispatchTests(unittest.TestCase):
    def setUp(self):
        self.now = 10_000_000_000
        self.clock = mock.patch.object(helper, "suspend_clock_ns",
                                       side_effect=lambda: self.now)
        self.clock.start()
        self.addCleanup(self.clock.stop)

    def frame(self, delta=3_000_000_000):
        return helper.SUSPEND_REQUEST_PREFIX + str(self.now + delta).encode() + b"\n"

    def test_expired_short_or_excessive_lifetime_never_probes_or_executes(self):
        for delta in (-1, 0, 700_000_000, 3_300_000_000):
            with self.subTest(delta=delta):
                conn, policy, native = mock.Mock(), mock.Mock(), mock.Mock()
                self.assertFalse(helper.handle_suspend(
                    conn, self.frame(delta), policy=policy, native=native,
                    liveness=lambda _: True))
                conn.sendall.assert_called_once_with(b"REFUSED\n")
                policy.assert_not_called()
                native.assert_not_called()

    def test_malformed_frames_never_execute(self):
        for raw in (b"suspend\n", b"suspend-v1 01\n", b"suspend-v1 -1\n",
                    b"suspend-v1 123", b"suspend-v1 123\nextra\n",
                    b"suspend-v1 12345678901234567890\n"):
            conn, policy, native = mock.Mock(), mock.Mock(), mock.Mock()
            self.assertFalse(helper.handle_suspend(
                conn, raw, policy=policy, native=native, liveness=lambda _: True))
            policy.assert_not_called()
            native.assert_not_called()

    def test_expiry_during_probe_and_disconnect_never_execute(self):
        def slow_policy(_):
            self.now += 3_000_000_000
            return True
        for policy, live in ((slow_policy, lambda _: True),
                             (lambda _: True, mock.Mock(side_effect=[True, False])),
                             (lambda _: False, lambda _: True)):
            conn, native = mock.Mock(), mock.Mock()
            self.assertFalse(helper.handle_suspend(
                conn, self.frame(), policy=policy, native=native, liveness=live))
            conn.sendall.assert_called_once_with(b"REFUSED\n")
            native.assert_not_called()

    def test_actual_serial_queue_rejects_stale_request(self):
        # Real Unix socketpairs; the first connection simulates a status
        # request occupying the single helper thread. No physical executor.
        queued_client, queued_server = socket.socketpair()
        status_client, status_server = socket.socketpair()
        entered, release = threading.Event(), threading.Event()
        replies = []
        uid = helper.os.getuid()
        with queued_client, queued_server, status_client, status_server:
            queued_client.settimeout(2)
            status_client.settimeout(2)
            def status():
                entered.set()
                if not release.wait(2):
                    raise AssertionError("queue test did not release status")
                return {"kernel": "supported", "virtualization": "detected",
                        "logind": "yes", "eligibility": "unknown",
                        "inhibitor_observation": "clear"}
            def worker():
                replies.append(helper.handle_connection(status_server, uid, "/unused"))
                replies.append(helper.handle_connection(queued_server, uid, "/unused"))
            with mock.patch.object(helper, "root_suspend_status", side_effect=status), \
                 mock.patch.object(helper, "fresh_suspend_allowed") as policy, \
                 mock.patch.object(helper, "native_suspend") as native:
                status_client.sendall(b"suspend-status\n")
                task = threading.Thread(target=worker, daemon=True)
                task.start()
                try:
                    self.assertTrue(entered.wait(2))
                    queued_client.sendall(self.frame())
                    self.now += 3_500_000_000
                    release.set()
                    self.assertIn(b"eligibility", status_client.recv(256))
                    self.assertEqual(queued_client.recv(32), b"REFUSED\n")
                finally:
                    release.set()
                    task.join(2)
                self.assertFalse(task.is_alive())
                self.assertEqual(replies, [True, False])
                policy.assert_not_called()
                native.assert_not_called()

    def test_peer_liveness_real_socket(self):
        client, server = socket.socketpair()
        with client, server:
            server.settimeout(3)
            self.assertTrue(helper.peer_waiting(server))
            client.sendall(b"x")
            self.assertFalse(helper.peer_waiting(server))
            self.assertEqual(server.recv(1), b"x")
            client.close()
            self.assertFalse(helper.peer_waiting(server))

    def test_native_success_and_indeterminate_failure(self):
        for error, reply in ((None, b"OK\n"),
                             (subprocess.TimeoutExpired("busctl", 0.75), b"UNKNOWN\n"),
                             (subprocess.CalledProcessError(1, "busctl"), b"UNKNOWN\n"),
                             (helper.SuspendNotSubmitted(), b"REFUSED\n")):
            with self.subTest(error=error):
                conn = mock.Mock()
                native = mock.Mock(side_effect=error)
                result = helper.handle_suspend(conn, self.frame(),
                    policy=lambda _: True, native=native, liveness=lambda _: True)
                self.assertEqual(result, error is None)
                native.assert_called_once_with(self.now + 3_000_000_000)
                conn.sendall.assert_called_once_with(reply)

    def test_native_fixed_call_no_fallback(self):
        with mock.patch.object(helper.shutil, "which", return_value="/usr/bin/busctl"), \
             mock.patch.object(helper.subprocess, "run",
                               side_effect=subprocess.CalledProcessError(1, "busctl")) as run:
            with self.assertRaises(subprocess.CalledProcessError):
                helper.native_suspend(self.now + 3_000_000_000)
            run.assert_called_once_with(
                ["/usr/bin/busctl", *helper.BUS_OPTIONS, "call", *helper.LOGIN_MANAGER,
                 "SuspendWithFlags", "t", "1"],
                check=True, timeout=0.75, stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, close_fds=True,
                cwd="/", env=helper.SYSTEM_PROBE_ENV)

    def test_native_client_resolution_must_not_consume_dispatch_deadline(self):
        def slow_resolution(*_args, **_kwargs):
            self.now += 3_000_000_000
            return "/usr/bin/busctl"
        deadline = self.now + 3_000_000_000
        with mock.patch.object(helper.shutil, "which", side_effect=slow_resolution), \
             mock.patch.object(helper.subprocess, "run") as native:
            with self.assertRaises(helper.SuspendNotSubmitted):
                helper.native_suspend(deadline)
            native.assert_not_called()
        with mock.patch.object(helper.shutil, "which", return_value=None), \
             mock.patch.object(helper.subprocess, "run") as native:
            with self.assertRaises(helper.SuspendNotSubmitted):
                helper.native_suspend(self.now + 3_000_000_000)
            native.assert_not_called()

    def test_fragmented_suspend_frame_is_read_within_single_budget(self):
        client, server = socket.socketpair()
        with client, server:
            frame = self.frame()
            first = threading.Event()
            def writer():
                client.sendall(frame[:7])
                first.set()
                client.sendall(frame[7:])
            thread = threading.Thread(target=writer, daemon=True)
            thread.start()
            self.assertTrue(first.wait(2))
            self.assertEqual(helper.read_request(server), frame)
            thread.join(2)
            self.assertFalse(thread.is_alive())

    def test_peer_credentials_precede_new_suspend_dispatch(self):
        from test_power_helper import FakeConnection
        conn = FakeConnection(2002, self.frame(), [])
        with mock.patch.object(helper, "handle_suspend") as dispatch:
            self.assertFalse(helper.handle_connection(conn, 1001, "/unused"))
            dispatch.assert_not_called()
        self.assertEqual(conn.events[-1], ("send", b"DENIED\n"))

    def test_blocking_property_policy(self):
        for inputs, expected in (
                (["255.4-1ubuntu", ""], "clear"),
                (["255", "idle:sleep"], "blocked"),
                (["259", "idle", "sleep"], "blocked"),
                (["259", "handle-suspend-key", ""], "clear"),
                (["259", "", None], "unknown"),
                (["259", None], "unknown"),
                (["259", "sleep:sleep"], "unknown"),
                (["259", "idle::sleep"], "unknown"),
                (["259", "not a token"], "unknown"),
                (["unknown"], "unknown"),
                (["247"], "unsupported"),
                (["248", ""], "clear")):
            with self.subTest(inputs=inputs), mock.patch.object(
                    helper, "_property", side_effect=inputs) as read:
                self.assertEqual(helper.blocking_sleep_state(mock.Mock()), expected)
                self.assertEqual(read.call_count, len(inputs))

    def test_property_parser_rejects_failed_and_malformed_bus_responses(self):
        for response, expected in (((0, b's "idle:sleep"'), "idle:sleep"),
                                   ((0, b's ""'), ""),
                                   ((1, b's ""'), None),
                                   ((0, b's "sleep" trailing'), None),
                                   ((0, b's "sleep\\n"'), None),
                                   (None, None)):
            with mock.patch.object(helper, "_system_probe", return_value=response):
                self.assertEqual(helper._property(helper.LOGIN_MANAGER,
                                                  "BlockInhibited", mock.Mock()), expected)

    def test_full_inhibitor_vocabulary_and_exact_output_limit(self):
        tokens = b"shutdown:sleep:idle:handle-power-key:handle-suspend-key:handle-hibernate-key:handle-lid-switch:handle-reboot-key"
        full = b's "' + tokens + b'"\n'
        self.assertLessEqual(len(full), 128)
        for raw, expected in ((full, tokens.decode("ascii")),
                              (full + b" " * (128 - len(full)), tokens.decode("ascii")),
                              (full + b" " * (129 - len(full)), None)):
            runner = mock.Mock(return_value=subprocess.CompletedProcess(
                [], 0, stdout=raw))
            with mock.patch.object(helper.shutil, "which", return_value="/usr/bin/busctl"):
                self.assertEqual(helper._property(helper.LOGIN_MANAGER,
                                                  "BlockInhibited", runner), expected)
        with mock.patch.object(helper, "_property",
                               side_effect=["259", tokens.decode("ascii")]):
            self.assertEqual(helper.blocking_sleep_state(mock.Mock()), "blocked")

    def test_fresh_independent_gate(self):
        for kernel, virt, logind, locks, expected in (
                ("supported", "none_detected", "yes", "clear", True),
                ("supported", "none_detected", "yes", "blocked", False),
                ("supported", "none_detected", "yes", "unknown", False),
                ("supported", "none_detected", "yes", "unsupported", False),
                ("supported", "none_detected", "inhibitor-blocked", "clear", False),
                ("supported", "none_detected", "challenge", "clear", False),
                ("supported", "detected", "yes", "clear", False),
                ("unsupported", "none_detected", "yes", "clear", False),
                ("unknown", "none_detected", "yes", "clear", False)):
            with self.subTest(kernel=kernel, virt=virt, logind=logind, locks=locks), \
                 mock.patch.object(helper, "probe_hardware", return_value={"suspend": kernel}), \
                 mock.patch.object(helper, "virtualization_observation", return_value=virt), \
                 mock.patch.object(helper, "logind_suspend_observation", return_value=logind), \
                 mock.patch.object(helper, "blocking_sleep_state", return_value=locks) as check:
                self.assertEqual(helper.fresh_suspend_allowed(self.now + 3_000_000_000), expected)
                if kernel != "supported" or virt != "none_detected" or logind != "yes":
                    check.assert_not_called()

    def test_probe_runner_preserves_remaining_budget(self):
        deadline = self.now + 2_000_000_000
        run = helper.bounded_probe_runner(deadline)
        with mock.patch.object(helper.subprocess, "run") as process:
            run(["fixed"], timeout=1.5)
            self.assertEqual(process.call_args.kwargs["timeout"], helper.SUSPEND_PROBE_CAP)
            self.now += 1_000_000_000
            run(["fixed"], timeout=1.5)
            self.assertAlmostEqual(process.call_args.kwargs["timeout"], 0.2)
            self.now += 300_000_000
            with self.assertRaises(subprocess.TimeoutExpired):
                run(["fixed"], timeout=1.5)
            self.assertEqual(process.call_count, 2)


class AgentCacheTests(unittest.TestCase):
    def test_background_result_and_expiry_info_has_no_probe(self):
        state = agent.AgentState("id", "01"*32, True, "/unused", None, None)
        with mock.patch.object(agent, "suspend_clock_ns", return_value=10) as clock, \
             mock.patch.object(agent, "probe_hardware", return_value={"suspend": "supported"}), \
             mock.patch.object(agent, "suspend_policy_observation",
                               return_value={"virtualization": "none_detected", "logind": "challenge"}), \
             mock.patch.object(agent, "query_suspend_eligibility", return_value="supported") as query:
            self.assertEqual(state.info()["power_actions"], ["reboot", "shutdown"])
            query.assert_not_called()
            state.suspend._sample()
            for _ in range(5):
                info = state.info()
                self.assertEqual(info["power_actions"], ["reboot", "shutdown", "suspend"])
                self.assertEqual(info["hardware"]["suspend"], "supported")
            query.assert_called_once_with("/unused")
            clock.return_value += state.suspend.TTL_NS
            info = state.info()
            self.assertEqual(info["power_actions"], ["reboot", "shutdown"])
            self.assertEqual(info["hardware"]["suspend"], "unknown")
            query.assert_called_once_with("/unused")

    def test_inconclusive_refresh_retains_original_lease_without_renewal(self):
        cache = agent.SuspendCapabilitySampler("/unused", True)
        with mock.patch.object(agent, "suspend_clock_ns", return_value=10) as clock, \
             mock.patch.object(agent, "probe_hardware", return_value={"suspend": "supported"}), \
             mock.patch.object(agent, "suspend_policy_observation",
                               return_value={"virtualization": "none_detected", "logind": "challenge"}), \
             mock.patch.object(agent, "query_suspend_eligibility", side_effect=["supported", "unknown", "unknown", "supported"]):
            cache._sample()
            original = cache._snapshot
            clock.return_value += 30_000_000_000
            cache._sample()
            self.assertEqual(cache._snapshot, original)
            self.assertTrue(cache.available())
            clock.return_value = original[1]
            cache._sample()
            self.assertEqual(cache._snapshot, original)
            self.assertFalse(cache.available())
            cache._sample()
            self.assertTrue(cache.available())
            self.assertGreater(cache._snapshot[1], original[1])

    def test_definite_negative_invalidates_lease_and_unknown_cannot_restore_it(self):
        for kernel, virtual, logind, root in (
                ("unsupported", "not_checked", "not_checked", None),
                ("supported", "detected", "yes", None),
                ("supported", "none_detected", "na", None),
                ("supported", "none_detected", "challenge", "unsupported")):
            with self.subTest(kernel=kernel, virtual=virtual, logind=logind, root=root), \
                 mock.patch.object(agent, "suspend_clock_ns", return_value=10), \
                 mock.patch.object(agent, "probe_hardware", return_value={"suspend": kernel}), \
                 mock.patch.object(agent, "suspend_policy_observation",
                                   return_value={"virtualization": virtual, "logind": logind}), \
                 mock.patch.object(agent, "query_suspend_eligibility", return_value=root):
                cache = agent.SuspendCapabilitySampler("/unused", True)
                cache._snapshot = agent.CapabilitySnapshot("supported", 100)
                cache._sample()
                self.assertEqual(cache._snapshot.expires, 0)
                self.assertFalse(cache.available())
                with mock.patch.object(agent, "probe_hardware", side_effect=OSError()):
                    cache._sample()
                self.assertFalse(cache.available())

    def test_unknown_local_sample_does_not_activate_root_or_extend_lease(self):
        cache = agent.SuspendCapabilitySampler("/unused", True)
        cache._snapshot = agent.CapabilitySnapshot("supported", 100)
        with mock.patch.object(agent, "suspend_clock_ns", return_value=10), \
             mock.patch.object(agent, "probe_hardware", return_value={"suspend": "unknown"}), \
             mock.patch.object(agent, "suspend_policy_observation",
                               return_value={"virtualization": "unknown", "logind": "unknown"}), \
             mock.patch.object(agent, "query_suspend_eligibility") as query:
            cache._sample()
            self.assertTrue(cache.available())
            self.assertEqual(cache._snapshot, agent.CapabilitySnapshot("supported", 100))
            query.assert_not_called()
            cache.enabled = False
            cache._sample()
            self.assertEqual(cache._snapshot, agent.CapabilitySnapshot())

    def test_worker_starts_without_waiting_for_probes_and_closes(self):
        cache = agent.SuspendCapabilitySampler("/unused", True)
        entered, release = threading.Event(), threading.Event()

        def slow_sample(*, first=False):
            entered.set()
            if not release.wait(2):
                raise AssertionError("test did not release background sampler")
        with mock.patch.object(cache, "_sample", side_effect=slow_sample) as sample:
            cache.start()
            try:
                self.assertTrue(entered.wait(2))
                self.assertFalse(cache.available())
                self.assertTrue(cache._worker.is_alive())
                sample.assert_called_once_with(first=True)
            finally:
                release.set()
                cache.close()
            self.assertFalse(cache._worker.is_alive())

    def test_monitoring_pi_vm_and_failed_evidence_never_query_root(self):
        for enabled, kernel, virtual, logind in (
                (False, "supported", "none_detected", "yes"),
                (True, "unsupported", "not_checked", "not_checked"),
                (True, "supported", "detected", "yes"),
                (True, "unknown", "none_detected", "yes"),
                (True, "supported", "none_detected", "na")):
            with self.subTest(enabled=enabled, kernel=kernel, virtual=virtual), \
                 mock.patch.object(agent, "probe_hardware", return_value={"suspend": kernel}), \
                 mock.patch.object(agent, "suspend_policy_observation",
                                   return_value={"virtualization": virtual, "logind": logind}), \
                 mock.patch.object(agent, "query_suspend_eligibility") as query:
                cache = agent.SuspendCapabilitySampler("/unused", enabled)
                cache._sample()
                self.assertFalse(cache.available())
                query.assert_not_called()

    def test_status_parser_preserves_temporary_inhibitors_and_rejects_legacy(self):
        status = {"kernel": "supported", "virtualization": "none_detected",
                  "eligibility": "supported", "logind": "yes",
                  "inhibitor_observation": "clear"}
        for value, expected in ((status, "supported"),
                                ({**status, "logind": "inhibitor-blocked",
                                  "inhibitor_observation": "blocked"}, "supported"),
                                ({**status, "eligibility": "unknown"}, "unknown"),
                                ({**status, "virtualization": "detected"}, "ineligible"),
                                ({**status, "eligibility": "unsupported",
                                  "inhibitor_observation": "not_checked"}, "unsupported"),
                                ({**status, "kernel": "unsupported"}, "unsupported"),
                                ({**status, "logind": "na"}, "unsupported"),
                                ({**status, "inhibitor_observation": "unknown"}, "unknown"),
                                ({**status, "dispatch": "candidate"}, "unknown"),
                                ({**status, "logind": "invalid"}, "unknown"),
                                ({**status, "eligibility": "unsupported",
                                  "logind": "invalid"}, "unknown")):
            with mock.patch.object(agent, "_bounded_helper_exchange",
                                   return_value=json.dumps(value).encode()+b"\n"):
                self.assertEqual(agent.query_suspend_eligibility("/unused"), expected)

    def test_transport_distinguishes_prewrite_from_ambiguous_failures(self):
        for method, error in (("connect", agent.SuspendHelperUnavailable),
                              ("sendall", agent.SuspendOutcomeUnknown),
                              ("recv", agent.SuspendOutcomeUnknown)):
            with self.subTest(method=method), mock.patch.object(agent.socket, "socket") as factory:
                conn = factory.return_value.__enter__.return_value
                getattr(conn, method).side_effect = OSError("private detail")
                with self.assertRaises(error):
                    agent.request_suspend("/unused")
                if method == "connect":
                    conn.sendall.assert_not_called()

    def test_explicit_refusal_and_unknown_native_outcomes(self):
        for reply, error in ((b"REFUSED\n", agent.SuspendRefused),
                             (b"UNKNOWN\n", agent.SuspendOutcomeUnknown),
                             (b"DENIED\n", agent.SuspendHelperUnavailable),
                             (b"", agent.SuspendOutcomeUnknown)):
            with mock.patch.object(agent, "_bounded_helper_exchange", return_value=reply):
                with self.assertRaises(error):
                    agent.request_suspend("/unused")


if __name__ == "__main__":
    unittest.main()
