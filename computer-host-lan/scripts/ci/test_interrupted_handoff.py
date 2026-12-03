#!/usr/bin/env python3
"""CI-only deterministic interruption of the shipped protected launcher.

The shell entry point gates disposable native hosted VMs and mount isolation.
Use the exact assembled executable and the launcher literal embedded in it,
with a fixture-owned input pipe held open and empty. The root bootstrap reads
the request before acquiring installer locks or modifying managed state.
This tests lost post-exec handoffs, not a crash during an applied transaction.
"""
import ctypes
import errno
import hashlib
import json
import os
from pathlib import Path
import re
import select
import signal
import stat
import subprocess
import sys
import tempfile
import time
import urllib.request


ROOT = Path("/usr/libexec/computer-host-lan-handoff")
HELPER = Path("/usr/libexec/computer-host-lan")
STATE = Path("/var/lib/linux-host-agent")
AGENT = "linux-host-agent.service"
SOCKET = "linux-host-agent-power.socket"
ENV = {"PATH": "/usr/sbin:/usr/bin:/sbin:/bin", "HOME": "/root",
       "LANG": "C", "LC_ALL": "C", "TERM": "dumb"}
MANAGED = (
    Path("/opt/linux-host-agent"), STATE,
    Path("/var/lib/linux-host-agent-installer"),
    Path("/var/lib/computer-host-installer"),
    Path("/var/backups/linux-host-agent"), HELPER,
    Path(str(HELPER) + ".previous"), Path(str(HELPER) + ".next"),
    Path(str(HELPER) + ".failed"),
    Path("/etc/systemd/system/linux-host-agent.service"),
    Path("/etc/systemd/system/linux-host-agent-power.service"),
    Path("/etc/systemd/system/linux-host-agent-power.socket"),
    Path("/etc/systemd/system/linux-host-agent.service.d/enable-power.conf"),
    Path("/etc/systemd/system/linux-host-agent.service.d/90-wol-interface.conf"),
    Path("/etc/avahi/services/linux-host-agent.service"),
)


def digest(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def metadata(path):
    s = path.lstat()
    return (s.st_dev, s.st_ino, s.st_mode, s.st_uid, s.st_gid,
            s.st_nlink, s.st_size, s.st_mtime_ns, s.st_ctime_ns)


def tree_fingerprint(paths):
    """Fixed product-owned paths only; no credential bytes/hashes in logs."""
    h = hashlib.sha256()

    def visit(path):
        try:
            s = path.lstat()
        except FileNotFoundError:
            h.update(repr((str(path), "missing")).encode())
            return
        h.update(repr((str(path), metadata(path))).encode())
        if stat.S_ISDIR(s.st_mode):
            for entry in sorted(path.iterdir()):
                visit(entry)
        elif stat.S_ISREG(s.st_mode):
            h.update(digest(path).encode())
        elif stat.S_ISLNK(s.st_mode):
            h.update(os.readlink(path).encode())
        else:
            raise AssertionError("Unexpected fixed fixture path type")

    for path in paths:
        visit(path)
    return h.hexdigest()


def assert_reply(data, action, status):
    reply = json.loads(data)
    assert reply["schema_version"] == 1
    assert reply["operation"] == action and reply["status"] == status
    assert reply["secrets_included"] is False and not reply.get("error_code")
    if action == "status":
        assert reply["privileged_transaction_state"] == "none"
    if action == "recover":
        assert reply["recovery_status"] == "nothing_to_recover"
    print("PASS sanitized " + action + " reply", flush=True)


def cli(candidate, caller, action, status, *args):
    done = subprocess.run(
        ["/usr/bin/sudo", "-n", "-H", "-u", "#" + str(caller), "--",
         "/usr/bin/env", "TMPDIR=/tmp", str(candidate), "cli", action,
         *args, "--elevation", "sudo"],
        stdin=subprocess.DEVNULL, capture_output=True, timeout=90,
        check=False,
    )
    # Never print arbitrary privileged stderr or raw response.
    assert done.returncode == 0, f"{action}: exit {done.returncode}"
    assert_reply(done.stdout, action, status)


def runtime(version):
    for unit in (AGENT, SOCKET):
        for verb in ("is-active", "is-enabled"):
            subprocess.run(["systemctl", verb, "--quiet", unit], check=True)
    for _ in range(25):
        try:
            def get(endpoint):
                with urllib.request.urlopen(
                    "http://127.0.0.1:8765/v2/" + endpoint, timeout=2
                ) as response:
                    return json.load(response)
            info, health, metrics = (get(p) for p in ("info", "health", "metrics"))
            assert info["protocol"] == "computer-host-agent" and info["api_version"] == 2
            assert info["agent_version"] == version and info["platform"] == "linux"
            assert health["status"] == "running" and health["id"] == info["id"]
            assert metrics["id"] == info["id"] and metrics["memory_total_bytes"] > 0
            assert set(info["power_actions"]) == {"shutdown", "reboot", "suspend"}
            assert get("challenge")["nonce"]
            break
        except (OSError, ValueError, AssertionError, KeyError):
            time.sleep(1)
    else:
        raise AssertionError("Expected installed runtime unavailable")
    pid = int(subprocess.check_output(
        ["systemctl", "show", AGENT, "-p", "MainPID", "--value"], text=True
    ))
    assert pid > 1
    print("PASS active native runtime and power challenge", flush=True)
    return pid


def probe_noexec():
    for path in ("/run", "/tmp"):
        assert os.statvfs(path).f_flag & os.ST_NOEXEC
        with tempfile.TemporaryDirectory(prefix="chl-interrupt-probe-", dir=path) as d:
            executable = Path(d) / "probe"
            executable.write_bytes(Path("/bin/true").read_bytes())
            executable.chmod(0o700)
            try:
                subprocess.run([executable], check=True)
            except OSError as exc:
                assert exc.errno == errno.EACCES
            else:
                raise AssertionError("Executable storage did not refuse exec")
        print("PASS root exec refused on " + path, flush=True)


def launcher_literal(checkout, image):
    # Extract the Go raw string unchanged; no Python instrumentation or
    # replacement of production functions. Check it is present in the
    # assembled executable as well as in the exact checked-out source.
    source = (checkout / "computer-host-lan/linux-installer/protected_handoff.go").read_text()
    prefix = "const protectedHandoffScript = " + chr(96)
    assert source.count(prefix) == 1
    literal = source.split(prefix, 1)[1].split(chr(96), 1)[0]
    assert literal.encode() in image
    return literal


def staged_paths():
    assert ROOT.is_dir() and not ROOT.is_symlink()
    assert ROOT.lstat().st_uid == 0 and stat.S_IMODE(ROOT.lstat().st_mode) == 0o700
    paths = set(ROOT.iterdir())
    for directory in paths:
        assert re.fullmatch(r"handoff-[0-9a-f]{32}", directory.name)
        s = directory.lstat()
        assert stat.S_ISDIR(s.st_mode) and s.st_uid == 0
        assert stat.S_IMODE(s.st_mode) == 0o700
    return paths


def wait_for_child(proc, existing, expected_digest):
    # Empty open stdin prevents bootstrap from progressing. No polling
    # race with journal mutations. Only inspect the exact spawned parent.
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        assert proc.poll() is None, "launcher exited before staged child was observed"
        children = Path(f"/proc/{proc.pid}/task/{proc.pid}/children").read_text().split()
        if len(children) == 1:
            child = int(children[0])
            proc_exe = Path(f"/proc/{child}/exe")
            try:
                executable = Path(os.readlink(proc_exe))
            except FileNotFoundError:
                time.sleep(0.01)
                continue
            if executable.parent.parent == ROOT and executable.name == "installer":
                stage = executable.parent
                assert staged_paths() == existing | {stage}
                assert stage not in existing
                info = executable.lstat()
                assert stat.S_ISREG(info.st_mode) and info.st_uid == 0
                assert stat.S_IMODE(info.st_mode) == 0o700 and info.st_nlink == 1
                assert os.path.samestat(info, proc_exe.stat())
                assert digest(executable) == expected_digest
                assert os.getpgid(child) == proc.pid
                assert os.getsid(child) == proc.pid
                fd = os.pidfd_open(child)
                print("PASS observed exact new protected executable after exec", flush=True)
                return child, fd, stage
        time.sleep(0.01)
    raise AssertionError("Timed out observing the protected child")


def run_handoff(literal, image, expected_digest, caller, existing, interrupt):
    # Faithful caller snapshot metadata; no user-owned executable is
    # executed as root. The fixture owns the bytes and creates the source
    # before passing ownership to the ordinary caller.
    with tempfile.TemporaryDirectory(prefix="chl-interrupt-source-", dir="/tmp") as d:
        source = Path(d)
        snapshot = source / "installer"
        snapshot.write_bytes(image)
        snapshot.chmod(0o600)
        os.chown(snapshot, caller, -1)
        os.chown(source, caller, -1)
        proc = subprocess.Popen(
            ["/usr/bin/python3", "-I", "-S", "-B", "-c", literal,
             str(source), expected_digest, str(caller), "/usr/libexec",
             ROOT.name, "0", json.dumps(["-root-bootstrap"])],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            cwd="/", env=ENV, start_new_session=True,
        )
        child = fd = None
        try:
            child, fd, stage = wait_for_child(proc, existing, expected_digest)
            before = tree_fingerprint((stage,))
            if interrupt:
                # Kill the launcher FIRST, so its finally cannot clean the
                # directory. Child still has an empty input pipe; kill only
                # its exact pidfd, then reap it as the fixture's subreaper.
                proc.kill()
                assert proc.wait(timeout=10) == -signal.SIGKILL
                signal.pidfd_send_signal(fd, signal.SIGKILL)
                poller = select.poll()
                poller.register(fd, select.POLLIN)
                assert poller.poll(10000), "interrupted child did not exit"
                pid, status = os.waitpid(child, 0)
                assert pid == child and os.WIFSIGNALED(status)
                assert os.WTERMSIG(status) == signal.SIGKILL
                child = None
                output, _ = proc.communicate(timeout=10)
                assert output == b"", "unexpected response from interrupted handoff"
                assert staged_paths() == existing | {stage}
                assert tree_fingerprint((stage,)) == before
                print("PASS real post-exec interruption left an intact private orphan", flush=True)
                return stage, before
            # This separate handoff has been observed executing a new
            # inode before it gets any request. Let it complete normally.
            output, _ = proc.communicate(
                b'{"schema_version":1,"action":"status"}', timeout=30
            )
            assert proc.returncode == 0
            assert_reply(output, "status", "passed")
            assert staged_paths() == existing
            print("PASS fresh handoff removed only its own staging entry", flush=True)
            return stage, before
        finally:
            # Only the process group created for this invocation; never
            # signal by program name or scan unrelated system processes.
            if proc.poll() is None:
                os.killpg(proc.pid, signal.SIGKILL)
                proc.wait(timeout=10)
            if fd is not None:
                if child is not None:
                    # Normally a completed child was reaped by its launcher.
                    # If orphaned on an exception, reap it here.
                    try:
                        signal.pidfd_send_signal(fd, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                    try:
                        os.waitpid(child, 0)
                    except ChildProcessError:
                        pass
                os.close(fd)
            for stream in (proc.stdin, proc.stdout, proc.stderr):
                if stream is not None and not stream.closed:
                    stream.close()


def main():
    assert len(sys.argv) == 5
    checkout, candidate = map(Path, sys.argv[1:3])
    expected_digest = sys.argv[3]
    caller = int(sys.argv[4])
    assert os.geteuid() == 0 and caller > 0
    assert os.environ.get("SUDO_UID") == str(caller)
    assert os.uname().machine == "x86_64"
    assert Path("/proc/self/ns/mnt").readlink() != Path("/proc/1/ns/mnt").readlink()
    assert re.fullmatch(r"[0-9a-f]{64}", expected_digest)
    release = json.loads((checkout / "computer-host-lan/release.json").read_text())
    assert candidate.name == f"computer-host-lan-v{release['integration']}-linux-x64-unsigned-installer"
    assert candidate.parent.name == "qualified-candidate"
    assert candidate.lstat().st_uid == caller
    assert stat.S_IMODE(candidate.lstat().st_mode) == 0o700
    image = candidate.read_bytes()
    assert hashlib.sha256(image).hexdigest() == expected_digest
    literal = launcher_literal(checkout, image)
    for path in (*MANAGED, ROOT):
        assert not path.exists() and not path.is_symlink()
    probe_noexec()
    cli(candidate, caller, "install", "installed",
        "--confirm", "INSTALL", "--power", "enable", "--wol", "leave")
    pid = runtime(release["agent"])
    cli(candidate, caller, "status", "passed")
    assert staged_paths() == set()
    before = tree_fingerprint(MANAGED)
    # Adopt only the interrupted launcher's child, not descendants of
    # ordinary CLI operations. run_handoff reaps that child before return.
    libc = ctypes.CDLL(None, use_errno=True)
    pr_set_child_subreaper = 36
    assert libc.prctl(pr_set_child_subreaper, 1, 0, 0, 0) == 0, "PR_SET_CHILD_SUBREAPER failed"
    try:
        orphan, orphan_fingerprint = run_handoff(
            literal, image, expected_digest, caller, set(), True
        )
    finally:
        assert libc.prctl(pr_set_child_subreaper, 0, 0, 0, 0) == 0, "Clearing child subreaper failed"
    assert tree_fingerprint(MANAGED) == before
    assert runtime(release["agent"]) == pid
    fresh, _ = run_handoff(
        literal, image, expected_digest, caller, {orphan}, False
    )
    assert fresh != orphan and not fresh.exists()
    assert tree_fingerprint((orphan,)) == orphan_fingerprint
    assert tree_fingerprint(MANAGED) == before
    # These are ordinary CLI/elevation operations, not the controlled
    # pipe invocation. They must tolerate the orphan without reclaiming it.
    cli(candidate, caller, "status", "passed")
    cli(candidate, caller, "recover", "passed", "--confirm", "RECOVER")
    cli(candidate, caller, "status", "passed")
    assert staged_paths() == {orphan}
    assert tree_fingerprint((orphan,)) == orphan_fingerprint
    assert tree_fingerprint(MANAGED) == before
    assert runtime(release["agent"]) == pid
    print("PASS ordinary status/recover preserve orphan, installed state and runtime", flush=True)
    credentials = tree_fingerprint((STATE / "installation-id", STATE / "control-token"))
    cli(candidate, caller, "uninstall", "uninstalled", "--confirm", "UNINSTALL")
    cli(candidate, caller, "status", "passed")
    assert tree_fingerprint((STATE / "installation-id", STATE / "control-token")) == credentials
    assert staged_paths() == {orphan}
    assert tree_fingerprint((orphan,)) == orphan_fingerprint
    # Test fixture only: clean exactly the orphan we created and verified,
    # after checking all operations left it untouched. No product sweep.
    (orphan / "installer").unlink()
    orphan.rmdir()
    assert staged_paths() == set()
    print("PASS interrupted protected handoff, fresh inode, normal recovery and credential continuity", flush=True)


if __name__ == "__main__":
    main()
