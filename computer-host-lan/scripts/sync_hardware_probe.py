#!/usr/bin/env python3
"""Developer-only synchronization of the reviewed shared probe source.

The installed helper is self-contained and never imports the agent as root.
The canonical region is the Linux agent source; this tool only copies the
marked region into the existing helper source, never into installed files.
Run sync_bundle.py afterwards to refresh the embedded copies.
"""
import argparse
from pathlib import Path
import sys

START = "# BEGIN SHARED READ-ONLY HARDWARE PROBE\n"
END = "# END SHARED READ-ONLY HARDWARE PROBE\n"


def bounds(text):
    if text.count(START) != 1 or text.count(END) != 1:
        raise ValueError("expected exactly one pair of probe region markers")
    first = text.index(START)
    last = text.index(END) + len(END)
    if first >= last - len(END):
        raise ValueError("invalid probe region order")
    return first, last


def synchronized(agent, helper):
    a, b = bounds(agent)
    c, d = bounds(helper)
    return helper[:c] + agent[a:b] + helper[d:]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write", action="store_true",
                        help="update the helper source; default is check only")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1] / "agent"
    agent_path, helper_path = root / "linux_host_agent.py", root / "power_helper.py"
    if any(p.is_symlink() or not p.is_file() for p in (agent_path, helper_path)):
        parser.error("expected regular source files")
    agent, helper = (p.read_text(encoding="utf-8") for p in (agent_path, helper_path))
    result = synchronized(agent, helper)
    if result == helper:
        print("Shared hardware probe is up to date.")
        return 0
    if not args.write:
        print("Shared hardware probe differs; run with --write.", file=sys.stderr)
        return 1
    helper_path.write_text(result, encoding="utf-8")
    print("Updated helper source; synchronize the embedded bundle next.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
