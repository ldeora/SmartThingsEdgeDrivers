import hashlib
import hmac
import json
import os
from pathlib import Path
import sys
import tempfile
import threading
import unittest
from http.server import ThreadingHTTPServer
from unittest import mock
from urllib.error import HTTPError
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "agent"))
import linux_host_agent as agent
import power_helper as helper


class StateTests(unittest.TestCase):
    def test_persistent_identity_and_private_secret(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d)
            id1 = agent.installation_id(p / "installation-id")
            id2 = agent.installation_id(p / "installation-id")
            self.assertEqual(id1, id2)
            token = agent.control_secret(p / "control-token")
            self.assertEqual(len(token), 64)
            self.assertEqual(token, agent.control_secret(p / "control-token"))
            self.assertEqual((p / "control-token").stat().st_mode & 0o777, 0o600)
            self.assertNotEqual(id1, token)

    def test_atomic_state_creation_and_corrupt_identity(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "installation-id"
            # A simulated interruption before atomic publish cannot leave
            # an empty final identity file or rotate an existing identity.
            with mock.patch.object(agent.os, "link", side_effect=OSError("simulated power loss")):
                with self.assertRaises(OSError):
                    agent.installation_id(p)
            self.assertFalse(p.exists())
            self.assertFalse(list(Path(d).glob(".installation-id.*.tmp")))
            original = agent.installation_id(p)
            self.assertEqual(original, agent.installation_id(p))
            p.write_text("")
            p.chmod(0o600)
            with self.assertRaises(RuntimeError):
                agent.installation_id(p)
            self.assertEqual(p.read_text(), "")

    def test_rejects_world_readable_secret(self):
        with tempfile.TemporaryDirectory() as d:
            token = Path(d) / "control-token"
            token.write_text("a" * 64)
            token.chmod(0o644)
            with self.assertRaises(RuntimeError):
                agent.control_secret(token)

    def test_power_opt_in_environment_and_legacy_flag(self):
        for value, flag, expected in (
                (None, False, False), ('0', False, False), ('true', False, False),
                ('1', False, True), ('0', True, True), (None, True, True)):
            with self.subTest(value=value, flag=flag), tempfile.TemporaryDirectory() as d:
                with mock.patch.dict(os.environ, {}, clear=True), \
                        mock.patch.object(agent, 'BoundedHTTPServer') as server, \
                        mock.patch.object(agent, 'make_handler') as handler, \
                        mock.patch.object(agent, 'probe_hardware', return_value={'suspend': 'unknown'}), \
                        mock.patch.object(agent, 'suspend_policy_observation', return_value={}), \
                        mock.patch('builtins.print'):
                    if value is not None:
                        os.environ['LINUX_HOST_ENABLE_POWER'] = value
                    args = ['--state-dir', d]
                    if flag:
                        args.append('--enable-power-control')
                    self.assertEqual(agent.main(args), 0)
                    self.assertIs(handler.call_args.args[0].enable_power, expected)
                    server.return_value.server_close.assert_called_once()

    def test_cpu_guest_time_not_counted_twice(self):
        self.assertEqual(agent.parse_cpu_stat("cpu 100 20 30 40 5 6 7 8 25 10"), (216, 45))
        for bad in (" ", "cpu -1 2 3 4", "cpu 1 2 x 4", "cpu 1 2 3"):
            with self.subTest(bad=bad):
                self.assertIsNone(agent.parse_cpu_stat(bad))

    def test_metrics_parsing(self):
        self.assertEqual(agent.parse_cpu_stat("cpu 10 1 2 20 3 0 0 0 0 0\n"), (36, 23))
        self.assertEqual(agent.memory_metrics("MemTotal: 1000 kB\nMemAvailable: 200 kB\n"), (1024000, 80.0))
        self.assertEqual(agent.memory_details("MemTotal: 1000 kB\nMemAvailable: 200 kB\n"),
                         (1024000, 80.0, 819200, 204800))
        self.assertEqual(agent.memory_details("MemTotal: 1000 kB\nMemFree: 10 kB\nMemAvailable: 800 kB\n"),
                         (1024000, 20.0, 204800, 819200))
        self.assertEqual(agent.memory_details("MemTotal: 1000 kB\nMemAvailable: 1100 kB\n"),
                         (None, None, None, None))
        self.assertEqual(agent.memory_details("MemTotal: 1000 kB\n"), (None, None, None, None))
        self.assertIsNone(agent.parse_cpu_stat("bad"))
        self.assertEqual(agent.network_details(None)["wol_mac"], None)
        sample = agent.MetricsSampler(None).sample()
        self.assertIn("load_1m", sample)
        self.assertIn("memory_usage_percent", sample)
        self.assertIn("uptime_seconds", sample)

    def test_root_filesystem_capacity_and_missing_volume(self):
        fake = mock.Mock(f_blocks=1024, f_frsize=4096, f_bavail=256)
        with mock.patch.object(agent.os, "statvfs", return_value=fake):
            self.assertEqual(agent.disk_metrics("/"), (75.0, 4194304))
            self.assertEqual(agent.disk_used_percent("/"), 75.0)
            sample = agent.MetricsSampler(None).sample()
            self.assertEqual(sample["disk_root_usage_percent"], 75.0)
            self.assertEqual(sample["disk_root_total_bytes"], 4194304)
        with mock.patch.object(agent.os, "statvfs", side_effect=OSError):
            self.assertEqual(agent.disk_metrics("/"), (None, None))
        with mock.patch.object(agent.os, "statvfs", return_value=mock.Mock(f_blocks=0, f_frsize=4096, f_bavail=0)):
            self.assertEqual(agent.disk_metrics("/"), (None, None))

    def test_exact_filesystem_used_available_and_reserved_blocks(self):
        # Existing 50% is total minus available; used blocks are only 40%.
        fake = mock.Mock(f_blocks=1000, f_bfree=600, f_bavail=500, f_frsize=1024)
        with mock.patch.object(agent.os, "statvfs", return_value=fake):
            self.assertEqual(agent.disk_details("/"), (50.0, 1024000, 409600, 512000))
            self.assertEqual(agent.disk_metrics("/"), (50.0, 1024000))
            sample = agent.MetricsSampler(None).sample()
            self.assertEqual(sample["disk_root_used_bytes"], 409600)
            self.assertEqual(sample["disk_root_available_bytes"], 512000)
            self.assertEqual(sample["disk_root_usage_percent"], 50.0)
        with mock.patch.object(agent.os, "statvfs", return_value=mock.Mock(
                f_blocks=1000, f_bfree=0, f_bavail=0, f_frsize=1024)):
            self.assertEqual(agent.disk_details("/"), (100.0, 1024000, 1024000, 0))
        with mock.patch.object(agent.os, "statvfs", return_value=mock.Mock(
                f_blocks=1000, f_bfree=1100, f_bavail=500, f_frsize=1024)):
            self.assertEqual(agent.disk_details("/"), (50.0, 1024000, None, 512000))
        with mock.patch.object(agent.os, "statvfs", side_effect=OSError):
            self.assertEqual(agent.disk_details("/"), (None, None, None, None))

    def test_memory_sample_has_real_used_and_available_bytes(self):
        original = agent.read_first
        def sample_meminfo(path):
            if path == "/proc/meminfo":
                return "MemTotal: 1024 kB\nMemFree: 12 kB\nMemAvailable: 768 kB\n"
            return original(path)
        with mock.patch.object(agent, "read_first", side_effect=sample_meminfo):
            metrics = agent.MetricsSampler(None).sample()
            self.assertEqual(metrics["memory_total_bytes"], 1048576)
            self.assertEqual(metrics["memory_used_bytes"], 262144)
            self.assertEqual(metrics["memory_available_bytes"], 786432)
            self.assertEqual(metrics["memory_usage_percent"], 25.0)

    def test_route_can_appear_after_service_start(self):
        """Agent must not permanently cache a missing default route."""
        state = agent.AgentState("22222222-2222-4222-8222-222222222222",
                                 "01" * 32, False, "", None, None)
        state.suspend._snapshot = agent.CapabilitySnapshot(
            hardware=agent.HardwareObservation(pi="absent"))
        good = {"wol_interface": "enp3s0", "wol_mac": "02:42:ac:11:00:05",
                "wol_broadcast": "192.168.50.255"}
        missing = {"wol_interface": None, "wol_mac": None, "wol_broadcast": None}
        with mock.patch.object(agent, "default_interface", side_effect=[None, "enp3s0"]), \
             mock.patch.object(agent, "network_details", side_effect=lambda iface: good if iface else missing):
            self.assertIsNone(state.info()["wol_mac"])
            recovered = state.info()
            self.assertEqual(recovered["wol_mac"], good["wol_mac"])
            self.assertEqual(recovered["wol_broadcast"], "192.168.50.255")

    def test_explicit_wol_interface_overrides_autodetection(self):
        state = agent.AgentState("22222222-2222-4222-8222-222222222222",
                                 "01" * 32, True, "", "enp3s0", None)
        state.suspend._snapshot = agent.CapabilitySnapshot(
            hardware=agent.HardwareObservation(pi="absent"))
        with mock.patch.object(agent, "default_interface", side_effect=AssertionError("should not autodetect")), \
             mock.patch.object(agent, "network_details", return_value={
                 "wol_interface": "enp3s0", "wol_mac": "02:42:ac:11:00:05",
                 "wol_broadcast": "192.168.50.255"}) as details:
            self.assertEqual(state.info()["wol_interface"], "enp3s0")
            details.assert_called_once_with("enp3s0")

    def test_default_route_prefers_physical_interface_and_lowest_metric(self):
        routes = ("Iface Destination Gateway Flags RefCnt Use Metric Mask MTU Window IRTT\n"
                  "tailscale0 00000000 00000000 0001 0 0 0 00000000 0 0 0\n"
                  "enp3s0 00000000 0132A8C0 0003 0 0 100 00000000 0 0 0\n")
        with mock.patch.object(agent, "read_first", return_value=routes), \
             mock.patch.object(Path, "exists", autospec=True,
                               side_effect=lambda p: str(p) == "/sys/class/net/enp3s0/device"), \
             mock.patch.object(agent, "network_details", return_value={
                 "wol_mac": "02:42:ac:11:00:05", "wol_broadcast": "192.168.50.255",
                 "wol_interface": "enp3s0"}):
            self.assertEqual(agent.default_interface(), "enp3s0")

    def test_isolated_physical_lan_fallback_without_default_route(self):
        with mock.patch.object(agent, "read_first", return_value="Iface Destination Gateway Flags RefCnt Use Metric Mask MTU Window IRTT\n"), \
             mock.patch.object(Path, "iterdir", autospec=True, return_value=[Path("/sys/class/net/enp3s0")]), \
             mock.patch.object(Path, "exists", autospec=True, return_value=True), \
             mock.patch.object(agent, "network_details", return_value={
                 "wol_mac": "02:42:ac:11:00:05", "wol_broadcast": "192.168.50.255",
                 "wol_interface": "enp3s0"}):
            self.assertEqual(agent.default_interface(), "enp3s0")

    def test_hmac_vector(self):
        key = bytes.fromhex("01" * 32)
        message = b"POST\n/v2/power/reboot\n" + b"a" * 48 + b"\n"
        expected = hmac.new(key, message, hashlib.sha256).hexdigest()
        self.assertEqual(agent.signature(key.hex(), "/v2/power/reboot", "a" * 48), expected)

    def test_nonce_consumed_only_once(self):
        nonce = agent.Nonces()
        challenge = nonce.issue()
        self.assertTrue(nonce.consume(challenge))
        self.assertFalse(nonce.consume(challenge))

    def test_power_helper_actions(self):
        self.assertIsNone(helper.authorize_and_parse(22, 22, b"suspend\n"))
        self.assertIsNone(helper.authorize_and_parse(22, 22, b"/bin/sh\n"))
        self.assertIsNone(helper.authorize_and_parse(33, 22, b"reboot\n"))
        self.assertIsNone(helper.authorize_and_parse(22, 22, b"shutdown;rm -rf /\n"))


class CpuWindowTests(unittest.TestCase):
    def setUp(self):
        self.now = 0.0
        self.window = agent.CpuWindow(clock=lambda: self.now)

    def record(self, stamp, total, idle):
        self.now = stamp
        self.window.record((total, idle))
        return self.window.read()

    def fill(self, start=0):
        for i in range(6):
            value = self.record(start + 2 * i, 1000 + 100 * i, 500 + 50 * i)
            self.assertEqual(value, 50.0 if i == 5 else None)

    def test_full_window_and_rolling_boundary(self):
        # 0..10: 80% busy; 10..12: idle. At 12 the oldest
        # two-second interval has rolled out: 64% busy.
        for i in range(6):
            self.assertEqual(self.record(2 * i, 1000 + 100 * i, 100 + 20 * i),
                             80.0 if i == 5 else None)
        self.assertEqual(self.record(12, 1600, 300), 64.0)
        # 13: window begins at t=3, halfway through [2,4].
        # t=3..10 contributes 350 total/70 idle; t=10..13
        # contributes 150 total/150 idle: 56% busy.
        self.assertEqual(self.record(13, 1650, 350), 56.0)

    def test_impossible_idle_delta_resets_complete_window(self):
        for i in range(6):
            self.assertEqual(self.record(2 * i, 1000 + 100 * i, 100 + 20 * i),
                             80.0 if i == 5 else None)
        # Both absolute counters look plausible, but idle advanced by
        # 200 while total advanced by only 100. Reject the old window.
        self.assertIsNone(self.record(12, 1600, 400))
        self.assertIsNone(self.window.read())
        # A fresh baseline needs another complete ten-second window.
        for i in range(1, 6):
            self.assertEqual(self.record(12 + 2 * i, 1600 + 100 * i, 400 + 50 * i),
                             50.0 if i == 5 else None)

    def test_counter_weighted_not_mean_of_percentages(self):
        self.record(0, 1000, 100)
        self.record(2, 1100, 100)
        self.record(4, 1300, 300)
        self.record(6, 1500, 500)
        self.record(8, 1700, 700)
        self.assertEqual(self.record(10, 1900, 900), 11.1)

    def test_stale_gap_and_invalid_reset(self):
        self.fill()
        self.now = 14
        self.assertEqual(self.window.read(), 50.0)
        self.now = 14.001
        self.assertIsNone(self.window.read())
        self.assertIsNone(self.record(15, 1800, 900))
        for i in range(1, 6):
            self.assertEqual(self.record(15 + 2 * i, 1800 + 100 * i, 900 + 50 * i),
                             50.0 if i == 5 else None)
        self.now = 27
        self.window.record(None)
        self.assertIsNone(self.window.read())
        self.fill(28)
        # Decreasing total, impossible idle delta, no progress, reversed
        # clock and negative counters all discard the prior window.
        self.assertIsNone(self.record(40, 100, 50))
        self.assertIsNone(self.record(42, 110, 75))
        self.assertIsNone(self.record(44, 110, 75))
        self.assertIsNone(self.record(43, 210, 125))
        self.assertIsNone(self.record(45, 10, -1))
        self.assertEqual(self.window.samples, [])

    def test_zero_and_full_utilization_are_real_measurements(self):
        for idle_increment, expected in ((100, 0.0), (0, 100.0)):
            self.window = agent.CpuWindow(clock=lambda: self.now)
            for i in range(6):
                value = self.record(i * 2, 1000 + 100 * i, 100 + idle_increment * i)
            self.assertEqual(value, expected)

    def test_metric_reads_never_collect_or_advance_cpu(self):
        self.fill()
        sampler = agent.MetricsSampler(None, cpu=self.window)
        original = agent.read_first

        def no_cpu_read(path):
            self.assertNotEqual(path, "/proc/stat")
            return original(path)

        with mock.patch.object(agent, "read_first", side_effect=no_cpu_read):
            before = list(self.window.samples)
            for _ in range(4):
                self.assertEqual(sampler.sample()["cpu_usage_percent"], 50.0)
            self.assertEqual(self.window.samples, before)
            self.now = 15
            self.assertIsNone(sampler.sample()["cpu_usage_percent"])
            self.assertEqual(self.window.samples, before)

    def test_background_collector_starts_and_stops_without_requests(self):
        sampler = agent.MetricsSampler(None)
        collected = threading.Event()
        with mock.patch.object(agent, "read_first", return_value="cpu 1 2 3 4"), \
                mock.patch.object(sampler.cpu, "record", side_effect=lambda _: collected.set()) as record:
            sampler.start()
            try:
                self.assertTrue(collected.wait(3))
                record.assert_called_once_with((10, 4))
            finally:
                sampler.close()
            self.assertFalse(sampler._worker.is_alive())


class HTTPTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.state = agent.AgentState("22222222-2222-4222-8222-222222222222", "01" * 32,
                                     True, "/nonexistent/helper.sock", None, None)
        cls.httpd = ThreadingHTTPServer(("127.0.0.1", 0), agent.make_handler(cls.state))
        cls.thread = threading.Thread(target=cls.httpd.serve_forever, daemon=True)
        cls.thread.start()
        cls.url = f"http://127.0.0.1:{cls.httpd.server_port}"

    @classmethod
    def tearDownClass(cls):
        cls.httpd.shutdown()
        cls.httpd.server_close()
        cls.thread.join(timeout=3)

    def http(self, path, method="GET", headers=None):
        req = Request(self.url + path, headers=headers or {}, method=method)
        try:
            with urlopen(req, timeout=3) as response:
                return response.status, json.load(response)
        except HTTPError as err:
            return err.code, json.loads(err.read())

    def test_info_health_metrics(self):
        info_code, info = self.http("/v2/info")
        self.assertEqual(info_code, 200)
        self.assertIn("metrics", info["features"])
        self.assertEqual(info["protocol"], "computer-host-agent")
        for path in ("/v2/health", "/v2/metrics"):
            code, data = self.http(path)
            self.assertEqual(code, 200)
            self.assertEqual(data["id"], info["id"])

    def test_http_metrics_cpu_cache_and_null(self):
        now = [0.0]
        window = agent.CpuWindow(clock=lambda: now[0])
        original = self.state.metrics.cpu
        self.state.metrics.cpu = window
        try:
            code, data = self.http("/v2/metrics")
            self.assertEqual(code, 200)
            self.assertIsNone(data["cpu_usage_percent"])
            for i in range(6):
                now[0] = 2 * i
                window.record((1000 + 100 * i, 100 + 20 * i))
            original_read = agent.read_first

            def no_cpu_read(path):
                self.assertNotEqual(path, "/proc/stat")
                return original_read(path)

            with mock.patch.object(agent, "read_first", side_effect=no_cpu_read):
                for _ in range(4):
                    code, data = self.http("/v2/metrics")
                    self.assertEqual(code, 200)
                    self.assertEqual(data["cpu_usage_percent"], 80.0)
                now[0] = 15
                code, data = self.http("/v2/metrics")
                self.assertEqual(code, 200)
                self.assertIsNone(data["cpu_usage_percent"])
        finally:
            self.state.metrics.cpu = original

    def test_authenticated_post_and_replay_rejection(self):
        challenge_status, challenge = self.http("/v2/challenge")
        self.assertEqual(challenge_status, 200)
        contract = json.loads((ROOT / "shared/contract-v2.json").read_text())
        expected = {"protocol": contract["name"], "api_version": contract["api_version"],
                    "platform": "linux", "id": self.state.identifier}
        for field in contract["protocol_envelope_required"]:
            self.assertEqual(challenge[field], expected[field])
        self.assertEqual(challenge["expires_in"], 30)
        nonce = challenge["nonce"]
        signature = agent.signature(self.state.secret, "/v2/power/reboot", nonce)
        headers = {"X-ComputerHost-Nonce": nonce, "X-ComputerHost-Signature": signature}
        with mock.patch.object(agent, "request_power") as rp:
            status, body = self.http("/v2/power/reboot", "POST", headers)
            self.assertEqual(status, 202)
            self.assertEqual(body["action"], "reboot")
            self.assertIs(body["accepted"], True)
            for field in contract["protocol_envelope_required"]:
                self.assertEqual(body[field], expected[field])
            rp.assert_called_once_with(self.state.helper_socket, "reboot")
        status, body = self.http("/v2/power/reboot", "POST", headers)
        self.assertEqual(status, 401)

    def test_helper_execution_error_returns_service_unavailable(self):
        _, challenge = self.http("/v2/challenge")
        nonce = challenge["nonce"]
        headers = {"X-ComputerHost-Nonce": nonce,
                   "X-ComputerHost-Signature": agent.signature(
                       self.state.secret, "/v2/power/shutdown", nonce)}
        with mock.patch.object(agent, "request_power", side_effect=RuntimeError("helper rejected")):
            status, body = self.http("/v2/power/shutdown", "POST", headers)
        self.assertEqual(status, 503)
        self.assertEqual(body["error"], "power helper unavailable")

    def test_wrong_signature_rejected(self):
        _, challenge = self.http("/v2/challenge")
        headers = {"X-ComputerHost-Nonce": challenge["nonce"], "X-ComputerHost-Signature": "0" * 64}
        self.assertEqual(self.http("/v2/power/shutdown", "POST", headers)[0], 401)

    def test_wrong_action_rejected(self):
        self.assertEqual(self.http("/v2/power/run", "POST")[0], 404)

    def test_missing_helper_refused(self):
        _, challenge = self.http("/v2/challenge")
        nonce = challenge["nonce"]
        headers = {"X-ComputerHost-Nonce": nonce,
                   "X-ComputerHost-Signature": agent.signature(self.state.secret, "/v2/power/suspend", nonce)}
        with mock.patch.object(self.state.suspend, "available", return_value=True):
            self.assertEqual(self.http("/v2/power/suspend", "POST", headers)[0], 503)

    def test_suspend_authentication_precedes_cache_gate_and_consumes_nonce(self):
        path = "/v2/power/suspend"
        _, challenge = self.http("/v2/challenge")
        nonce = challenge["nonce"]
        headers = {"X-ComputerHost-Nonce": nonce,
                   "X-ComputerHost-Signature": agent.signature(self.state.secret, path, nonce)}
        with mock.patch.object(self.state.suspend, "available", return_value=False) as cache, \
             mock.patch.object(agent, "request_power") as request:
            self.assertEqual(self.http(path, "POST", {**headers,
                             "X-ComputerHost-Signature": "0"*64})[0], 401)
            cache.assert_not_called()
            self.assertEqual(self.http(path, "POST", headers)[0], 409)
            cache.assert_called_once_with()
            request.assert_not_called()
            self.assertEqual(self.http(path, "POST", headers)[0], 401)

    def test_suspend_helper_refusal_and_unknown_outcome(self):
        path = "/v2/power/suspend"
        for error, status, message in (
                (agent.SuspendRefused(), 409, "suspend unavailable"),
                (agent.SuspendOutcomeUnknown(), 503, "suspend outcome unknown"),
                (agent.SuspendHelperUnavailable(), 503, "power helper unavailable")):
            _, challenge = self.http("/v2/challenge")
            nonce = challenge["nonce"]
            headers = {"X-ComputerHost-Nonce": nonce,
                       "X-ComputerHost-Signature": agent.signature(self.state.secret, path, nonce)}
            with mock.patch.object(self.state.suspend, "available", return_value=True), \
                 mock.patch.object(agent, "request_power", side_effect=error):
                self.assertEqual(self.http(path, "POST", headers), (status, {"error": message}))

    def test_disabled_control(self):
        disabled = agent.AgentState(self.state.identifier, self.state.secret, False, "", None, None)
        with ThreadingHTTPServer(("127.0.0.1", 0), agent.make_handler(disabled)) as server:
            worker = threading.Thread(target=server.serve_forever, daemon=True)
            worker.start()
            try:
                with self.assertRaises(HTTPError) as ctx:
                    urlopen(f"http://127.0.0.1:{server.server_port}/v2/challenge", timeout=3)
                self.assertEqual(ctx.exception.code, 403)
            finally:
                server.shutdown()
                worker.join(timeout=3)


class HelperSocketTests(unittest.TestCase):
    def test_agent_to_socket_action(self):
        import socket
        import threading
        with tempfile.TemporaryDirectory() as d:
            path=str(Path(d)/'power.sock')
            listener=socket.socket(socket.AF_UNIX,socket.SOCK_STREAM)
            listener.bind(path)
            listener.listen(1)
            collected=[]
            def responder():
                conn,_=listener.accept()
                with conn:
                    collected.append(conn.recv(64))
                    conn.sendall(b'OK\n')
            task=threading.Thread(target=responder)
            task.start()
            try:
                agent.request_power(path,'suspend')
                task.join(timeout=2)
                self.assertEqual(len(collected), 1)
                self.assertTrue(collected[0].startswith(agent.SUSPEND_REQUEST_PREFIX))
                self.assertTrue(collected[0].endswith(b"\n"))
                self.assertGreater(int(collected[0][len(agent.SUSPEND_REQUEST_PREFIX):-1]),
                                   agent.suspend_clock_ns())
            finally:
                listener.close()

    def test_agent_reads_fragmented_ok_reply(self):
        import socket
        import threading
        import time
        with tempfile.TemporaryDirectory() as d:
            path = str(Path(d) / "power.sock")
            listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            listener.bind(path)
            listener.listen(1)
            received = []
            def responder():
                conn, _ = listener.accept()
                with conn:
                    received.append(conn.recv(64))
                    conn.sendall(b"O")
                    time.sleep(0.02)
                    conn.sendall(b"K\n")
            task = threading.Thread(target=responder)
            task.start()
            try:
                agent.request_power(path, "shutdown")
                task.join(timeout=2)
                self.assertEqual(received, [b"shutdown\n"])
            finally:
                listener.close()

    def test_agent_rejects_helper_error_acknowledgement(self):
        import socket
        import threading
        with tempfile.TemporaryDirectory() as d:
            path = str(Path(d) / "power.sock")
            listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            listener.bind(path)
            listener.listen(1)
            def responder():
                conn, _ = listener.accept()
                with conn:
                    conn.recv(64)
                    conn.sendall(b"ERROR\n")
            task = threading.Thread(target=responder)
            task.start()
            try:
                with self.assertRaises(RuntimeError):
                    agent.request_power(path, "reboot")
                task.join(timeout=2)
            finally:
                listener.close()


if __name__ == "__main__":
    unittest.main()
