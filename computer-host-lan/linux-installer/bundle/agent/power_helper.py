#!/usr/bin/env python3
"""Restricted root-side power helper, socket-activated via systemd.

Accepts only three hard-coded Linux power actions over a local Unix socket.
Also accepts one fixed read-only suspend-status query. Caller must be the
configured Linux user (checked with SO_PEERCRED). No shell.
"""
import json
import os
import pwd
import socket
import struct
import subprocess
import sys
import shutil
import time
from pathlib import Path

ALLOWED = {"shutdown": "poweroff", "reboot": "reboot", "suspend": "suspend"}
SYSTEMCTL_SEARCH_PATH = "/usr/bin:/bin:/usr/sbin:/sbin"
SYSTEMCTL_TIMEOUT_SECONDS = 2.5
SHUTDOWN_ACK_GRACE_SECONDS = 1.0


# The following marked block is generated from linux_host_agent.py by the
# developer sync_hardware_probe.py tool. No root-side application import.
# BEGIN SHARED READ-ONLY HARDWARE PROBE
# D1 read-only hardware observations. No action authorization or wire fields
# depend on these until the coordinated D2/D3 changes are reviewed.
DT_ROOTS = ("/sys/firmware/devicetree/base", "/proc/device-tree")
PROBE_LIMIT = 4096
MODEL_LIMIT = 256
SLEEP_STATES = frozenset(("freeze", "standby", "mem", "disk"))
MEM_MODES = frozenset(("s2idle", "shallow", "deep"))


def read_hardware_bytes(path: str, limit: int) -> bytes:
    """Read at most limit+1 bytes from a fixed kernel path; never write."""
    with open(path, "rb") as stream:
        return stream.read(limit + 1)


def _probe_read(reader, path, limit=PROBE_LIMIT):
    try:
        raw = reader(path, limit)
    except FileNotFoundError:
        return "absent", None
    except OSError:
        return "unreadable", None
    if not isinstance(raw, bytes) or not raw or len(raw) > limit:
        return "invalid", None
    return "read", raw


def _compatible_tokens(raw):
    """Only complete, syntactically valid NUL-terminated tokens are evidence."""
    pieces = raw.split(b"\0")
    complete = pieces[:-1]
    valid = []
    for token in complete:
        if (token and len(token) <= 256 and
                all(c in b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789,._+/-" for c in token) and
                token[:1].isalnum() and token != b"raspberrypi,"):
            valid.append(token)
    well_formed = (pieces[-1] == b"" and bool(complete) and
                   len(valid) == len(complete))
    return frozenset(valid), well_formed


def _model_label(raw):
    if raw is None or not raw.endswith(b"\0"):
        return None
    try:
        label = raw[:-1].decode("ascii")
    except UnicodeError:
        return None
    if not label or any(not 32 <= ord(c) <= 126 for c in label):
        return None
    return label.strip() or None


def _sleep_tokens(raw):
    try:
        text = raw.decode("ascii")
    except UnicodeError:
        return []
    # Reject control characters other than normal kernel whitespace.
    if any((ord(c) < 32 and c not in " \t\r\n") or ord(c) > 126 for c in text):
        return []
    return text.split()


def _suspend_observation(pi, state, mem_sleep):
    if pi == "pi":
        return "unsupported"
    if pi == "unknown" or state is None:
        return "unknown"
    tokens = _sleep_tokens(state)
    if not tokens or len(set(tokens)) != len(tokens) or not set(tokens) <= SLEEP_STATES:
        return "unknown"
    if "mem" not in tokens:
        # freeze/standby-only semantics need D2 systemd review; hibernation
        # alone is not suspend.
        return "unsupported" if set(tokens) == {"disk"} else "unknown"
    if mem_sleep is None:
        return "unknown"
    modes = _sleep_tokens(mem_sleep)
    names = []
    selected = []
    for mode in modes:
        if mode.startswith("[") and mode.endswith("]"):
            name = mode[1:-1]
            selected.append(name)
        else:
            name = mode
        names.append(name)
    if (len(selected) != 1 or len(set(names)) != len(names) or
            not set(names) <= MEM_MODES):
        return "unknown"
    # This is kernel evidence, not proof that systemd or hardware will
    # actually complete suspend. D2 resolves effective systemd policy.
    return "supported"


def probe_hardware(reader=read_hardware_bytes, *, machine_reader=None,
                   pointer_size_reader=None):
    """Return bounded observations; injectable readers perform no real power.

    DT absence is normal on PCs; unreadable/malformed evidence is
    distinct. Use /proc only if primary compatible is absent. A complete
    valid Pi token wins within the selected source even if the remaining
    bytes are malformed. Model never authorizes or qualifies a board.
    """
    access = {f"{field}_{i}": "not_read" for i in range(len(DT_ROOTS))
              for field in ("compatible", "model")}
    pi = "unknown"
    model = None
    model_evidence = False
    for index, root in enumerate(DT_ROOTS):
        status, raw = _probe_read(reader, root + "/compatible")
        if raw is not None:
            tokens, complete = _compatible_tokens(raw)
            pi_seen = any(t.startswith(b"raspberrypi,") and
                          len(t) > len(b"raspberrypi,") for t in tokens)
            if not complete:
                status = "invalid"
            if pi_seen:
                pi = "pi"
            elif complete:
                pi = "non_pi"
        access[f"compatible_{index}"] = status
        model_status, model_raw = _probe_read(reader, root + "/model", MODEL_LIMIT)
        label = _model_label(model_raw)
        if model_raw is not None and label is None:
            model_status = "invalid"
        access[f"model_{index}"] = model_status
        model_evidence |= model_status != "absent"
        # /proc/device-tree normally aliases sysfs. Consult it only when
        # primary compatible is absent, not after malformed/denied evidence.
        if status != "absent":
            model = label
            break
    else:
        if not model_evidence:
            pi = "absent"
    # A model-only observation cannot identify the hardware. Never use a
    # label from a different DT root to classify a compatible token.

    access["power_state"], state = _probe_read(reader, "/sys/power/state")
    access["mem_sleep"], mem_sleep = _probe_read(reader, "/sys/power/mem_sleep")
    try:
        machine = (machine_reader or (lambda: os.uname().machine))()
    except OSError:
        machine = None
    architecture = {"x86_64": "amd64", "aarch64": "arm64"}.get(machine) if isinstance(machine, str) else None
    architecture_state = ("supported" if architecture else
                          "unsupported" if isinstance(machine, str) and
                          machine and len(machine) <= 64 and
                          machine.isascii() and all(c.isalnum() or c in "_-" for c in machine)
                          else "unknown")
    try:
        size = (pointer_size_reader or (lambda: struct.calcsize("P")))()
    except (OSError, ValueError):
        size = None
    userspace_bits = size * 8 if type(size) is int and size in (4, 8) else None
    return {
        "pi": pi, "model": model, "architecture": architecture,
        "architecture_state": architecture_state,
        "userspace_bits": userspace_bits,
        "suspend": _suspend_observation(pi, state, mem_sleep),
        "wake_on_lan": "unsupported" if pi == "pi" else "unknown",
        "access": access,
    }


def hardware_probe_summary():
    """Fixed-enum startup diagnostic; no model, raw kernel strings or IDs."""
    result = probe_hardware()
    return {key: value for key, value in result.items() if key != "model"}


# D2a: read-only system policy observations. This is intentionally not an
# authorization gate. CanSuspend includes the caller's polkit permissions;
# the installed unprivileged agent is not the eventual root executor.
SYSTEM_PROBE_PATH = "/usr/bin:/bin:/usr/sbin:/sbin"
SYSTEM_PROBE_TIMEOUT = 1.5
SYSTEM_PROBE_ENV = {"PATH": SYSTEM_PROBE_PATH, "LC_ALL": "C"}
LOGIND_SUSPEND_ARGS = (
    "--system", "--auto-start=no", "--allow-interactive-authorization=no",
    "--timeout=1s", "--no-pager", "call", "org.freedesktop.login1",
    "/org/freedesktop/login1", "org.freedesktop.login1.Manager", "CanSuspend",
)
LOGIND_RESULTS = frozenset((
    "na", "yes", "no", "challenge", "inhibited", "inhibitor-blocked",
    "challenge-inhibitor-blocked",
))


def _system_probe(name, args, *, runner=None, resolver=None):
    """Fixed system utilities only; no shell, user PATH, prompt or raw logs."""
    if runner is None:
        runner = subprocess.run
    if resolver is None:
        resolver = shutil.which
    try:
        executable = resolver(name, path=SYSTEM_PROBE_PATH)
        if not executable or not os.path.isabs(executable):
            return None
        result = runner([executable, *args], stdin=subprocess.DEVNULL,
                        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                        timeout=SYSTEM_PROBE_TIMEOUT, check=False,
                        close_fds=True, cwd="/", env=dict(SYSTEM_PROBE_ENV))
        # Fixed, trusted local tools produce a short identifier or D-Bus
        # string. Validate the output before interpreting it.
        if not isinstance(result.stdout, bytes) or len(result.stdout) > 128:
            return None
        return result.returncode, result.stdout.strip()
    except (OSError, ValueError, subprocess.SubprocessError):
        return None


def virtualization_observation(*, runner=None, resolver=None):
    result = _system_probe("systemd-detect-virt", (),
                           runner=runner, resolver=resolver)
    if result == (1, b"none"):
        return "none_detected"
    if result is not None:
        status, output = result
        if (status == 0 and output and output != b"none" and
                all(c in b"abcdefghijklmnopqrstuvwxyz0123456789_-" for c in output)):
            return "detected"
    return "unknown"


def logind_suspend_observation(*, runner=None, resolver=None):
    result = _system_probe("busctl", LOGIND_SUSPEND_ARGS,
                           runner=runner, resolver=resolver)
    if result is not None and result[0] == 0:
        for value in LOGIND_RESULTS:
            if result[1] == ('s "' + value + '"').encode("ascii"):
                return value
    return "unknown"


def suspend_policy_observation(kernel, *, runner=None, resolver=None):
    """Separate kernel, virtualization and caller-sensitive policy evidence.

    No result authorizes execution in D2a. A positive non-root observation
    still requires independent root-side policy and dispatch checks.
    """
    if kernel == "unsupported":
        return {"virtualization": "not_checked", "logind": "not_checked",
                "assessment": "unavailable"}
    virtual = virtualization_observation(runner=runner, resolver=resolver)
    logind = logind_suspend_observation(runner=runner, resolver=resolver)
    if logind in ("na", "inhibited", "inhibitor-blocked",
                  "challenge-inhibitor-blocked"):
        assessment = "unavailable"
    elif (kernel == "supported" and virtual == "none_detected" and
          logind in ("yes", "no", "challenge")):
        assessment = "root_check_required"
    else:
        assessment = "unknown"
    return {"virtualization": virtual, "logind": logind,
            "assessment": assessment}


# END SHARED READ-ONLY HARDWARE PROBE


SUSPEND_STATUS_REQUEST = b"suspend-status\n"
SUSPEND_STATUS_MAX_REPLY = 256
_BLOCKED_LOGIND = frozenset(("inhibited", "inhibitor-blocked",
                             "challenge-inhibitor-blocked"))


def root_suspend_status(*, hardware_reader=None, policy_reader=None):
    """Fixed-enum read-only root evidence, not an execution authorization."""
    try:
        hardware = (hardware_reader or probe_hardware)()
        kernel = hardware["suspend"]
        if kernel not in ("supported", "unsupported", "unknown"):
            raise ValueError("invalid kernel observation")
        evidence = (policy_reader or suspend_policy_observation)(kernel)
        virtual, logind = evidence["virtualization"], evidence["logind"]
        if (virtual not in ("detected", "none_detected", "unknown", "not_checked") or
                logind not in LOGIND_RESULTS | {"unknown", "not_checked"}):
            raise ValueError("invalid system observation")
        if kernel == "unsupported" or logind == "na":
            eligibility = "unsupported"
        elif (kernel == "supported" and virtual == "none_detected" and
              logind in _BLOCKED_LOGIND | {"yes"}):
            eligibility = "supported"
        else:
            eligibility = "unknown"
        # Blocked is momentary, not a hardware classification. Even yes
        # only describes a candidate: final dispatch/inhibitor enforcement
        # will be implemented in the coordinated D2b2 change.
        dispatch = ("blocked" if logind in _BLOCKED_LOGIND else
                    "candidate" if eligibility == "supported" and logind == "yes"
                    else "unknown")
        return {"kernel": kernel, "virtualization": virtual, "logind": logind,
                "eligibility": eligibility, "dispatch": dispatch}
    except Exception:
        return {"kernel": "unknown", "virtualization": "unknown",
                "logind": "unknown", "eligibility": "unknown",
                "dispatch": "unknown"}


def send_suspend_status(conn):
    payload = (json.dumps(root_suspend_status(), sort_keys=True,
                          separators=(",", ":"), ensure_ascii=True) + "\n").encode("ascii")
    if len(payload) > SUSPEND_STATUS_MAX_REPLY:
        raise ValueError("unexpected status reply size")
    conn.sendall(payload)


def resolve_systemctl() -> str:
    """Resolve the trusted systemctl executable once, before accepting requests."""
    candidate = shutil.which("systemctl", path=SYSTEMCTL_SEARCH_PATH)
    if not candidate:
        raise RuntimeError("systemctl executable not found in standard system paths")
    try:
        resolved = Path(candidate).resolve(strict=True)
    except OSError as exc:
        raise RuntimeError("systemctl executable cannot be resolved") from exc
    if not resolved.is_absolute() or not resolved.is_file() or not os.access(resolved, os.X_OK):
        raise RuntimeError("resolved systemctl path is not an executable file")
    return str(resolved)


def run_systemctl(command):
    """Wait until systemd confirms the non-blocking power job was queued."""
    return subprocess.run(
        command, check=True, timeout=SYSTEMCTL_TIMEOUT_SECONDS,
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, close_fds=True,
    )


def authorize_and_parse(peer_uid: int, allowed_uid: int, data: bytes) -> str | None:
    if peer_uid != allowed_uid or len(data) > 32 or not data.endswith(b"\n"):
        return None
    try:
        action = data.decode("ascii").rstrip("\n")
    except UnicodeDecodeError:
        return None
    return action if action in ALLOWED else None


def handle_connection(conn, allowed_uid, systemctl_path, executor=None, sleeper=None):
    if executor is None:
        executor = run_systemctl
    if sleeper is None:
        sleeper = time.sleep
    try:
        conn.settimeout(3.0)  # unprivileged peer must not stall this root helper
        peer = conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize("3i"))
        _, uid, _ = struct.unpack("3i", peer)
        data = conn.recv(33)
        # A separate, non-mutating local observation; never part of ALLOWED.
        # Apply the same kernel peer-credential boundary before any probe.
        if data == SUSPEND_STATUS_REQUEST:
            if uid != allowed_uid:
                conn.sendall(b"DENIED\n")
                return False
            send_suspend_status(conn)
            return True
        action = authorize_and_parse(uid, allowed_uid, data)
        if not action:
            conn.sendall(b"DENIED\n")
            return False
        # The executable was resolved at startup, but check for a removed or
        # inaccessible path before acknowledging an irreversible operation.
        if not Path(systemctl_path).is_file() or not os.access(systemctl_path, os.X_OK):
            conn.sendall(b"ERROR\n")
            return False

        command = [systemctl_path, "--no-block", ALLOWED[action]]
        if action in ("shutdown", "reboot"):
            # Starting the shutdown job can immediately SIGTERM this helper
            # AND the unprivileged HTTP agent (both systemd services have
            # default shutdown dependencies). Acknowledge first and leave
            # enough time for the agent's HTTP 202 to reach SmartThings.
            # This is acceptance for a delayed attempt, NOT confirmation that
            # systemd has accepted or completed the power operation.
            conn.sendall(b"OK\n")
            sleeper(SHUTDOWN_ACK_GRACE_SECONDS)
            try:
                executor(command)
            except (OSError, ValueError, subprocess.SubprocessError) as exc:
                # Execution failures after OK cannot be reported over this
                # socket. Log locally; never send a misleading second reply.
                print(f"Linux Host delayed power request failed: {type(exc).__name__}",
                      file=sys.stderr, flush=True)
                return False
            return True

        # Suspend normally does not stop the agent/helper services. Preserve
        # immediate error reporting for a rejected or unsupported suspend.
        try:
            executor(command)
        except (OSError, ValueError, subprocess.SubprocessError) as exc:
            print(f"Linux Host suspend request failed: {type(exc).__name__}", file=sys.stderr, flush=True)
            try:
                conn.sendall(b"ERROR\n")
            except OSError:
                pass
            return False
        conn.sendall(b"OK\n")
        return True
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        # No secrets, full requests, or client-controlled bytes in journal logs.
        print(f"Linux Host power helper connection failed: {type(exc).__name__}", file=sys.stderr, flush=True)
        return False


def main():
    if os.geteuid() != 0:
        raise RuntimeError("power helper must run as root")
    try:
        systemctl_path = resolve_systemctl()
    except RuntimeError as exc:
        print(f"Linux Host power helper unavailable: {exc}", file=sys.stderr, flush=True)
        return 1
    permitted_uid = pwd.getpwnam("linuxhost").pw_uid
    # systemd passes the listening socket through fd 3 (Accept=no).
    listener = socket.socket(fileno=3)
    while True:
        conn, _ = listener.accept()
        with conn:
            handle_connection(conn, permitted_uid, systemctl_path)


if __name__ == "__main__":
    sys.exit(main())
