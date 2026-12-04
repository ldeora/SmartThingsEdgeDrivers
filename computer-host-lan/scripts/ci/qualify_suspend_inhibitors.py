#!/usr/bin/env python3
"""Read-only logind inhibitor experiment on disposable hosted CI VMs only.

Never request suspend, reboot, shutdown, Wake-on-LAN, or start a power target.
Temporary inhibitor locks are owned by this experiment and released via
stdin EOF, with a self-expiring holder as a fallback. No raw inhibitor
descriptions, PIDs, UIDs, or D-Bus output are logged.
"""
import json
import os
import re
import subprocess
import sys
import time
import uuid

ENV = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"}
MANAGER = ("org.freedesktop.login1", "/org/freedesktop/login1",
           "org.freedesktop.login1.Manager")
BUS = ("/usr/bin/busctl", "--system", "--auto-start=no",
       "--allow-interactive-authorization=no", "--timeout=2s", "--no-pager")
ROOT = ("/usr/bin/sudo", "-n", "--")
AGENT = ("/usr/bin/sudo", "-n", "-u", "linuxhost", "--")
VALUES = frozenset(("yes", "no", "challenge", "na", "inhibited",
                    "inhibitor-blocked", "challenge-inhibitor-blocked"))
MODES = ("block", "block-weak", "delay")
HOLDER_SECONDS = 40
HOLDER = ("import select; select.select([0], [], [], " +
          str(HOLDER_SECONDS) + ")")
STATUS_CLIENT = """
import json, socket
with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as conn:
    conn.settimeout(8)
    conn.connect('/run/linux-host-agent/power.sock')
    conn.sendall(b'suspend-status\\n')
    data = b''
    while len(data) < 256 and not data.endswith(b'\\n'):
        chunk = conn.recv(256 - len(data))
        if not chunk:
            break
        data += chunk
assert data.endswith(b'\\n')
print(json.dumps(json.loads(data), sort_keys=True))
"""


class QualificationError(RuntimeError):
    pass


def require(condition, message):
    if not condition:
        raise QualificationError(message)


def command(args, *, timeout=4):
    result = subprocess.run(args, check=True, timeout=timeout,
                            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                            stderr=subprocess.DEVNULL, env=ENV, close_fds=True)
    require(len(result.stdout) <= 65536, "oversized qualification response")
    return result.stdout


def parse_inhibitors(raw):
    """Validate busctl's typed JSON representation of a(ssssuu)."""
    try:
        envelope = json.loads(raw)
        if (type(envelope) is not dict or set(envelope) != {"type", "data"} or
                envelope["type"] != "a(ssssuu)" or
                type(envelope["data"]) is not list or len(envelope["data"]) != 1):
            raise ValueError
        rows = envelope["data"][0]
        if type(rows) is not list or len(rows) > 1024:
            raise ValueError
        for row in rows:
            if (type(row) is not list or len(row) != 6 or
                    any(type(v) is not str for v in row[:4]) or
                    any(type(v) is not int or not 0 <= v <= 0xffffffff
                        for v in row[4:])):
                raise ValueError
        return rows
    except (ValueError, TypeError, KeyError, UnicodeError, RecursionError):
        raise QualificationError("malformed ListInhibitors response") from None


def inhibitor_rows():
    return parse_inhibitors(command(
        ROOT + BUS + ("--json=short", "call") + MANAGER + ("ListInhibitors",)))


def fixture_present(rows, marker, mode, what):
    matches = [row for row in rows if row[1] == marker]
    if not matches:
        return False
    require(len(matches) == 1, "duplicate experiment inhibitor")
    row = matches[0]
    require(row[2] == "Computer Host LAN CI qualification" and
            row[3] == mode and set(row[0].split(":")) == set(what.split(":"))
            and row[4] == 0, "experiment inhibitor mismatch")
    return True


def sleep_modes(rows):
    return {mode: any("sleep" in row[0].split(":") and row[3] == mode
                      for row in rows) for mode in MODES}


def parse_string(raw, *, values=None):
    match = re.fullmatch(rb's "([a-z0-9_:\-]*)"\n?', raw)
    require(match is not None, "malformed logind string response")
    value = match.group(1).decode("ascii")
    require(values is None or value in values, "unknown logind capability response")
    return value


def can_suspend(caller):
    return parse_string(command(caller + BUS + ("call",) + MANAGER +
                                ("CanSuspend",)), values=VALUES)


def inhibitor_properties(version):
    names = {"block": "BlockInhibited", "delay": "DelayInhibited"}
    if version >= 257:
        names["block-weak"] = "BlockWeakInhibited"
    result = {mode: "not_available" for mode in MODES}
    for mode, name in names.items():
        raw = command(ROOT + BUS + ("get-property",) + MANAGER + (name,))
        value = parse_string(raw)
        result[mode] = "sleep" in value.split(":")
    return result


def helper_status():
    status = json.loads(command(AGENT + ("/usr/bin/python3", "-I", "-S", "-B",
                                          "-c", STATUS_CLIENT), timeout=10))
    require(type(status) is dict and
            set(status) == {"kernel", "virtualization", "logind", "eligibility", "inhibitor_observation"},
            "unexpected root helper status structure")
    require(status["kernel"] in ("supported", "unsupported", "unknown") and
            status["virtualization"] in ("detected", "not_checked") and
            status["logind"] in VALUES | {"not_checked"} and
            status["eligibility"] in ("unsupported", "unknown") and
            status["inhibitor_observation"] in ("blocked", "clear", "not_checked"),
            "hosted VM root helper returned unexpected evidence")
    if status["kernel"] == "unsupported":
        require(status["virtualization"] == "not_checked" and
                status["logind"] == "not_checked", "inconsistent skipped probe")
    else:
        require(status["virtualization"] == "detected" and status["logind"] in VALUES,
                "root helper did not reach logind in hosted VM")
    return status


def sample(version, *, marker=None, mode=None, what=None):
    before = inhibitor_rows()
    if marker is not None:
        require(fixture_present(before, marker, mode, what),
                "inhibitor absent before sampling")
    root = can_suspend(ROOT)
    agent = can_suspend(AGENT)
    helper = helper_status()
    properties = inhibitor_properties(version)
    after = inhibitor_rows()
    if marker is not None:
        require(fixture_present(after, marker, mode, what),
                "inhibitor expired during sampling")
        require(properties[mode] is True, "held sleep inhibitor missing from property")
        if helper["kernel"] == "supported" and mode in ("block", "block-weak"):
            require(helper["inhibitor_observation"] == "blocked",
                    "actual root helper failed to observe held blocker")
    return {"root": root, "linuxhost": agent, "helper": helper,
            "sleep_locks_before": sleep_modes(before),
            "sleep_locks_after": sleep_modes(after),
            "properties": properties}


def wait_for_fixture(marker, mode, what, *, present, holder=None):
    deadline = time.monotonic() + 6
    while time.monotonic() < deadline:
        if fixture_present(inhibitor_rows(), marker, mode, what) == present:
            return
        if holder is not None and holder.poll() is not None:
            raise QualificationError("inhibitor holder exited before acquisition")
        time.sleep(0.1)
    raise QualificationError("inhibitor acquisition or removal not observed")


def exercise(version, mode, what):
    marker = "CHL-CI-" + uuid.uuid4().hex
    require(not fixture_present(inhibitor_rows(), marker, mode, what),
            "unexpected preexisting experiment inhibitor")
    holder = subprocess.Popen(
        ROOT + ("/usr/bin/timeout", "--signal=TERM", "--kill-after=3s", "50s",
                "/usr/bin/systemd-inhibit", "--what=" + what, "--mode=" + mode,
                "--who=" + marker, "--why=Computer Host LAN CI qualification",
                "--", "/usr/bin/python3", "-I", "-S", "-B", "-c", HOLDER),
        stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        env=ENV, close_fds=True)
    try:
        wait_for_fixture(marker, mode, what, present=True, holder=holder)
        evidence = sample(version, marker=marker, mode=mode, what=what)
        require(holder.poll() is None, "inhibitor holder exited during sampling")
        print("INHIBITOR_HELD " + json.dumps(
            {"version": version, "mode": mode, "what": what, **evidence},
            sort_keys=True), flush=True)
    finally:
        # EOF releases the holder promptly; the child self-expires even
        # if the sudo relay or runner is interrupted. Never kill unrelated
        # processes or release another application's inhibitor.
        holder.stdin.close()
        try:
            code = holder.wait(timeout=56)
        except subprocess.TimeoutExpired:
            raise QualificationError("inhibitor holder did not exit") from None
        finally:
            wait_for_fixture(marker, mode, what, present=False)
        require(code == 0, "inhibitor holder failed")
    print("INHIBITOR_RELEASED " + json.dumps(
        {"version": version, "mode": mode, **sample(version)}, sort_keys=True),
        flush=True)


def main():
    require(os.environ.get("GITHUB_ACTIONS") == "true" and
            os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted" and
            os.geteuid() != 0 and os.path.isdir("/run/systemd/system"),
            "qualification is restricted to disposable hosted systemd VMs")
    require(command(("/usr/bin/systemd-detect-virt",)).strip() not in (b"", b"none"),
            "virtualization not confirmed")
    version_line = command(("/usr/bin/systemctl", "--version")).splitlines()[0]
    match = re.match(rb"systemd ([0-9]+)(?:\s|$)", version_line)
    require(match is not None, "cannot determine systemd version")
    version = int(match.group(1))
    print("INHIBITOR_BASELINE " + json.dumps(
        {"version": version, "arch": os.uname().machine, **sample(version)},
        sort_keys=True), flush=True)
    exercise(version, "block", "sleep:idle")
    if version >= 257:
        exercise(version, "block-weak", "sleep")
    else:
        print("INHIBITOR_SKIP " + json.dumps(
            {"version": version, "mode": "block-weak", "reason": "pre-257 interface"}),
            flush=True)
    exercise(version, "delay", "sleep")
    require(command(("/usr/bin/systemctl", "is-active",
                     "linux-host-agent-power.service")).strip() == b"active",
            "root helper service not active")
    require(command(("/usr/bin/systemctl", "show", "-p", "User", "--value",
                     "linux-host-agent-power.service")).strip() == b"root",
            "unexpected helper user")
    for property_name, expected in (("ProtectKernelTunables", b"yes"),
                                    ("NoNewPrivileges", b"yes"),
                                    ("ProtectSystem", b"strict")):
        require(command(("/usr/bin/systemctl", "show", "-p", property_name,
                         "--value", "linux-host-agent-power.service")).strip() == expected,
                "unexpected root helper sandbox configuration")
    print("PASS read-only sleep inhibitor qualification and verified cleanup", flush=True)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except QualificationError as exc:
        print("FAIL inhibitor qualification: " + str(exc), file=sys.stderr)
        sys.exit(1)
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        # Do not expose subprocess arguments or untrusted D-Bus response text.
        print("FAIL inhibitor qualification: " + type(exc).__name__, file=sys.stderr)
        sys.exit(1)
