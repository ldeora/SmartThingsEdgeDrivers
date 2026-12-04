"""D2a observations only; never execute real power operations."""
from pathlib import Path
import tempfile
import subprocess
import sys
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "agent"))
import linux_host_agent as agent


def completed(code, output):
    return subprocess.CompletedProcess([], code, stdout=output)


class SystemSuspendProbeTests(unittest.TestCase):
    def setUp(self):
        self.resolve = mock.Mock(side_effect=lambda name, **_: "/usr/bin/" + name)

    def test_fixed_read_only_commands_and_isolated_environment(self):
        runner = mock.Mock(side_effect=[completed(1, b"none\n"),
                                        completed(0, b's "yes"\n')])
        self.assertEqual(agent.suspend_policy_observation(
            "supported", runner=runner, resolver=self.resolve),
            {"virtualization": "none_detected", "logind": "yes",
             "assessment": "root_check_required"})
        options = dict(stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                       stderr=subprocess.DEVNULL, timeout=1.5, check=False,
                       close_fds=True, cwd="/", env={
                           "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"})
        self.assertEqual(runner.call_args_list, [
            mock.call(["/usr/bin/systemd-detect-virt"], **options),
            mock.call(["/usr/bin/busctl", "--system", "--auto-start=no",
                       "--allow-interactive-authorization=no", "--timeout=1s",
                       "--no-pager", "call", "org.freedesktop.login1",
                       "/org/freedesktop/login1",
                       "org.freedesktop.login1.Manager", "CanSuspend"], **options)])
        self.assertEqual(self.resolve.call_args_list, [
            mock.call("systemd-detect-virt", path=agent.SYSTEM_PROBE_PATH),
            mock.call("busctl", path=agent.SYSTEM_PROBE_PATH)])

    def test_unsupported_kernel_skips_queries(self):
        runner = mock.Mock()
        self.assertEqual(agent.suspend_policy_observation(
            "unsupported", runner=runner, resolver=self.resolve),
            {"virtualization": "not_checked", "logind": "not_checked",
             "assessment": "unavailable"})
        runner.assert_not_called()
        self.resolve.assert_not_called()

    def test_virtualization_and_caller_sensitive_logind_matrix(self):
        for kernel, virt, reply, expected in (
                ("supported", (0, b"kvm\n"), "yes", "unknown"),
                ("supported", (0, b"docker\n"), "yes", "unknown"),
                ("supported", (1, b"none\n"), "yes", "root_check_required"),
                ("supported", (1, b"none\n"), "no", "root_check_required"),
                ("supported", (1, b"none\n"), "challenge", "root_check_required"),
                ("supported", (1, b"none\n"), "na", "unavailable"),
                ("supported", (1, b"none\n"), "inhibited", "unavailable"),
                ("supported", (1, b"none\n"), "inhibitor-blocked", "unavailable"),
                ("supported", (1, b"none\n"), "challenge-inhibitor-blocked", "unavailable"),
                ("supported", (1, b"none\n"), "future-result", "unknown"),
                ("supported", (1, b""), "yes", "unknown"),
                ("unknown", (1, b"none\n"), "yes", "unknown")):
            with self.subTest(kernel=kernel, virt=virt, reply=reply):
                runner = mock.Mock(side_effect=[
                    completed(*virt), completed(0, ('s "' + reply + '"\n').encode())])
                result = agent.suspend_policy_observation(
                    kernel, runner=runner, resolver=self.resolve)
                self.assertEqual(result["assessment"], expected)

    def test_malformed_and_failed_virtualization(self):
        for result in (completed(0, b"none"), completed(1, b"kvm"),
                       completed(2, b"none"), completed(0, b"bad value"),
                       completed(0, b"x" * 129), completed(0, b"\xff"),
                       completed(0, None)):
            with self.subTest(result=result):
                self.assertEqual(agent.virtualization_observation(
                    runner=mock.Mock(return_value=result), resolver=self.resolve), "unknown")

    def test_malformed_and_failed_busctl(self):
        for result in (completed(1, b's "yes"'), completed(0, b"yes"),
                       completed(0, b's "yes" extra'), completed(0, b"s " + b"x" * 129),
                       completed(0, b's "yes"\ns "no"')):
            with self.subTest(result=result):
                self.assertEqual(agent.logind_suspend_observation(
                    runner=mock.Mock(return_value=result), resolver=self.resolve), "unknown")

    def test_unexpected_policy_probe_failure_does_not_prevent_monitoring(self):
        with (
            tempfile.TemporaryDirectory() as directory,
            mock.patch.object(agent, "hardware_probe_summary",
                              return_value={"suspend": "supported"}),
            mock.patch.object(agent, "suspend_policy_observation",
                              side_effect=TypeError("private policy detail")),
            mock.patch.object(agent, "BoundedHTTPServer") as server,
            mock.patch.object(agent, "AgentState") as state,
            mock.patch("builtins.print") as output,
        ):
            self.assertEqual(agent.main(["--state-dir", directory]), 0)
            state.return_value.metrics.start.assert_called_once_with()
            server.return_value.serve_forever.assert_called_once_with(poll_interval=0.5)
            state.return_value.metrics.close.assert_called_once_with()
            server.return_value.server_close.assert_called_once_with()
            output.assert_any_call("Computer Host hardware probe failed", flush=True)
            self.assertNotIn("private policy detail", repr(output.call_args_list))

    def test_unavailable_timeout_and_relative_executable(self):
        for error in (FileNotFoundError(), PermissionError(),
                      subprocess.TimeoutExpired("probe", 1.5), ValueError()):
            with self.subTest(error=error):
                result = agent.suspend_policy_observation(
                    "supported", runner=mock.Mock(side_effect=error),
                    resolver=self.resolve)
                self.assertEqual(result, {"virtualization": "unknown",
                                          "logind": "unknown", "assessment": "unknown"})
        for executable in (None, "busctl"):
            runner = mock.Mock()
            self.assertEqual(agent.logind_suspend_observation(
                runner=runner, resolver=mock.Mock(return_value=executable)), "unknown")
            runner.assert_not_called()


if __name__ == "__main__":
    unittest.main()
