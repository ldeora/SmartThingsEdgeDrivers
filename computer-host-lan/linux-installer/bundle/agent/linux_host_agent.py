#!/usr/bin/env python3
"""Linux Host Agent: bounded read-mostly HTTP endpoint for SmartThings.

Power control is opt-in, HMAC authenticated with one-time 30-second nonces, and
forwarded to a separate, restricted root-side Unix socket helper. The listener
runs unprivileged and never executes arbitrary shell commands.

HMAC prevents sending the shared secret over the wire, but HTTP has NO channel
confidentiality. Do not expose this service outside a trusted, isolated LAN.
"""
from __future__ import annotations

import argparse
import fcntl
import hashlib
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import ipaddress
import json
import math
import os
from pathlib import Path
import platform
import secrets
import shutil
import socket
import socketserver
import struct
import subprocess
import sys
import threading
import time
from typing import NamedTuple
import uuid

PROTOCOL = "computer-host-agent"
VERSION = "0.5.0-beta.4"
API_VERSION = 2
PLATFORM = "linux"
ALLOWED_ACTIONS = frozenset(("shutdown", "reboot", "suspend"))
MAX_REPLY_BYTES = 32 * 1024
CLIENT_IO_TIMEOUT_SECONDS = 4.0
MAX_CONCURRENT_CLIENTS = 12
MAX_CONCURRENT_CLIENTS_PER_SOURCE = 4
MAX_HTTP_HEADER_BYTES = 12 * 1024
MAX_HTTP_HEADER_SECONDS = 5.0
CHALLENGE_LIMIT_PER_IP = 20  # per rolling minute; protects nonce allocation
CHALLENGE_LIMIT_GLOBAL = 120
MAX_PENDING_NONCES = 128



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


def state_dir() -> Path:
    sd = os.environ.get("STATE_DIRECTORY")
    if sd:
        return Path(sd.split(":")[0])
    return Path.home() / ".local" / "state" / "linux-host-agent"


def persistent_value(path: Path, create, validate) -> str:
    """Publish fresh identity/token atomically; never replace an existing value.

    An interrupted first startup can leave an unreferenced private temporary
    file, but cannot leave a partial installation-id or control-token.
    """
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    if path.is_symlink():
        raise RuntimeError(f"Refusing symlinked private state: {path}")
    if not path.exists():
        temporary = path.with_name(f".{path.name}.{secrets.token_hex(8)}.tmp")
        fd = os.open(temporary, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW, 0o600)
        try:
            with os.fdopen(fd, "w", encoding="ascii") as out:
                out.write(create() + "\n")
                out.flush()
                os.fsync(out.fileno())
            try:
                os.link(temporary, path, follow_symlinks=False)
                directory_fd = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
                try:
                    os.fsync(directory_fd)
                finally:
                    os.close(directory_fd)
            except FileExistsError:
                # Another startup won the race; read its published value.
                pass
        finally:
            temporary.unlink(missing_ok=True)
    try:
        if path.is_symlink():
            raise ValueError("private state cannot be a symbolic link")
        value = path.read_text(encoding="ascii").strip()
        if path.stat().st_mode & 0o077:
            raise ValueError("private state file must have mode 0600 or more restrictive")
        if not validate(value):
            raise ValueError("invalid stored value")
        return value
    except (OSError, ValueError) as exc:
        raise RuntimeError(f"Corrupt or insecure state at {path}: {exc}") from exc

def installation_id(path: Path) -> str:
    return persistent_value(path, lambda: str(uuid.uuid4()),
                            lambda x: len(x) == 36 and str(uuid.UUID(x)) == x)


def control_secret(path: Path) -> str:
    return persistent_value(path, lambda: secrets.token_hex(32),
                            lambda x: len(x) == 64 and all(c in "0123456789abcdef" for c in x))


def read_first(path: str) -> str | None:
    try:
        return Path(path).read_text(encoding="utf-8").strip()
    except (OSError, UnicodeError):
        return None


def boot_id() -> str | None:
    return read_first("/proc/sys/kernel/random/boot_id")


def uptime_seconds() -> float | None:
    raw = read_first("/proc/uptime")
    try:
        return round(float(raw.split()[0]), 1) if raw else None
    except (ValueError, IndexError):
        return None


def os_label() -> str:
    try:
        data = platform.freedesktop_os_release()
        return data.get("PRETTY_NAME", data.get("NAME", "Linux"))
    except (OSError, AttributeError):
        return "Linux"


def parse_cpu_stat(raw: str | None) -> tuple[int, int] | None:
    if not raw:
        return None
    lines = raw.splitlines()
    if not lines:
        return None
    first = lines[0].split()
    if len(first) < 5 or first[0] != "cpu":
        return None
    try:
        vals = [int(x) for x in first[1:]]
    except ValueError:
        return None
    if any(v < 0 for v in vals):
        return None
    # guest and guest_nice are already included in user and nice.
    # Linux reports user,nice,system,idle,iowait,irq,softirq,steal.
    idle = vals[3] + (vals[4] if len(vals) > 4 else 0)
    return sum(vals[:8]), idle


def memory_details(raw: str | None) -> tuple[int | None, float | None, int | None, int | None]:
    """Physical RAM total/percent/used/available, using MemAvailable.

    MemFree excludes reclaimable cache; MemAvailable estimates allocatable
    RAM without swapping. Keep current utilization-percent semantics.
    """
    vals = {}
    if raw:
        for line in raw.splitlines():
            if ":" in line:
                key, value = line.split(":", 1)
                try:
                    vals[key] = int(value.split()[0]) * 1024
                except (ValueError, IndexError):
                    continue
    total = vals.get("MemTotal")
    available = vals.get("MemAvailable")
    if not total or available is None or not 0 <= available <= total:
        return None, None, None, None
    used = total - available
    return total, round(100 * used / total, 1), used, available


def memory_metrics(raw: str | None) -> tuple[int | None, float | None]:
    """Backward-compatible total and percentage helper."""
    total, percent, _, _ = memory_details(raw)
    return total, percent


def disk_details(path: str = "/") -> tuple[float | None, int | None, int | None, int | None]:
    """Existing usage percent, filesystem size, used and available bytes.

    f_bfree is actual free space; f_bavail excludes reserved blocks. Used
    plus available can therefore be less than total (as with df and quotas).
    Existing percentage stays (total - available) / total, unchanged.
    """
    try:
        stat = os.statvfs(path)
        total = stat.f_blocks * stat.f_frsize
        available = stat.f_bavail * stat.f_frsize
        if total <= 0 or not 0 <= available <= total:
            return None, None, None, None
        percent = round(100 * (total - available) / total, 1)
        free_blocks = getattr(stat, "f_bfree", None)
        if not isinstance(free_blocks, int) or not 0 <= free_blocks <= stat.f_blocks:
            # Preserve existing values if used-block accounting is unavailable.
            return percent, total, None, available
        used = (stat.f_blocks - free_blocks) * stat.f_frsize
        return percent, total, used, available
    except OSError:
        return None, None, None, None


def disk_metrics(path: str = "/") -> tuple[float | None, int | None]:
    """Backward-compatible percentage and total helper."""
    percent, total, _, _ = disk_details(path)
    return percent, total


def disk_used_percent(path: str = "/") -> float | None:
    """Backward-compatible percentage helper."""
    return disk_metrics(path)[0]


def choose_temperature(override: str | None = None) -> tuple[float | None, str | None]:
    """Prefer core CPU hwmon sources; do not mislabel an NVMe reading as CPU."""
    if override:
        p = Path(override)
        if not str(p).startswith(("/sys/class/hwmon/", "/sys/class/thermal/")):
            return None, None
        candidates = [(0, p, "custom")]
    else:
        candidates = []
        for p in Path("/sys/class/hwmon").glob("hwmon*/temp*_input"):
            chip = read_first(str(p.parent / "name")) or ""
            if chip.lower() not in {"coretemp", "k10temp", "zenpower", "cpu_thermal", "acpitz", "soc_thermal"}:
                continue
            label = read_first(str(p).replace("_input", "_label")) or ""
            prio = 0 if "package" in label.lower() or "tctl" in label.lower() else 1
            candidates.append((prio, p, f"{chip} {label}".strip()))
        for p in Path("/sys/class/thermal").glob("thermal_zone*/temp"):
            label = read_first(str(p.parent / "type")) or ""
            if any(x in label.lower() for x in ("cpu", "x86_pkg", "soc_thermal")):
                candidates.append((2, p, label))
    for _, path, label in sorted(candidates, key=lambda x: (x[0], str(x[1]))):
        raw = read_first(str(path))
        try:
            temp = float(raw) / 1000
            if -40 <= temp <= 150:
                return round(temp, 1), label
        except (TypeError, ValueError):
            continue
    return None, None


def default_interface() -> str | None:
    """Find an IPv4 LAN interface at request time, not at process startup.

    ``network.target`` doesn't wait for an IPv4 default route to appear.  A
    failed selection must therefore be retried on subsequent /v2/info calls.
    Prefer physical Ethernet NICs, not tunnels (such as tailscale0), and use
    an IPv4-addressed physical NIC when an isolated LAN has no default route.
    For unusual topologies users can supply --wol-interface explicitly.
    """
    routes = []
    raw = read_first("/proc/net/route")
    if raw:
        for line in raw.splitlines()[1:]:
            columns = line.split()
            if len(columns) < 8 or columns[1] != "00000000":
                continue
            try:
                if not (int(columns[3], 16) & 1):
                    continue
                metric = int(columns[6])
            except ValueError:
                continue
            iface = columns[0]
            if (Path("/sys/class/net") / iface / "device").exists():
                routes.append((metric, iface))
    for _, iface in sorted(routes):
        # An IP and a broadcast address are needed for reliable automatic WOL.
        if network_details(iface)["wol_broadcast"]:
            return iface

    # A home LAN may not have a default route (or its route may arrive later).
    # Only choose physical NICs, never loopback, tun/tap, VPN, or a bridge MAC.
    try:
        interfaces = sorted(Path("/sys/class/net").iterdir())
    except OSError:
        interfaces = []
    for entry in interfaces:
        if entry.name != "lo" and (entry / "device").exists():
            details = network_details(entry.name)
            if details["wol_mac"] and details["wol_broadcast"]:
                return entry.name
    return None


def network_details(interface: str | None) -> dict:
    if not interface or not interface.replace("-", "").replace("_", "").replace(".", "").isalnum():
        return {"wol_mac": None, "wol_broadcast": None, "wol_interface": None}
    raw = read_first(f"/sys/class/net/{interface}/address")
    try:
        octets = [int(x, 16) for x in raw.split(":")]
        if len(octets) != 6 or octets == [0] * 6 or octets[0] & 1:
            raw = None
    except (AttributeError, ValueError):
        raw = None
    broadcast = None
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            ifname = interface.encode("ascii")[:15]
            addr = fcntl.ioctl(sock.fileno(), 0x8915, struct.pack("256s", ifname))
            mask = fcntl.ioctl(sock.fileno(), 0x891b, struct.pack("256s", ifname))
        ip = socket.inet_ntoa(addr[20:24])
        netmask = socket.inet_ntoa(mask[20:24])
        net = ipaddress.IPv4Network(f"{ip}/{netmask}", strict=False)
        broadcast = str(net.broadcast_address)
    except (OSError, ValueError):
        pass
    return {"wol_mac": raw, "wol_broadcast": broadcast, "wol_interface": interface}


CPU_SAMPLE_SECONDS = 2.0
CPU_WINDOW_SECONDS = 10.0
CPU_MAX_GAP_SECONDS = 4.0
CPU_MAX_SAMPLES = 16


def cpu_clock() -> float:
    # Linux CLOCK_BOOTTIME is monotonic and includes suspend. A resumed
    # agent must not publish the pre-suspend sample as current.
    return time.clock_gettime(time.CLOCK_BOOTTIME)


class CpuWindow:
    """Bounded rolling counter window; only the collector advances it."""

    def __init__(self, clock=cpu_clock):
        self.clock = clock
        self.lock = threading.Lock()
        self.samples: list[tuple[float, tuple[int, int]]] = []
        self.current: float | None = None

    @staticmethod
    def delta(before: tuple[int, int], after: tuple[int, int]) -> tuple[int, int] | None:
        total, idle = after[0] - before[0], after[1] - before[1]
        if total <= 0 or idle < 0 or idle > total:
            return None
        return total, idle

    def record(self, counters: tuple[int, int] | None) -> None:
        with self.lock:
            now = self.clock()
            self.current = None
            if (not math.isfinite(now) or counters is None or
                    not 0 <= counters[1] <= counters[0]):
                self.samples.clear()
                return
            if self.samples:
                stamp, previous = self.samples[-1]
                if (not 0 < now - stamp <= CPU_MAX_GAP_SECONDS or
                        self.delta(previous, counters) is None):
                    self.samples.clear()
            self.samples.append((now, counters))
            if len(self.samples) > CPU_MAX_SAMPLES:
                del self.samples[0]
            cutoff = now - CPU_WINDOW_SECONDS
            # Keep one sample at/before the window start and the next
            # sample after it. Interpolate only the boundary interval,
            # using counter differences rather than absolute counters.
            while len(self.samples) > 1 and self.samples[1][0] <= cutoff:
                del self.samples[0]
            start, first = self.samples[0]
            if start > cutoff or len(self.samples) < 2:
                return
            next_stamp, second = self.samples[1]
            full = self.delta(first, counters)
            edge = self.delta(first, second)
            if full is None or edge is None:
                return
            total, idle = full
            edge_total, edge_idle = edge
            fraction = (cutoff - start) / (next_stamp - start)
            total -= fraction * edge_total
            idle -= fraction * edge_idle
            if total > 0 and 0 <= idle <= total:
                self.current = round(100.0 * (total - idle) / total, 1)

    def read(self) -> float | None:
        with self.lock:
            if not self.samples or not 0 <= self.clock() - self.samples[-1][0] <= CPU_MAX_GAP_SECONDS:
                return None
            return self.current


class MetricsSampler:
    def __init__(self, temperature_path: str | None, *, cpu: CpuWindow | None = None):
        self.cpu = cpu if cpu is not None else CpuWindow()
        self.temperature_path = temperature_path
        self._stop = threading.Event()
        self._worker: threading.Thread | None = None

    def _collect_cpu(self) -> None:
        while not self._stop.is_set():
            self.cpu.record(parse_cpu_stat(read_first("/proc/stat")))
            if self._stop.wait(CPU_SAMPLE_SECONDS):
                break

    def start(self) -> None:
        if self._worker is not None:
            raise RuntimeError("CPU collector already started")
        worker = threading.Thread(target=self._collect_cpu, name="cpu-sampler", daemon=True)
        worker.start()
        self._worker = worker

    def close(self) -> None:
        self._stop.set()
        if self._worker is not None:
            self._worker.join(timeout=CPU_MAX_GAP_SECONDS)

    def sample(self) -> dict:
        cpu_percent = self.cpu.read()
        total_mem, memory_percent, memory_used, memory_available = memory_details(read_first("/proc/meminfo"))
        disk_percent, disk_total, disk_used, disk_available = disk_details()
        temp, temp_label = choose_temperature(self.temperature_path)
        try:
            loads = [round(x, 2) for x in os.getloadavg()]
        except OSError:
            loads = [None, None, None]
        return {
            "cpu_usage_percent": cpu_percent,
            "memory_usage_percent": memory_percent,
            "memory_total_bytes": total_mem,
            "memory_used_bytes": memory_used,
            "memory_available_bytes": memory_available,
            "cpu_temperature_c": temp,
            "cpu_temperature_label": temp_label,
            "disk_root_usage_percent": disk_percent,
            "disk_root_total_bytes": disk_total,
            "disk_root_used_bytes": disk_used,
            "disk_root_available_bytes": disk_available,
            "load_1m": loads[0], "load_5m": loads[1], "load_15m": loads[2],
            "uptime_seconds": uptime_seconds(),
            "boot_id": boot_id(),
        }


class NonceCapacityError(Exception):
    """The bounded challenge store is full; never evict live challenges."""


class Nonces:
    def __init__(self, *, max_pending: int = MAX_PENDING_NONCES, ttl: float = 30.0):
        self.lock = threading.Lock()
        self.tokens: dict[str, float] = {}
        self.max_pending = max_pending
        self.ttl = ttl

    def issue(self) -> str:
        with self.lock:
            now = time.monotonic()
            # Expire lazily, without invalidating any still-live challenge.
            self.tokens = {k: exp for k, exp in self.tokens.items() if exp > now}
            if len(self.tokens) >= self.max_pending:
                raise NonceCapacityError("challenge capacity reached")
            token = secrets.token_hex(24)
            self.tokens[token] = now + self.ttl
            return token

    def consume(self, token: str) -> bool:
        with self.lock:
            deadline = self.tokens.pop(token, 0)
        return bool(deadline > time.monotonic())


class ChallengeRateLimiter:
    """Small bounded fixed-window limiter; independent of unauthenticated input.

    The per-IP limit covers ordinary abuse, and the global limit prevents an
    attacker with multiple addresses from unbounded challenge allocation.
    """
    def __init__(self, per_ip: int = CHALLENGE_LIMIT_PER_IP,
                 global_limit: int = CHALLENGE_LIMIT_GLOBAL,
                 window: float = 60.0, max_clients: int = 256):
        self.lock = threading.Lock()
        self.per_ip = per_ip
        self.global_limit = global_limit
        self.window = window
        self.max_clients = max_clients
        self.clients: dict[str, tuple[float, int]] = {}
        self.global_since = time.monotonic()
        self.global_count = 0

    def permit(self, ip: str) -> bool:
        now = time.monotonic()
        with self.lock:
            if now - self.global_since >= self.window:
                self.global_since, self.global_count = now, 0
                self.clients.clear()
            since, count = self.clients.get(ip, (now, 0))
            if now - since >= self.window:
                since, count = now, 0
            if self.global_count >= self.global_limit or count >= self.per_ip:
                return False
            if ip not in self.clients and len(self.clients) >= self.max_clients:
                # Reject new addresses instead of dropping limits for others.
                return False
            self.clients[ip] = (since, count + 1)
            self.global_count += 1
            return True


class HeaderBudgetReader:
    """Enforce per-request HTTP header byte and elapsed-time budgets.

    The reader checks the deadline between reads and limits socket inactivity.
    Handler's independent timer interrupts a blocked BufferedReader.readline(),
    so a peer cannot extend the absolute deadline by drip-feeding bytes.
    """
    def __init__(self, reader, conn: socket.socket, *, io_timeout: float,
                 max_bytes: int = MAX_HTTP_HEADER_BYTES,
                 deadline_seconds: float = MAX_HTTP_HEADER_SECONDS):
        self.reader = reader
        self.conn = conn
        self.io_timeout = io_timeout
        self.max_bytes = max_bytes
        self.deadline_seconds = deadline_seconds
        self.begin_request()

    def begin_request(self) -> None:
        """Reset the budgets before reading one request line and its headers."""
        self.used = 0
        self.deadline = time.monotonic() + self.deadline_seconds

    def readline(self, limit: int = -1) -> bytes:
        remaining = self.deadline - time.monotonic()
        if remaining <= 0 or self.used >= self.max_bytes:
            raise TimeoutError('HTTP header time or size budget exceeded')
        self.conn.settimeout(min(self.io_timeout, remaining))
        allowance = self.max_bytes - self.used + 1
        bound = min(allowance, limit) if limit >= 0 else allowance
        data = self.reader.readline(bound)
        self.used += len(data)
        if self.used > self.max_bytes:
            raise TimeoutError('HTTP header byte budget exceeded')
        return data

    def __getattr__(self, name):
        return getattr(self.reader, name)


class BoundedHTTPServer(ThreadingHTTPServer):
    """Bound accepted connections, request parsing time and active handlers.

    Excess clients are closed by the accept loop *without* spawning threads.
    A source address can hold at most four of the twelve default handler slots;
    neither the port nor client-provided headers affect the source identity.
    This is a resource bound, not authentication or a distributed DoS defense.
    """
    daemon_threads = True
    block_on_close = False
    request_queue_size = 16
    allow_reuse_address = True

    def __init__(self, server_address, request_handler_class,
                 max_clients: int = MAX_CONCURRENT_CLIENTS,
                 io_timeout: float = CLIENT_IO_TIMEOUT_SECONDS,
                 header_timeout: float = MAX_HTTP_HEADER_SECONDS):
        self._slots = threading.BoundedSemaphore(max_clients)
        self._client_lock = threading.Lock()
        self._active_by_source: dict[str, int] = {}
        self.io_timeout = io_timeout
        self.header_timeout = header_timeout
        super().__init__(server_address, request_handler_class)

    def server_bind(self):
        # HTTPServer.server_bind would call socket.getfqdn() after binding,
        # before listen(). Keep TCPServer's socket options and bind semantics,
        # but populate the HTTPServer attributes without a reverse lookup.
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]

    def get_request(self):
        sock, addr = super().get_request()
        sock.settimeout(self.io_timeout)
        return sock, addr

    def _admit_client(self, source: str) -> bool:
        with self._client_lock:
            count = self._active_by_source.get(source, 0)
            if count >= MAX_CONCURRENT_CLIENTS_PER_SOURCE:
                return False
            if not self._slots.acquire(blocking=False):
                return False
            self._active_by_source[source] = count + 1
            return True

    def _release_client(self, source: str) -> None:
        with self._client_lock:
            count = self._active_by_source[source]
            if count == 1:
                del self._active_by_source[source]
            else:
                self._active_by_source[source] = count - 1
            self._slots.release()

    def process_request(self, request, client_address):
        source = client_address[0]
        if not self._admit_client(source):
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except BaseException:
            self._release_client(source)
            raise

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self._release_client(client_address[0])


def signature(secret_hex: str, path: str, nonce: str) -> str:
    data = f"POST\n{path}\n{nonce}\n".encode("ascii")
    return hmac.new(bytes.fromhex(secret_hex), data, hashlib.sha256).hexdigest()


class SuspendRefused(RuntimeError):
    """Definite refusal before native dispatch."""


class SuspendOutcomeUnknown(RuntimeError):
    """Native submission may have occurred; never retry automatically."""


class SuspendHelperUnavailable(OSError):
    """Local request definitely not submitted or explicitly denied."""


def _bounded_helper_exchange(sockpath, payload, deadline, limit):
    def remaining():
        left = (deadline - suspend_clock_ns()) / 1e9
        if left <= 0:
            raise TimeoutError("helper deadline")
        return left

    response = bytearray()
    sending = False
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as conn:
            conn.settimeout(remaining())
            conn.connect(sockpath)
            conn.settimeout(remaining())
            # sendall can fail after a partial or complete write. From
            # this point a transport error is not proof of non-submission.
            sending = True
            conn.sendall(payload)
            while len(response) < limit and b"\n" not in response:
                conn.settimeout(remaining())
                chunk = conn.recv(limit - len(response))
                if not chunk:
                    break
                response.extend(chunk)
            remaining()
    except OSError as exc:
        if not sending:
            raise SuspendHelperUnavailable("power helper unavailable") from exc
        raise
    return bytes(response)


def request_suspend(sockpath, timeout=3.5):
    try:
        now = suspend_clock_ns()
    except (OSError, ValueError) as exc:
        raise SuspendRefused("suspend clock unavailable") from exc
    # Reserve time for returning the helper's response. A caller-supplied
    # shorter timeout must not extend the native dispatch lifetime.
    budget = min(SUSPEND_CLIENT_BUDGET, timeout)
    lifetime = min(SUSPEND_LIFETIME_NS, int((budget - 0.2) * 1e9))
    if lifetime <= 0:
        raise SuspendRefused("insufficient suspend lifetime")
    deadline = now + lifetime
    frame = SUSPEND_REQUEST_PREFIX + str(deadline).encode("ascii") + b"\n"
    try:
        response = _bounded_helper_exchange(
            sockpath, frame, now + int(budget * 1e9), 32)
    except SuspendHelperUnavailable:
        raise
    except OSError as exc:
        # Once writing begins, transport failure cannot prove non-submission.
        raise SuspendOutcomeUnknown("suspend outcome unknown") from exc
    if response == b"DENIED\n":
        raise SuspendHelperUnavailable("power helper unavailable")
    if response == b"REFUSED\n":
        raise SuspendRefused("suspend unavailable")
    if response != b"OK\n":
        raise SuspendOutcomeUnknown("suspend outcome unknown")


def query_suspend_eligibility(sockpath):
    """Supported, unsupported, ineligible (VM), or inconclusive unknown."""
    try:
        raw = _bounded_helper_exchange(sockpath, b"suspend-status\n",
                                       suspend_clock_ns() + 3_500_000_000, 256)
        if not raw.endswith(b"\n"):
            return "unknown"
        value = json.loads(raw)
        if (type(value) is not dict or
                set(value) != {"kernel", "virtualization", "logind",
                               "eligibility", "inhibitor_observation"} or
                value["kernel"] not in ("supported", "unsupported", "unknown") or
                value["virtualization"] not in ("none_detected", "detected", "unknown", "not_checked") or
                value["eligibility"] not in ("supported", "unsupported", "unknown") or
                value["logind"] not in ("yes", "no", "challenge", "na", "inhibited",
                                        "inhibitor-blocked", "challenge-inhibitor-blocked",
                                        "unknown", "not_checked") or
                value["inhibitor_observation"] not in ("clear", "blocked", "unknown", "not_checked")):
            return "unknown"
        if (value["kernel"] == "unsupported" or value["logind"] == "na" or
                value["eligibility"] == "unsupported"):
            return "unsupported"
        if value["virtualization"] == "detected":
            return "ineligible"
        if (value["kernel"] == "supported" and
                value["virtualization"] == "none_detected" and
                value["eligibility"] == "supported" and
                value["logind"] in ("yes", "inhibited", "inhibitor-blocked",
                                    "challenge-inhibitor-blocked") and
                value["inhibitor_observation"] in ("clear", "blocked")):
            return "supported"
        return "unknown"
    except (OSError, ValueError, TypeError, RecursionError):
        return "unknown"


HARDWARE_FEATURE = "hardware-capabilities-v1"


class HardwareObservation(NamedTuple):
    # Process-local observations; no arbitrary kernel strings on the wire.
    pi: str = "unknown"
    architecture: str | None = None
    architecture_state: str = "unknown"
    userspace_bits: int | None = None
    model: str | None = None


def hardware_observation(raw, previous):
    pi = raw.get("pi")
    # Positive Pi identification is sticky within this agent process;
    # neither missing evidence nor a later label can restore WOL.
    if previous.pi == "pi" or pi == "pi":
        pi = "pi"
    elif pi not in ("absent", "non_pi"):
        pi = previous.pi
    architecture = raw.get("architecture")
    target_state = raw.get("architecture_state")
    if target_state not in ("supported", "unsupported", "unknown"):
        target_state = "unknown"
    if target_state != "supported" or architecture not in ("amd64", "arm64"):
        architecture = None
        if target_state == "supported":
            target_state = "unknown"
    bits = raw.get("userspace_bits")
    if type(bits) is not int or bits not in (32, 64):
        bits = None
    model = raw.get("model")
    if (type(model) is not str or not 1 <= len(model) < MODEL_LIMIT or
            not all(32 <= ord(c) <= 126 for c in model) or model.strip() != model):
        model = None
    return HardwareObservation(pi, architecture, target_state, bits, model)


class CapabilitySnapshot(NamedTuple):
    eligibility: str = "unknown"
    expires: int = 0
    hardware: HardwareObservation = HardwareObservation()


def effective_suspend(snapshot):
    if snapshot.hardware.pi == "pi":
        return "unsupported"
    if snapshot.eligibility != "supported":
        return snapshot.eligibility
    try:
        if suspend_clock_ns() < snapshot.expires:
            return "supported"
    except (OSError, ValueError):
        pass
    return "unknown"


class SuspendCapabilitySampler:
    """Single background worker; HTTP reads only an immutable cached tuple."""
    REFRESH_SECONDS = 30
    TTL_NS = 75_000_000_000

    def __init__(self, sockpath, enabled):
        self.sockpath = sockpath
        self.enabled = enabled
        self._stop = threading.Event()
        self._worker = None
        self._snapshot = CapabilitySnapshot()

    def available(self):
        return self.enabled and effective_suspend(self._snapshot) == "supported"

    def info_view(self):
        # One immutable snapshot and one expiry evaluation for both the
        # presentation field and the action list; no probes in HTTP.
        snapshot = self._snapshot
        observed = snapshot.hardware
        suspend = effective_suspend(snapshot)
        fields = {"architecture_state": observed.architecture_state,
                  "wake_on_lan": "unsupported" if observed.pi == "pi" else "unknown",
                  "suspend": suspend}
        if observed.architecture is not None:
            fields["architecture"] = observed.architecture
        if observed.userspace_bits is not None:
            fields["userspace_bits"] = observed.userspace_bits
        if observed.model is not None:
            fields["model"] = observed.model
        # Until a compatible/non-Pi observation exists, withhold network
        # targets rather than accidentally publishing a Pi MAC at startup.
        return fields, observed.pi in ("absent", "non_pi"), self.enabled and suspend == "supported"

    def _sample(self, first=False, hardware_only=False):
        previous = self._snapshot
        observed = previous.hardware
        decision = "unknown"
        try:
            raw = probe_hardware()
            observed = hardware_observation(raw, observed)
            kernel = "unsupported" if observed.pi == "pi" else raw["suspend"]
            # Publish static observations before potentially slow policy
            # queries. A definite local denial revokes the lease in the
            # same atomic assignment; otherwise preserve its original expiry.
            if kernel == "unsupported":
                decision = "unsupported"
                self._snapshot = CapabilitySnapshot("unsupported", 0, observed)
            elif not self.enabled and previous.eligibility == "supported":
                self._snapshot = CapabilitySnapshot("unknown", 0, observed)
            else:
                self._snapshot = previous._replace(hardware=observed)
            if hardware_only:
                return
            if first:
                summary = {key: value for key, value in raw.items() if key != "model"}
                print("Computer Host hardware probe: " + json.dumps(summary, sort_keys=True), flush=True)
            policy = suspend_policy_observation(kernel)
            if first:
                print("Computer Host suspend policy probe: " + json.dumps(policy, sort_keys=True), flush=True)
            if kernel == "unsupported" or policy["logind"] == "na":
                decision = "unsupported"
            elif policy["virtualization"] == "detected":
                decision = "ineligible"
            elif (self.enabled and not self._stop.is_set() and kernel == "supported" and
                  policy["virtualization"] == "none_detected" and
                  policy["logind"] in ("yes", "no", "challenge", "inhibited",
                                       "inhibitor-blocked", "challenge-inhibitor-blocked")):
                decision = query_suspend_eligibility(self.sockpath)
        except Exception:
            if first:
                print("Computer Host hardware probe failed", flush=True)
            if hardware_only:
                # A failed local retry leaves the prior snapshot untouched.
                return
        if observed.pi == "pi" or decision == "unsupported":
            self._snapshot = CapabilitySnapshot("unsupported", 0, observed)
        elif not self.enabled or self._stop.is_set() or decision == "ineligible":
            # Opt-out and VM policy do not assert physical incapability.
            self._snapshot = CapabilitySnapshot("unknown", 0, observed)
        elif decision == "supported":
            try:
                self._snapshot = CapabilitySnapshot(
                    "supported", suspend_clock_ns() + self.TTL_NS, observed)
            except (OSError, ValueError):
                self._snapshot = CapabilitySnapshot("unknown", 0, observed)
        else:
            # Unknown cannot renew or resurrect a positive lease. Keep
            # the original expiry, even if static metadata is refreshed.
            self._snapshot = previous._replace(hardware=observed)

    def _run(self):
        self._sample(first=True)
        while self.enabled or self._snapshot.hardware.pi == "unknown":
            if self._stop.wait(self.REFRESH_SECONDS):
                break
            # Monitoring-only retries resolve an inconclusive device-tree
            # classification using bounded local observations only. No
            # policy subprocess or privileged status request after startup.
            self._sample(hardware_only=not self.enabled)

    def start(self):
        if self._worker is not None:
            raise RuntimeError("suspend collector already started")
        self._worker = threading.Thread(target=self._run, name="suspend-capability", daemon=True)
        self._worker.start()

    def close(self):
        self._stop.set()
        if self._worker is not None:
            self._worker.join(timeout=7)


def request_power(sockpath: str, action: str, timeout: float = 3.5) -> None:
    if action not in ALLOWED_ACTIONS:
        raise ValueError("invalid action")
    if action == "suspend":
        return request_suspend(sockpath, timeout)
    response = bytearray()
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.settimeout(timeout)
        s.connect(sockpath)
        s.sendall((action + "\n").encode("ascii"))
        # Unix stream sockets may split even a tiny reply across recv calls.
        while len(response) < 32 and b"\n" not in response:
            chunk = s.recv(32 - len(response))
            if not chunk:
                break
            response.extend(chunk)
    if bytes(response) != b"OK\n":
        raise RuntimeError("power helper rejected the request")


def envelope(identifier: str, **payload) -> dict:
    # Duplicate envelope keys are programming errors, not payload overrides.
    fields = {"protocol": PROTOCOL, "api_version": API_VERSION,
              "platform": PLATFORM, "id": identifier}
    if fields.keys() & payload.keys():
        raise ValueError("payload overlaps protocol envelope")
    return {**fields, **payload}


class AgentState:
    def __init__(self, identifier: str, secret: str, enable_power: bool,
                 helper_socket: str, interface: str | None, temperature_path: str | None):
        self.identifier = identifier
        self.secret = secret
        self.enable_power = enable_power
        self.helper_socket = helper_socket
        self.interface = interface
        self.nonces = Nonces()
        self.challenge_limits = ChallengeRateLimiter()
        self.metrics = MetricsSampler(temperature_path)
        self.suspend = SuspendCapabilitySampler(helper_socket, enable_power)

    def info(self) -> dict:
        hardware, advertise_wol, can_suspend = self.suspend.info_view()
        actions = ["reboot", "shutdown"] if self.enable_power else []
        if self.enable_power and can_suspend:
            actions.append("suspend")
        features = ["health", "metrics", HARDWARE_FEATURE]
        network = {}
        if advertise_wol:
            features.append("wol-metadata")
            network = network_details(self.interface or default_interface())
        if actions:
            features.append("power-control")
        return envelope(self.identifier, agent_version=VERSION,
                        hostname=socket.gethostname(), os=os_label(),
                        features=features, power_actions=actions,
                        hardware=hardware, **network)


def _dns_host_name(value: str) -> str | None:
    if value.endswith("."):
        value = value[:-1]
    if not 1 <= len(value) <= 253 or not value.isascii():
        return None
    for label in value.split("."):
        if (not 1 <= len(label) <= 63 or not label[0].isalnum()
                or not label[-1].isalnum()
                or any(not (c.isalnum() or c == "-") for c in label)):
            return None
    return value.lower()


def _valid_host_port(suffix: str) -> bool:
    return (2 <= len(suffix) <= 6 and suffix.startswith(":")
            and suffix[1:].isascii() and suffix[1:].isdigit()
            and 1 <= int(suffix[1:]) <= 65535)


class HostAuthority:
    """Exact local HTTP authority allowlist; never resolve a request's Host."""

    def __init__(self, local_names, aliases: str = ""):
        names = {"localhost"}
        for value in local_names:
            name = _dns_host_name(value)
            if name is None:
                continue
            short = name.split(".")[0]
            names.update((name, short, short + ".local"))
        if aliases.strip():
            entries = aliases.split(",")
            if len(entries) > 16:
                raise ValueError("At most 16 HTTP host aliases may be configured")
            for entry in entries:
                name = _dns_host_name(entry.strip())
                if name is None:
                    raise ValueError("Invalid HTTP host alias; use exact DNS names without ports")
                try:
                    ipaddress.IPv4Address(name)
                except ValueError:
                    names.add(name)
                else:
                    raise ValueError("Invalid HTTP host alias; use exact DNS names without ports")
        self.names = frozenset(names)

    @classmethod
    def for_local_machine(cls):
        # The configured kernel hostname is local and does not require DNS.
        # Other DNS names must be explicit aliases; startup must not wait
        # for a resolver or change the allowlist based on boot-time DNS.
        return cls([socket.gethostname()],
                   os.environ.get("LINUX_HOST_ALLOWED_HOST_ALIASES", ""))

    def allows(self, authority: str | None) -> bool:
        if not authority or len(authority) > 260:
            return False
        if authority.startswith("["):
            end = authority.find("]")
            if end < 0 or (authority[end + 1:] and not _valid_host_port(authority[end + 1:])):
                return False
            literal = authority[1:end]
            if any(c not in "0123456789abcdefABCDEF:." for c in literal):
                return False
            try:
                ipaddress.IPv6Address(literal)
                return True
            except ValueError:
                return False
        host, separator, port = authority.partition(":")
        if separator and not _valid_host_port(separator + port):
            return False
        try:
            ipaddress.IPv4Address(host)
            return True
        except ValueError:
            name = _dns_host_name(host)
            return name is not None and name in self.names


def make_handler(state: AgentState, host_authority: HostAuthority | None = None):
    authority = host_authority if host_authority is not None else HostAuthority.for_local_machine()

    class Handler(BaseHTTPRequestHandler):
        server_version = "LinuxHostAgent/" + VERSION
        sys_version = ""

        def setup(self):
            super().setup()
            self.header_timeout = getattr(self.server, "header_timeout", MAX_HTTP_HEADER_SECONDS)
            self.rfile = HeaderBudgetReader(
                self.rfile, self.connection,
                io_timeout=getattr(self.server, "io_timeout", CLIENT_IO_TIMEOUT_SECONDS),
                deadline_seconds=self.header_timeout,
            )
            self._header_deadline_lock = threading.Lock()
            self._header_read_complete = threading.Event()
            self._header_read_complete.set()
            self._header_deadline_expired = False
            self._header_deadline_timer = None

        def _begin_header_read(self):
            with self._header_deadline_lock:
                self._header_read_complete.clear()
                self._header_deadline_expired = False
                self.rfile.begin_request()
                timer = threading.Timer(self.header_timeout, self._expire_header_read)
                timer.daemon = True
                self._header_deadline_timer = timer
                timer.start()

        def _expire_header_read(self):
            with self._header_deadline_lock:
                if self._header_read_complete.is_set():
                    return
                self._header_deadline_expired = True
                # shutdown() interrupts a BufferedReader.readline() that is
                # still receiving bytes; a socket inactivity timeout alone
                # cannot enforce an absolute deadline against a slow drip.
                try:
                    self.connection.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass

        def _finish_header_read(self):
            with self._header_deadline_lock:
                # The timer thread can be scheduled late under load. Check
                # the clock here as well so a just-finished slow read cannot
                # win a race and cancel an already-expired deadline.
                if (not self._header_read_complete.is_set()
                        and time.monotonic() >= self.rfile.deadline):
                    self._header_deadline_expired = True
                    try:
                        self.connection.shutdown(socket.SHUT_RDWR)
                    except OSError:
                        pass
                self._header_read_complete.set()
                timer = self._header_deadline_timer
                self._header_deadline_timer = None
                if timer is not None:
                    timer.cancel()

        def handle_one_request(self):
            self._begin_header_read()
            try:
                return super().handle_one_request()
            except OSError:
                # Only suppress socket failures while the request line or
                # headers are still being read. Preserve unexpected OSErrors
                # from endpoint processing for normal server error handling.
                if self._header_read_complete.is_set() and not self._header_deadline_expired:
                    raise
                self.close_connection = True
                return
            finally:
                self._finish_header_read()

        def parse_request(self):
            try:
                parsed = super().parse_request()
            except OSError:
                # A peer disconnect or deadline shutdown during header parsing
                # is connection-local and must not escape the handler thread.
                self.close_connection = True
                return False
            finally:
                # Stop the timer immediately after the headers are parsed,
                # before endpoint processing or response generation.
                self._finish_header_read()
            if not parsed or self._header_deadline_expired:
                return False
            hosts = self.headers.get_all("Host", [])
            if len(hosts) != 1 or not authority.allows(hosts[0]):
                self.close_connection = True
                self.reply({"error": "HTTP host not allowed"}, 421)
                return False
            return True

        def do_GET(self):
            if self.path == "/v2/info":
                return self.reply(state.info())
            if self.path == "/v2/health":
                return self.reply(envelope(state.identifier, status="running",
                                           boot_id=boot_id(), uptime_seconds=uptime_seconds()))
            if self.path == "/v2/metrics":
                return self.reply(envelope(state.identifier, **state.metrics.sample()))
            if self.path == "/v2/challenge":
                if not state.enable_power:
                    return self.reply({"error": "power control disabled"}, 403)
                if not state.challenge_limits.permit(self.client_address[0]):
                    return self.reply({"error": "challenge rate limit exceeded"}, 429)
                try:
                    nonce = state.nonces.issue()
                except NonceCapacityError:
                    return self.reply({"error": "challenge capacity reached"}, 429)
                return self.reply(envelope(state.identifier, nonce=nonce, expires_in=30))
            return self.reply({"error": "not found"}, 404)

        def do_POST(self):
            action = self.path.removeprefix("/v2/power/") if self.path.startswith("/v2/power/") else ""
            if action not in ALLOWED_ACTIONS or self.path != f"/v2/power/{action}":
                return self.reply({"error": "not found"}, 404)
            if not state.enable_power:
                return self.reply({"error": "power control disabled"}, 403)
            # Do not accept POST bodies; prevents ambiguity about signed data.
            if self.headers.get("Transfer-Encoding") or self.headers.get("Content-Length", "0") != "0":
                return self.reply({"error": "request body not allowed"}, 400)
            nonce = self.headers.get("X-ComputerHost-Nonce", "")
            provided = self.headers.get("X-ComputerHost-Signature", "")
            if (len(nonce) != 48 or len(provided) != 64 or
                    not all(c in "0123456789abcdefABCDEF" for c in nonce + provided)):
                return self.reply({"error": "unauthorized"}, 401)
            expected = signature(state.secret, self.path, nonce)
            # A bad guess must not consume another client's valid challenge.
            if not hmac.compare_digest(provided.lower(), expected) or not state.nonces.consume(nonce):
                return self.reply({"error": "unauthorized"}, 401)
            if action == "suspend" and not state.suspend.available():
                return self.reply({"error": "suspend unavailable"}, 409)
            try:
                request_power(state.helper_socket, action)
            except SuspendRefused:
                return self.reply({"error": "suspend unavailable"}, 409)
            except SuspendOutcomeUnknown:
                return self.reply({"error": "suspend outcome unknown"}, 503)
            except (OSError, ValueError, RuntimeError) as exc:
                return self.reply({"error": "power helper unavailable"}, 503)
            return self.reply(envelope(state.identifier, accepted=True, action=action), 202)

        def reply(self, obj: dict, code: int = 200):
            encoded = json.dumps(obj, separators=(",", ":"), ensure_ascii=True).encode("utf-8")
            if len(encoded) > MAX_REPLY_BYTES:
                encoded = b'{"error":"response too large"}'
                code = 500
            try:
                self.send_response(code)
                self.send_header("Content-Type", "application/json; charset=utf-8")
                self.send_header("Content-Length", str(len(encoded)))
                self.send_header("Cache-Control", "no-store")
                self.send_header("X-Content-Type-Options", "nosniff")
                self.send_header("Connection", "close")
                if code == 429:
                    self.send_header("Retry-After", "30")
                self.end_headers()
                self.wfile.write(encoded)
            except (ConnectionError, BrokenPipeError, OSError):
                pass

        def log_message(self, fmt, *args):
            # Never copy attacker-controlled paths or header contents to the journal.
            return

    return Handler


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="Linux Host Agent (SmartThings)")
    parser.add_argument("--bind", default="0.0.0.0")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--state-dir", type=Path, default=state_dir())
    parser.add_argument("--wol-interface", default=os.environ.get("LINUX_HOST_WOL_INTERFACE") or None)
    parser.add_argument("--temperature-path", default=None)
    # Only an exact opt-in enables power. The historical explicit CLI flag
    # remains supported (including when restoring an older service unit).
    parser.add_argument("--enable-power-control", action="store_true",
                        default=os.environ.get("LINUX_HOST_ENABLE_POWER") == "1")
    parser.add_argument("--helper-socket", default="/run/linux-host-agent/power.sock")
    opts = parser.parse_args(argv)
    if not 1 <= opts.port <= 65535:
        parser.error("port must be 1..65535")
    identifier = installation_id(opts.state_dir / "installation-id")
    secret = control_secret(opts.state_dir / "control-token")
    state = AgentState(identifier, secret, opts.enable_power_control,
                       opts.helper_socket, opts.wol_interface,
                       opts.temperature_path)
    server = BoundedHTTPServer((opts.bind, opts.port), make_handler(state))
    print(f"Linux Host Agent {VERSION} ID={identifier} listening on {opts.bind}:{opts.port}", flush=True)
    # Keep optional probes off the HTTP startup path. The local worker is
    # also used for monitoring-only startup diagnostics, but never activates
    # the root helper unless power is enabled and stable evidence permits.
    sampler = SuspendCapabilitySampler(opts.helper_socket, opts.enable_power_control)
    state.suspend = sampler
    try:
        state.metrics.start()
        sampler.start()
        server.serve_forever(poll_interval=0.5)
    except KeyboardInterrupt:
        pass
    finally:
        sampler.close()
        state.metrics.close()
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
