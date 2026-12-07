"""Private hub qualification only: real Linux agent with synthetic Pi evidence.

Run unprivileged from trusted checked-out agent source. Never install a
service or use a production state directory. No real power or WOL target.
This is not a physical Pi test or a release artifact.
"""
import argparse
from contextlib import contextmanager
from dataclasses import dataclass
import fcntl
import importlib.util
import ipaddress
import os
from pathlib import Path
import stat
import sys
import uuid

PORT = 8766
NAME = "Pi migration stand-in"
ROOT = Path.home() / ".local" / "state" / "computer-host-lan-pi-standin"


@dataclass(frozen=True)
class Fixture:
    root: Path
    port: int
    name: str


MIGRATION_FIXTURE = Fixture(ROOT, PORT, NAME)
FRESH_FIXTURE = Fixture(ROOT.with_name("computer-host-lan-pi-fresh-standin"),
                        8767, "Pi fresh stand-in")
FIXTURES = {"migration": MIGRATION_FIXTURE, "fresh": FRESH_FIXTURE}


def private_directory(path):
    if path.is_symlink():
        raise RuntimeError("stand-in directory must not be a symlink")
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    metadata = path.lstat()
    if (not stat.S_ISDIR(metadata.st_mode) or metadata.st_uid != os.getuid()
            or metadata.st_mode & 0o077):
        raise RuntimeError("stand-in directory must be private and user-owned")
    return path


@contextmanager
def exclusive_run(root):
    path = root / "standin.lock"
    fd = os.open(path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    try:
        metadata = os.fstat(fd)
        if (not stat.S_ISREG(metadata.st_mode) or metadata.st_uid != os.getuid()
                or metadata.st_nlink != 1 or metadata.st_mode & 0o077):
            raise RuntimeError("stand-in lock must be a private single-link file")
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as exc:
            raise RuntimeError("another stand-in instance is running") from exc
        yield
    finally:
        os.close(fd)


def synthetic_tree(root):
    directory = private_directory(root / "dt")
    for name, value in {
        "compatible": b"raspberrypi,4-model-b\0brcm,bcm2711\0",
        "model": b"Raspberry Pi 4 Model B\0",
    }.items():
        path = directory / name
        # The fixture is fixed. Never replace a symlink or an unrelated file.
        try:
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        except FileExistsError:
            metadata = path.lstat()
            if (not stat.S_ISREG(metadata.st_mode) or metadata.st_uid != os.getuid()
                    or metadata.st_nlink != 1 or metadata.st_mode & 0o077
                    or metadata.st_size != len(value) or path.read_bytes() != value):
                raise RuntimeError("unexpected synthetic device-tree fixture")
        else:
            with os.fdopen(fd, "wb") as stream:
                stream.write(value)
    return directory


def refuse_power(*_args, **_kwargs):
    raise RuntimeError("stand-in power dispatch is disabled")


def read_peer_identity(path, *, allow_unreadable=False):
    """Read an existing identity without creating or changing peer state."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return None
    except PermissionError:
        if allow_unreadable:
            return None
        raise
    with os.fdopen(fd, "rb") as stream:
        if not stat.S_ISREG(os.fstat(stream.fileno()).st_mode):
            raise RuntimeError("peer installation identity must be a regular file")
        value = stream.read(128).decode("ascii").strip()
    if str(uuid.UUID(value)) != value:
        raise RuntimeError("invalid peer installation identity")
    return value


def guard_fresh_identity(agent):
    # The real agent invokes installation_id before constructing its HTTP
    # server. Check the actual persisted/generated value, not a prediction.
    original = agent.installation_id

    def checked(path):
        identifier = original(path)
        peers = (
            (MIGRATION_FIXTURE.root / "state" / "installation-id", False),
            (Path("/var/lib/linux-host-agent/installation-id"), True),
            (Path.home() / ".local/state/linux-host-agent/installation-id", True),
        )
        for peer, allow_unreadable in peers:
            if read_peer_identity(peer, allow_unreadable=allow_unreadable) == identifier:
                raise RuntimeError("fresh fixture installation identity collides with existing agent")
        return identifier

    agent.installation_id = checked


def configure(agent, mode, dt, *, name=NAME):
    """Apply process-local restrictions; never change installed agent files."""
    marked = hasattr(agent, "DT_ROOTS") and hasattr(agent, "HARDWARE_FEATURE")
    if marked != (mode == "marked"):
        raise RuntimeError("selected checkout does not match legacy/marked mode")
    if marked:
        agent.DT_ROOTS = (str(dt),)
    # Legacy agents normally report this machine's MAC and broadcast even
    # when HTTP power is disabled. Preserve the legacy feature marker but
    # remove all actual targets; this is intentionally a modified wire fixture.
    agent.default_interface = lambda: None
    agent.network_details = lambda _interface: {
        "wol_mac": None, "wol_broadcast": None, "wol_interface": None,
    }
    agent.request_power = refuse_power
    original = agent.AgentState.info

    def safe_info(self):
        info = original(self)
        if self.enable_power or info.get("power_actions") != []:
            raise RuntimeError("stand-in unexpectedly enabled power")
        if "power-control" in info.get("features", []):
            raise RuntimeError("stand-in advertised power control")
        if any(value is not None for key, value in info.items() if key.startswith("wol_")):
            raise RuntimeError("stand-in advertised a real WOL target")
        info["hostname"] = name
        return info

    agent.AgentState.info = safe_info


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--agent-tree", required=True, type=Path,
                        help="trusted repository checkout (legacy tag or marked development)")
    parser.add_argument("--mode", choices=("legacy", "marked"), required=True)
    parser.add_argument("--fixture", choices=tuple(FIXTURES), default="migration",
                        help="fixed separate fresh marked fixture or original migration fixture")
    parser.add_argument("--bind", default="127.0.0.1",
                        help="explicit local IPv4 address on trusted LAN; default loopback")
    opts = parser.parse_args(argv)
    if opts.fixture == "fresh" and opts.mode != "marked":
        parser.error("fresh fixture requires marked mode")
    fixture = FIXTURES[opts.fixture]
    if os.getuid() == 0 or os.geteuid() == 0:
        parser.error("run without root/sudo")
    try:
        address = ipaddress.IPv4Address(opts.bind)
    except ValueError:
        parser.error("bind must be an IPv4 address")
    if address.is_unspecified or address.is_multicast or address.is_reserved:
        parser.error("choose loopback or one explicit trusted LAN IPv4 address")
    source = opts.agent_tree.resolve() / "computer-host-lan/agent/linux_host_agent.py"
    if not source.is_file() or source.is_symlink():
        parser.error("trusted checkout does not contain the regular Linux agent source")
    os.umask(0o077)
    root = private_directory(fixture.root)
    with exclusive_run(root):
        return run(opts, source, address, root, fixture=fixture)


def run(opts, source, address, root, *, fixture=MIGRATION_FIXTURE):
    state = private_directory(root / "state")
    # Refuse alias/hard-link state to any other agent and refuse a real helper.
    for name in ("installation-id", "control-token"):
        path = state / name
        if path.is_symlink():
            raise RuntimeError("stand-in state cannot be a symlink")
        if path.exists():
            metadata = path.lstat()
            if (not stat.S_ISREG(metadata.st_mode) or metadata.st_uid != os.getuid()
                    or metadata.st_nlink != 1 or metadata.st_mode & 0o077):
                raise RuntimeError("stand-in state must be a private single-link file")
    helper = root / "never-create-power.sock"
    if helper.exists() or helper.is_symlink():
        raise RuntimeError("stand-in helper socket must not exist")
    dt = synthetic_tree(root)
    os.environ.pop("LINUX_HOST_ENABLE_POWER", None)
    os.environ.pop("LINUX_HOST_WOL_INTERFACE", None)
    # Fixed import and invocation, no passthrough arguments; cannot opt in
    # to power control using this launcher. Use only a trusted checkout.
    spec = importlib.util.spec_from_file_location("linux_host_agent_standin", source)
    agent = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = agent
    spec.loader.exec_module(agent)
    configure(agent, opts.mode, dt, name=fixture.name)
    if fixture.port == FRESH_FIXTURE.port:
        guard_fresh_identity(agent)
    print("Private stand-in: mode=" + opts.mode + ", source version=" + agent.VERSION,
          flush=True)
    return agent.main(["--bind", str(address), "--port", str(fixture.port),
                       "--state-dir", str(state), "--helper-socket", str(helper)])


if __name__ == "__main__":
    sys.exit(main())
