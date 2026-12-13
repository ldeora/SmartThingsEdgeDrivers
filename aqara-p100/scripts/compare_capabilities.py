#!/usr/bin/env python3
"""Compare reviewed P100 account contracts to SmartThings CLI JSON readback."""
import json
import sys
from pathlib import Path

NS = "oceancircle09600"
NAMES = {
    "aqaraP100Action", "aqaraP100Orientation", "aqaraP100Posture",
    "aqaraP100AdvancedMeasurements", "aqaraP100Configuration", "aqaraP100Diagnostics",
}


def load(path):
    def unique(pairs):
        obj = {}
        for key, value in pairs:
            if key in obj:
                raise ValueError(f"duplicate JSON key: {key}")
            obj[key] = value
        return obj
    value = json.loads(Path(path).read_text(), object_pairs_hook=unique)
    if not isinstance(value, dict):
        raise ValueError("expected a JSON object")
    return value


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


def compare(kind, identity, expected, actual):
    if identity not in {f"{NS}.{name}" for name in NAMES}:
        raise ValueError("unexpected capability ID")
    if actual.get("id") != identity or type(actual.get("version")) is not int or actual["version"] != 1:
        raise ValueError(f"{identity}: readback identity/version mismatch")
    if kind == "definition":
        expected = dict(expected, id=identity, version=1)
        # API capability records carry a status; it is not part of the create body.
        metadata = {"status"}
    elif kind == "presentation":
        metadata = set()
    else:
        raise ValueError("unknown contract type")
    unexpected = set(actual) - set(expected) - metadata
    if unexpected:
        raise ValueError(f"{identity}: unexpected top-level keys: {sorted(unexpected)}")
    for key, value in expected.items():
        # Canonical JSON also distinguishes booleans from numeric 0/1.
        if key not in actual or json.dumps(actual[key], sort_keys=True) != json.dumps(value, sort_keys=True):
            raise ValueError(f"{identity}: {kind} differs at {key}; compare local and CLI JSON manually")
    return True


def main(args):
    try:
        if len(args) == 2 and args[0] == "--preflight":
            preflight(args[1])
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
