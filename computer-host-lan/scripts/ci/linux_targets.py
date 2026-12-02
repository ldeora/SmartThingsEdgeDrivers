#!/usr/bin/env python3
"""Validated Linux release-target table shared by release scripts and workflows."""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import sys


ROOT = Path(__file__).resolve().parents[2]
DEFAULT_MANIFEST = ROOT / "release.json"

# The manifest is the source of truth. This allow-list validates that a target
# cannot silently select an unreviewed Go architecture, instruction baseline,
# asset suffix or hosted runner.
SUPPORTED_TARGETS = {
    "linux-amd64": {
        "goarch": "amd64",
        "goarch_level_key": "GOAMD64",
        "goarch_level_value": "v1",
        "asset_arch": "x64",
        "runner": "ubuntu-24.04",
    },
    "linux-arm64": {
        "goarch": "arm64",
        "goarch_level_key": "GOARM64",
        "goarch_level_value": "v8.0",
        "asset_arch": "arm64",
        "runner": "ubuntu-24.04-arm",
    },
}
TARGET_KEYS = {"runtime", *next(iter(SUPPORTED_TARGETS.values())).keys()}


class TargetError(ValueError):
    """Invalid or unsupported Linux release target."""


def load_targets(manifest: dict) -> list[dict]:
    policy = manifest.get("linux_installer")
    if not isinstance(policy, dict):
        raise TargetError("missing linux_installer policy")
    rows = policy.get("targets")
    if not isinstance(rows, list) or not rows:
        raise TargetError("linux_installer.targets must be a non-empty list")

    targets = []
    runtimes = set()
    asset_arches = set()
    for row in rows:
        if not isinstance(row, dict) or set(row) != TARGET_KEYS:
            raise TargetError("Linux target has missing or unexpected fields")
        runtime = row.get("runtime")
        if not isinstance(runtime, str):
            raise TargetError("Linux target runtime must be a string")
        expected = SUPPORTED_TARGETS.get(runtime)
        if expected is None:
            raise TargetError(f"unsupported Linux runtime: {runtime!r}")
        if any(row.get(key) != value for key, value in expected.items()):
            raise TargetError(f"Linux target settings do not match the reviewed {runtime} target")
        if runtime in runtimes or row["asset_arch"] in asset_arches:
            raise TargetError("duplicate Linux runtime or asset architecture")
        runtimes.add(runtime)
        asset_arches.add(row["asset_arch"])
        targets.append(dict(row))
    return targets


def target_for(manifest: dict, runtime: str) -> dict:
    for target in load_targets(manifest):
        if target["runtime"] == runtime:
            return target
    raise TargetError(f"Linux release target is not enabled: {runtime}")


def build_env(target: dict) -> dict[str, str]:
    return {
        "GOOS": "linux",
        "GOARCH": target["goarch"],
        target["goarch_level_key"]: target["goarch_level_value"],
        "CGO_ENABLED": "0",
        "GOFLAGS": "-mod=readonly",
    }


def installer_name(manifest: dict, target: dict) -> str:
    version = manifest.get("integration", "")
    if not re.fullmatch(r"\d+\.\d+\.\d+(?:-rc\.\d+|-beta\.\d+)?", version):
        raise TargetError("invalid integration version")
    return f"computer-host-lan-v{version}-linux-{target['asset_arch']}-unsigned-installer"


def notices_name(manifest: dict, target: dict) -> str:
    return installer_name(manifest, target).replace(
        "-unsigned-installer", "-third-party-notices.txt"
    )


def workflow_matrices(manifest: dict) -> tuple[dict, dict]:
    targets = load_targets(manifest)
    build_rows = [
        {**target, "replica": replica}
        for target in targets
        for replica in ("a", "b")
    ]
    return {"include": build_rows}, {"include": targets}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, default=DEFAULT_MANIFEST)
    parser.add_argument("--github-output", type=Path,
                        help="write build and target matrices to a GitHub Actions output file")
    args = parser.parse_args()
    try:
        manifest = json.loads(args.manifest.read_text(encoding="utf-8"))
        build_matrix, target_matrix = workflow_matrices(manifest)
        if args.github_output:
            with args.github_output.open("a", encoding="utf-8") as output:
                output.write("matrix=" + json.dumps(build_matrix, separators=(",", ":")) + "\n")
                output.write("targets=" + json.dumps(target_matrix, separators=(",", ":")) + "\n")
        else:
            print(json.dumps({"matrix": build_matrix, "targets": target_matrix}, indent=2))
        return 0
    except (OSError, json.JSONDecodeError, TargetError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
