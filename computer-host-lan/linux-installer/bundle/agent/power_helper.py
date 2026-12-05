#!/usr/bin/env python3
"""Restricted root-side power helper, socket-activated via systemd.

Accepts only three hard-coded Linux power operations over a local Unix socket.
Suspend requires a versioned, expiring request; legacy suspend is refused.
Also accepts one fixed read-only suspend-status query. Caller must be the
configured Linux user (checked with SO_PEERCRED). No shell.
"""
import json
import os
import pwd
import re
import select
import socket
import struct
import subprocess
import sys
import shutil
import time
from pathlib import Path

ALLOWED = {"shutdown": "poweroff", "reboot": "reboot"}
SYSTEMCTL_SEARCH_PATH = "/usr/bin:/bin:/usr/sbin:/sbin"
SYSTEMCTL_TIMEOUT_SECONDS = 2.5
SHUTDOWN_ACK_GRACE_SECONDS = 1.0


# The following marked block is generated from linux_host_agent.py by the
# developer sync_hardware_probe.py tool. No root-side application import.
# BEGIN SHARED READ-ONLY HARDWARE PROBE
# Shared read-only hardware observations for runtime metadata and independent
# power-helper enforcement. Observations alone do not authorize actions.
# BEGIN SHARED DEVICE-TREE PROBE
DT_ROOTS = ("/sys/firmware/devicetree/base", "/proc/device-tree")
PROBE_LIMIT = 4096
MODEL_LIMIT = 256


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


def probe_device_tree(reader=read_hardware_bytes):
    """Classify fixed device-tree evidence without power or network probes."""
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
    return pi, model, access


# END SHARED DEVICE-TREE PROBE

SLEEP_STATES = frozenset(("freeze", "standby", "mem", "disk"))
MEM_MODES = frozenset(("s2idle", "shallow", "deep"))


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
    pi, model, access = probe_device_tree(reader)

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


# Local suspend request lifetime is shared across processes on the same
# host. CLOCK_BOOTTIME includes time spent asleep and in the socket queue.
SUSPEND_LIFETIME_NS = 3_200_000_000
SUSPEND_CLIENT_BUDGET = 3.5
SUSPEND_REQUEST_PREFIX = b"suspend-v1 "


def suspend_clock_ns():
    return time.clock_gettime_ns(time.CLOCK_BOOTTIME)


# END SHARED READ-ONLY HARDWARE PROBE


SUSPEND_STATUS_REQUEST = b"suspend-status\n"
SUSPEND_STATUS_MAX_REPLY = 256
_BLOCKED_LOGIND = frozenset(("inhibited", "inhibitor-blocked",
                             "challenge-inhibitor-blocked"))


def root_suspend_status(*, hardware_reader=None, policy_reader=None, lock_reader=None):
    """Fixed-enum read-only root evidence, not an execution authorization."""
    try:
        hardware = (hardware_reader or probe_hardware)()
        kernel = hardware["suspend"]
        if kernel not in ("supported", "unsupported", "unknown"):
            raise ValueError("invalid kernel observation")
        runner = bounded_probe_runner(suspend_clock_ns() + SUSPEND_LIFETIME_NS)
        evidence = (policy_reader(kernel) if policy_reader is not None else
                    suspend_policy_observation(kernel, runner=runner))
        virtual, logind = evidence["virtualization"], evidence["logind"]
        if (virtual not in ("detected", "none_detected", "unknown", "not_checked") or
                logind not in LOGIND_RESULTS | {"unknown", "not_checked"}):
            raise ValueError("invalid system observation")
        inhibitor = ((lock_reader or blocking_sleep_state)(runner)
                     if kernel == "supported" else "not_checked")
        if inhibitor not in ("clear", "blocked", "unknown", "not_checked", "unsupported"):
            raise ValueError("invalid inhibitor observation")
        if kernel == "unsupported" or logind == "na" or inhibitor == "unsupported":
            eligibility = "unsupported"
        elif (kernel == "supported" and virtual == "none_detected" and
              logind in _BLOCKED_LOGIND | {"yes"} and inhibitor in ("clear", "blocked")):
            eligibility = "supported"
        else:
            eligibility = "unknown"
        # Actual properties describe a momentary observation, not dispatch
        # readiness. A newer logind blocker response can only add denial.
        if inhibitor == "unsupported":
            # A confirmed pre-v248 manager is a definite negative, not a
            # transient read failure. No blocking properties were checked.
            inhibitor = "not_checked"
        elif logind in _BLOCKED_LOGIND and inhibitor == "clear":
            inhibitor = "blocked"
        return {"kernel": kernel, "virtualization": virtual, "logind": logind,
                "eligibility": eligibility, "inhibitor_observation": inhibitor}
    except Exception:
        return {"kernel": "unknown", "virtualization": "unknown",
                "logind": "unknown", "eligibility": "unknown",
                "inhibitor_observation": "unknown"}


def send_suspend_status(conn):
    payload = (json.dumps(root_suspend_status(), sort_keys=True,
                          separators=(",", ":"), ensure_ascii=True) + "\n").encode("ascii")
    if len(payload) > SUSPEND_STATUS_MAX_REPLY:
        raise ValueError("unexpected status reply size")
    conn.sendall(payload)


# Each fresh subprocess is bounded by the common deadline AND a small
# per-call cap; preserve at least 0.8 s for the native operation.
SUSPEND_PROBE_CAP = 0.45
SUSPEND_NATIVE_RESERVE = 0.8
SUSPEND_NATIVE_CAP = 0.75
LOGIN_MANAGER = ("org.freedesktop.login1", "/org/freedesktop/login1",
                 "org.freedesktop.login1.Manager")
SYSTEM_MANAGER = ("org.freedesktop.systemd1", "/org/freedesktop/systemd1",
                  "org.freedesktop.systemd1.Manager")
BUS_OPTIONS = ("--system", "--auto-start=no", "--allow-interactive-authorization=no",
               "--timeout=1s", "--no-pager")


def remaining_suspend(deadline):
    return (deadline - suspend_clock_ns()) / 1e9


def bounded_probe_runner(deadline):
    def run(command, **kwargs):
        available = remaining_suspend(deadline) - SUSPEND_NATIVE_RESERVE
        if available <= 0:
            raise subprocess.TimeoutExpired(command, 0)
        kwargs["timeout"] = min(kwargs["timeout"], available, SUSPEND_PROBE_CAP)
        return subprocess.run(command, **kwargs)
    return run


def _property(manager, name, runner):
    result = _system_probe("busctl", BUS_OPTIONS + ("get-property", *manager, name),
                           runner=runner)
    if result is None or result[0] != 0:
        return None
    match = re.fullmatch(rb's "([A-Za-z0-9._+~:\- ]*)"', result[1])
    return match.group(1).decode("ascii") if match else None


def blocking_sleep_state(runner):
    # The running system manager version, not a distro label, determines
    # whether the weak property is required. Native flag remains a second
    # layer if logind and PID1 versions differ during an upgrade.
    version = _property(SYSTEM_MANAGER, "Version", runner)
    match = re.match(r"^([0-9]+)(?:[.\-+~ ]|$)", version or "")
    if not match:
        return "unknown"
    major = int(match.group(1))
    # Tagged v247 lacks the flagged method; v248 adds it and the root
    # inhibitor check. No legacy method fallback.
    if major < 248:
        return "unsupported"
    names = ("BlockInhibited", "BlockWeakInhibited") if major >= 257 else ("BlockInhibited",)
    for name in names:
        value = _property(LOGIN_MANAGER, name, runner)
        if value is None:
            return "unknown"
        tokens = value.split(":") if value else []
        if (len(set(tokens)) != len(tokens) or
                any(not re.fullmatch(r"[a-z][a-z0-9-]*", token) for token in tokens)):
            return "unknown"
        if "sleep" in tokens:
            return "blocked"
    return "clear"


def fresh_suspend_allowed(deadline):
    try:
        if remaining_suspend(deadline) <= SUSPEND_NATIVE_RESERVE:
            return False
        runner = bounded_probe_runner(deadline)
        hardware = probe_hardware()
        if hardware["suspend"] != "supported":
            return False
        if virtualization_observation(runner=runner) != "none_detected":
            return False
        if logind_suspend_observation(runner=runner) != "yes":
            return False
        return blocking_sleep_state(runner) == "clear"
    except Exception:
        return False


def peer_waiting(conn):
    # The agent never half-closes. EOF, extra bytes or errors are not an
    # eligible requester. This is supplementary to the absolute deadline.
    try:
        readable, _, exceptional = select.select([conn], [], [conn], 0)
        return not readable and not exceptional
    except (OSError, ValueError):
        return False


class SuspendNotSubmitted(RuntimeError):
    """Known refusal before starting the native client."""


def native_suspend(deadline):
    executable = shutil.which("busctl", path=SYSTEM_PROBE_PATH)
    if not executable or not os.path.isabs(executable):
        raise SuspendNotSubmitted("native logind client unavailable")
    left = remaining_suspend(deadline)
    if left <= SUSPEND_NATIVE_RESERVE:
        raise SuspendNotSubmitted("native dispatch lifetime exhausted")
    timeout = min(SUSPEND_NATIVE_CAP, left - 0.05)
    # Exactly one operation; no shell, systemctl, legacy method, force,
    # auto-start, interactive authorization, or target fallback.
    subprocess.run([executable, *BUS_OPTIONS, "call", *LOGIN_MANAGER,
                    "SuspendWithFlags", "t", "1"],
                   check=True, timeout=timeout, stdin=subprocess.DEVNULL,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                   close_fds=True, cwd="/", env=dict(SYSTEM_PROBE_ENV))


def handle_suspend(conn, data, *, policy=None, native=None, liveness=None):
    if policy is None:
        policy = fresh_suspend_allowed
    if native is None:
        native = native_suspend
    if liveness is None:
        liveness = peer_waiting
    try:
        raw = data[len(SUSPEND_REQUEST_PREFIX):-1]
        if (not data.startswith(SUSPEND_REQUEST_PREFIX) or
                not data.endswith(b"\n") or not 1 <= len(raw) <= 19 or
                not raw.isdigit() or raw.startswith(b"0")):
            conn.sendall(b"REFUSED\n")
            return False
        deadline = int(raw)
        left = remaining_suspend(deadline)
        if (not SUSPEND_NATIVE_RESERVE < left <= SUSPEND_LIFETIME_NS / 1e9 or
                not liveness(conn) or not policy(deadline)):
            conn.sendall(b"REFUSED\n")
            return False
        left = remaining_suspend(deadline)
        if left <= SUSPEND_NATIVE_RESERVE or not liveness(conn):
            conn.sendall(b"REFUSED\n")
            return False
        # Recompute after liveness. A pre-submission refusal never invokes
        # native. Once submitted a timeout may mean an indeterminate outcome.
        left = remaining_suspend(deadline)
        if left <= SUSPEND_NATIVE_RESERVE:
            conn.sendall(b"REFUSED\n")
            return False
        try:
            native(deadline)
        except SuspendNotSubmitted:
            conn.sendall(b"REFUSED\n")
            return False
        except (OSError, ValueError, subprocess.SubprocessError):
            conn.sendall(b"UNKNOWN\n")
            return False
        conn.sendall(b"OK\n")
        return True
    except (OSError, ValueError, OverflowError):
        return False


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


def read_request(conn):
    deadline = time.monotonic() + 3.0
    data = bytearray()
    while len(data) < 33 and b"\n" not in data:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError("local request deadline")
        conn.settimeout(remaining)
        chunk = conn.recv(33 - len(data))
        if not chunk:
            break
        data.extend(chunk)
    conn.settimeout(3.0)
    return bytes(data)


def handle_connection(conn, allowed_uid, systemctl_path, executor=None, sleeper=None):
    if executor is None:
        executor = run_systemctl
    if sleeper is None:
        sleeper = time.sleep
    try:
        conn.settimeout(3.0)  # unprivileged peer must not stall this root helper
        peer = conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize("3i"))
        _, uid, _ = struct.unpack("3i", peer)
        data = read_request(conn)
        # A separate, non-mutating local observation; never part of ALLOWED.
        # Apply the same kernel peer-credential boundary before any probe.
        if data == SUSPEND_STATUS_REQUEST:
            if uid != allowed_uid:
                conn.sendall(b"DENIED\n")
                return False
            send_suspend_status(conn)
            return True
        if data.startswith(SUSPEND_REQUEST_PREFIX):
            if uid != allowed_uid:
                conn.sendall(b"DENIED\n")
                return False
            return handle_suspend(conn, data)
        # Legacy undated suspend requests must never bypass the new gate.
        if data == b"suspend\n":
            conn.sendall(b"REFUSED\n" if uid == allowed_uid else b"DENIED\n")
            return False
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

        return False  # no other legacy power action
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
