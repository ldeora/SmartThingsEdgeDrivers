#!/usr/bin/env python3
"""Compare reviewed P100 account contracts to SmartThings CLI JSON readback."""
import difflib
import json
import sys
from pathlib import Path

NS = "oceancircle09600"
NAMES = {
    "aqaraP100Action", "aqaraP100Orientation", "aqaraP100Posture",
    "aqaraP100AdvancedMeasurements", "aqaraP100Configuration", "aqaraP100Diagnostics",
}


def load_json(path):
    def unique(pairs):
        obj = {}
        for key, value in pairs:
            if key in obj:
                raise ValueError(f"duplicate JSON key: {key}")
            obj[key] = value
        return obj
    return json.loads(Path(path).read_text(), object_pairs_hook=unique)


def load(path):
    value = load_json(path)
    if not isinstance(value, dict):
        raise ValueError("expected a JSON object")
    return value


def inventory_state(identity, rows):
    """Classify a successful, namespace-scoped CLI inventory; reject ambiguity."""
    if identity not in {f"{NS}.{name}" for name in NAMES}:
        raise ValueError("unexpected capability ID")
    if not isinstance(rows, list):
        raise ValueError("expected namespace inventory JSON array")
    seen = set()
    for row in rows:
        if not isinstance(row, dict):
            raise ValueError("invalid namespace inventory entry")
        name, version = row.get("id"), row.get("version")
        if (not isinstance(name, str) or not name.startswith(NS + ".")
                or not name[len(NS) + 1:] or row.get("namespace") != NS
                or type(version) is not int or version < 1):
            raise ValueError("invalid namespace inventory identity/version")
        key = (name, version)
        if key in seen:
            raise ValueError("duplicate namespace inventory identity/version")
        seen.add(key)
    if (identity, 1) in seen:
        return "present"
    if any(name == identity for name, _ in seen):
        raise ValueError(f"{identity}: existing ID has no version 1; refusing create")
    return "absent"


def preflight(root):
    root = Path(root)
    for folder in ("capabilities", "presentations"):
        files = {path.stem: path for path in (root / folder).glob("*.json")}
        if set(files) != NAMES:
            raise ValueError(f"unexpected {folder} inventory")
        for name, path in files.items():
            value = load(path)
            if folder == "capabilities":
                if set(value) != {"name", "attributes", "commands"}:
                    raise ValueError(f"unexpected definition keys: {name}")
                if not isinstance(value["attributes"], dict) or not isinstance(value["commands"], dict):
                    raise ValueError(f"invalid definition: {name}")
            elif value.get("id") != f"{NS}.{name}" or type(value.get("version")) is not int or value["version"] != 1:
                raise ValueError(f"unexpected presentation identity: {name}")


def mismatch(identity, kind, key, expected, actual):
    """Report a bounded, canonical JSON diff of the differing contract field."""
    before = json.dumps(expected[key], sort_keys=True, indent=2).splitlines() if key in expected else ["<missing>"]
    after = json.dumps(actual[key], sort_keys=True, indent=2).splitlines() if key in actual else ["<missing>"]
    diff = list(difflib.unified_diff(before, after, fromfile="reviewed", tofile="readback", lineterm=""))
    limit = 80
    if len(diff) > limit:
        diff = diff[:limit] + [f"... ({len(diff) - limit} further diff lines omitted)"]
    raise ValueError(f"{identity}: {kind} differs at {key}\n" + "\n".join(diff))


def compare(kind, identity, expected, actual):
    if identity not in {f"{NS}.{name}" for name in NAMES}:
        raise ValueError("unexpected capability ID")
    if kind == "definition":
        expected = dict(expected, id=identity, version=1)
        # Service metadata is not part of the create body. The reviewed package
        # capability is non-ephemeral; accept only the literal Boolean false.
        metadata = {"status", "ephemeral", "namespace"}
        if "namespace" in actual and actual["namespace"] != NS:
            mismatch(identity, kind, "namespace", {"namespace": NS}, actual)
        if "ephemeral" in actual and actual["ephemeral"] is not False:
            mismatch(identity, kind, "ephemeral", {"ephemeral": False}, actual)
    elif kind == "presentation":
        metadata = set()
    else:
        raise ValueError("unknown contract type")
    for key, value in (("id", identity), ("version", 1)):
        if key not in actual or type(actual[key]) is not type(value) or actual[key] != value:
            mismatch(identity, kind, key, {key: value}, actual)
    unexpected = set(actual) - set(expected) - metadata
    if unexpected:
        raise ValueError(f"{identity}: unexpected top-level keys: {sorted(unexpected)}")
    for key, value in expected.items():
        # SmartThings adds sensitive:false to each command of the registered
        # Configuration definition (live readback, 2026-12-13). Ignore only
        # this observed default on an existing, reviewed command when the
        # local command does not specify sensitivity. Never alter either input.
        candidate = actual.get(key)
        if (kind == "definition" and key == "commands"
                and isinstance(value, dict) and isinstance(candidate, dict)):
            candidate = dict(candidate)
            for name, command in value.items():
                received = candidate.get(name)
                if (isinstance(command, dict) and isinstance(received, dict)
                        and "sensitive" not in command
                        and received.get("sensitive") is False):
                    candidate[name] = {k: v for k, v in received.items()
                                       if k != "sensitive"}
        # Canonical JSON also distinguishes booleans from numeric 0/1.
        if key not in actual or json.dumps(candidate, sort_keys=True) != json.dumps(value, sort_keys=True):
            mismatch(identity, kind, key, expected, actual)
    return True


def main(args):
    try:
        if len(args) == 2 and args[0] == "--preflight":
            preflight(args[1])
            return 0
        if len(args) == 3 and args[0] == "--inventory":
            print(inventory_state(args[1], load_json(args[2])))
            return 0
        if len(args) != 4:
            raise ValueError("usage: compare_capabilities.py KIND ID EXPECTED ACTUAL")
        kind, identity, expected, actual = args
        compare(kind, identity, load(expected), load(actual))
        print(f"  verified {kind}: {identity} version 1")
        return 0
    except (OSError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
