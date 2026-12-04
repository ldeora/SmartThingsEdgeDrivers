#!/usr/bin/env python3
"""Developer-only synchronization of the reviewed shared probe source.

The installed helper is self-contained and never imports the agent as root.
The canonical region is the Linux agent source; this tool only copies the
marked region into the existing helper source and its device-tree subset
into install_core.py, never into installed files.
Run sync_bundle.py afterwards to refresh the embedded copies.
"""
import argparse
from pathlib import Path
import sys

START = "# BEGIN SHARED READ-ONLY HARDWARE PROBE\n"
END = "# END SHARED READ-ONLY HARDWARE PROBE\n"
DT_START = "# BEGIN SHARED DEVICE-TREE PROBE\n"
DT_END = "# END SHARED DEVICE-TREE PROBE\n"


def bounds(text, start=START, end=END):
    if text.count(start) != 1 or text.count(end) != 1:
        raise ValueError("expected exactly one pair of probe region markers")
    first = text.index(start)
    last = text.index(end) + len(end)
    if first >= last - len(end):
        raise ValueError("invalid probe region order")
    return first, last


def synchronized(agent, helper):
    a, b = bounds(agent)
    c, d = bounds(helper)
    return helper[:c] + agent[a:b] + helper[d:]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write", action="store_true",
                        help="update generated source regions; default is check only")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    agent_path = root / "agent/linux_host_agent.py"
    helper_path = root / "agent/power_helper.py"
    installer_path = root / "scripts/install_core.py"
    if any(p.is_symlink() or not p.is_file() for p in (agent_path, helper_path, installer_path)):
        parser.error("expected regular source files")
    agent, helper, installer = (p.read_text(encoding="utf-8")
                                for p in (agent_path, helper_path, installer_path))
    a, b = bounds(agent, DT_START, DT_END)
    c, d = bounds(installer, DT_START, DT_END)
    results = ((helper_path, helper, synchronized(agent, helper)),
               (installer_path, installer, installer[:c] + agent[a:b] + installer[d:]))
    changed = [(path, updated) for path, old, updated in results if old != updated]
    if not changed:
        print("Shared hardware probes are up to date.")
        return 0
    if not args.write:
        print("Shared hardware probe differs; run with --write.", file=sys.stderr)
        return 1
    for path, updated in changed:
        path.write_text(updated, encoding="utf-8")
    print("Updated shared probe sources; synchronize the embedded bundle next.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
