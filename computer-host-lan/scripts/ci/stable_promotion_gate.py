#!/usr/bin/env python3
"""Compare exact Git trees for a version-only stable promotion (#279)."""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT = "computer-host-lan/"
MANIFEST = ROOT + "release.json"
PREFIX = "computer-host-lan-v"
SHA = re.compile(r"[0-9a-f]{40}")
RC = re.compile(r"((?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*))(-rc\.[1-9]\d*)")
STABLE = re.compile(r"(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)")
BETA = re.compile(STABLE.pattern + r"-beta\.[1-9]\d*")
HISTORICAL_RC = "e543e59735151ad785f3bff8111453810b3da089"
HISTORICAL_STABLE = "bdf7f78a59b1bce5a9b165784f67aa17217d9592"
# Published v1.1.0 baseline: only the exact independently qualified tag,
# not a new stable candidate or an arbitrary last_published claim.
PUBLISHED_V110 = "2c2ef265ad4450920d1e748f3c3e35964d8881cc"
PUBLISHED_V110_RC = "519bf65ed930e2d093ab012692afeb765be1a8b2"
PUBLISHED_V110_MANIFEST = "b4941b146e0e812bfccf5a45b0c5d768bd66486c5541384e21eb44829237c857"
# Historical audit only: exact old/new blobs, never a forward-looking exemption.
HISTORICAL_TESTS = {
    ".github/workflows/computer-host-release.yml":
        ("422820fd4dee52e865ab9a3cdcf1688e04956ad4", "0c8fa6df8cdc9e0a70fe2415139d33458d50727f"),
    ROOT + "scripts/ci/Test-PublishedUpgradeWindows.ps1":
        ("95fd6d42443983e9e8b069925330ac467a3dc713", "8e3c80da2dbd99c795d22115475b119357fab98c"),
    ROOT + "scripts/ci/test_published_noexec_upgrade.sh":
        ("e236221e38a6ef6297158fe9428a82a0f463c2fb", "e557f9cfefda58af75b8fd9417042dfa9cf1344f"),
    ROOT + "windows-agent/ComputerHost.WindowsAgent.Tests/SourceConnectionTests.cs":
        ("185834ca19ef758c7119c0260375c6a4991b31ef", "bf56ceea090994f02341539869478762ba726c4e"),
}
DOCS = frozenset(ROOT + p for p in (
    "README.md", "CHANGELOG.md", "SECURITY.md", "docs/install-linux.md",
    "docs/install-windows.md", "docs/smartthings.md", "docs/testing.md",
    "docs/troubleshooting.md", "docs/upgrade.md", "docs/reference/linux-installer.md",
    "docs/reference/protocol.md", "docs/development.md",
))
# Only release/evidence fields, not build/toolchain, protocol, state, policy,
# channel identity/URL, or newly invented manifest fields.
RELEASE_FIELDS = frozenset((
    "integration", "agent", "edge_driver", "windows_agent", "release_stage",
    "release_candidate_tag", "candidate_acceptance", "hardware_validated",
    "ci_validated", "field_reports", "linux_reference_baseline",
    "last_published", "github_prerelease", "github_release",
    "publication_docs_prepared", "stable_promotion", "installer_channel",
))
COMPONENTS = ("integration", "agent", "edge_driver", "windows_agent")
UPDATE_INVENTORY = ROOT + "edge-driver/src/computerhost/agent_update_targets.lua"
TEMPLATE = ROOT + "windows-agent/installer/CONNECT-TO-SMARTTHINGS.html.in"
GENERATED = (
    ROOT + "linux-installer/channel_invitation.go",
    ROOT + "windows-agent/installer/channel_invitation.iss",
    ROOT + "windows-agent/installer/CONNECT-TO-SMARTTHINGS.html",
)
INVITATION = re.compile(r"https://bestow-regional\.api\.smartthings\.com/invite/[A-Za-z0-9]{1,128}")


def require(ok, message):
    if not ok:
        raise ValueError(message)


def git(repo, *args):
    return subprocess.check_output(["git", "-C", str(repo), *args],
                                   stderr=subprocess.PIPE, timeout=120)


def exact_commit(repo, sha):
    require(isinstance(sha, str) and SHA.fullmatch(sha), "full commit SHA required")
    require(git(repo, "cat-file", "-t", sha).strip() == b"commit", "not a commit: " + sha)
    return sha


def read_tree(repo, sha):
    entries = {}
    for record in git(repo, "ls-tree", "-r", "-z", sha).split(b"\0"):
        if not record:
            continue
        meta, name = record.split(b"\t", 1)
        mode, kind, oid = meta.decode("ascii").split()
        path = name.decode("utf-8")
        require(path not in entries, "duplicate Git path")
        entries[path] = (mode, kind, oid)
    return entries


def blob(repo, tree, path):
    entry = tree.get(path)
    require(entry is not None and entry[:2] == ("100644", "blob"),
            "missing or non-regular file: " + path)
    return git(repo, "cat-file", "blob", entry[2])


def unique_pairs(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, "duplicate JSON key: " + key)
        result[key] = value
    return result


def read_manifest(repo, tree):
    value = json.loads(blob(repo, tree, MANIFEST), object_pairs_hook=unique_pairs,
                       parse_constant=lambda value: (_ for _ in ()).throw(ValueError("invalid JSON constant")))
    require(isinstance(value, dict), "release.json must contain an object")
    return value


def stage(manifest):
    version = manifest.get("integration")
    require(isinstance(version, str), "missing integration version")
    kind = next((name for pattern, name in ((RC, "rc"), (BETA, "beta"),
                                            (STABLE, "stable")) if pattern.fullmatch(version)), None)
    require(kind is not None, "invalid integration version")
    require(manifest.get("release_stage") in
            (f"{kind}-candidate-v{version}", f"{kind}-published-v{version}"),
            "release stage/version mismatch")
    require(manifest.get("release_candidate_tag") == PREFIX + version,
            "release tag/version mismatch")
    return kind


def validate_manifests(old, new, tag, candidate, historical):
    require(stage(old) == "rc" and stage(new) == "stable", "RC to stable required")
    suffix = RC.fullmatch(old["integration"]).group(2)
    for name in COMPONENTS:
        value = old.get(name)
        require(isinstance(value, str) and RC.fullmatch(value) and value.endswith(suffix)
                and new.get(name) == value[:-len(suffix)], "not exact RC suffix removal: " + name)
    require(tag == old["release_candidate_tag"], "candidate tag/manifest mismatch")
    require("stable_promotion" not in old, "candidate already carries promotion record")
    if not historical:
        require(new.get("stable_promotion") == {"candidate_tag": tag, "candidate_sha": candidate},
                "stable_promotion must pin this exact reviewed RC")
        require(old.get("installer_channel") in ("beta", "stable")
                and new.get("installer_channel") == "stable", "installer channel selection mismatch")
    require({k: v for k, v in old.items() if k not in RELEASE_FIELDS} ==
            {k: v for k, v in new.items() if k not in RELEASE_FIELDS},
            "non-release manifest fields changed")
    if "installer_channel" in old or "installer_channel" in new:
        require(old.get("installer_channel") in ("beta", "stable") and
                new.get("installer_channel") == "stable", "invalid installer channel transition")


def replace_line(data, before, after, path):
    pattern = rb"(?m)^" + re.escape(before) + rb"(?=\r?$)"
    result, count = re.subn(pattern, lambda _: after, data)
    require(count == 1, "expected exactly one version declaration in " + path)
    return result


def expected_sources(repo, tree, old, new):
    definitions = {
        ROOT + "agent/linux_host_agent.py": [(b'VERSION = "%s"', "agent")],
        ROOT + "linux-installer/bundle/agent/linux_host_agent.py": [(b'VERSION = "%s"', "agent")],
        ROOT + "edge-driver/src/computerhost/constants.lua": [(b'M.DRIVER_VERSION = "%s"', "edge_driver")],
        ROOT + "windows-agent/ComputerHost.WindowsAgent/AgentContract.cs":
            [(b'    public const string AgentVersion = "%s";', "windows_agent")],
        ROOT + "windows-agent/ComputerHost.WindowsAgent/ComputerHost.WindowsAgent.csproj":
            [(b'    <Version>%s</Version>', "windows_agent")],
        ROOT + "windows-agent/installer/ComputerHostLAN.iss":
            [(b'#define IntegrationVersion "%s"', "integration"),
             (b'#define WindowsAgentVersion "%s"', "windows_agent")],
    }
    result = {}
    for path, declarations in definitions.items():
        data = blob(repo, tree, path)
        for fmt, key in declarations:
            data = replace_line(data, fmt % old[key].encode(), fmt % new[key].encode(), path)
        if path.endswith("/constants.lua") and b"M.PROFILE_MIGRATION_VERSION" in data:
            # Preserve disabled migration; advance only an already enabled exact version pin.
            if not re.search(rb"(?m)^M\.PROFILE_MIGRATION_VERSION = nil(?=\r?$)", data):
                fmt = b'M.PROFILE_MIGRATION_VERSION = "%s"'
                data = replace_line(data, fmt % old["edge_driver"].encode(),
                                    fmt % new["edge_driver"].encode(), path)
        result[path] = data
    return result


def generated(manifest, template):
    urls = {}
    for track in ("stable", "beta"):
        entry = manifest.get("smartthings_" + track + "_channel")
        url = entry.get("invitation_url") if isinstance(entry, dict) else None
        require(isinstance(url, str) and INVITATION.fullmatch(url), "invalid invitation: " + track)
        urls[track] = url
    require(urls["stable"] != urls["beta"], "channel invitations must differ")
    url = urls[manifest["installer_channel"]].encode()
    placeholder = b"@INSTALLER_CHANNEL_INVITATION@"
    require(template.count(placeholder) == 1 and not INVITATION.search(template.decode("utf-8")),
            "invalid connection HTML template")
    # Match the generator's universal-newline read and LF output.
    template = template.replace(b"\r\n", b"\n").replace(b"\r", b"\n")
    return dict(zip(GENERATED, (
        b"// Code generated by scripts/ci/generate_installer_channel.py; DO NOT EDIT.\n"
        b'package main\n\nconst installerChannelInvitation = "' + url + b'"\n',
        b"; Generated by scripts/ci/generate_installer_channel.py; DO NOT EDIT.\n"
        b'#define InstallerChannelInvitation "' + url + b'"\n',
        template.replace(placeholder, url),
    )))


def empty_inventory(track):
    """Fixed empty output of generate_agent_update_inventory.render."""
    require(track in ("rc", "stable"), "invalid promotion inventory track")
    return (b"-- Generated by scripts/ci/generate_agent_update_inventory.py. Do not edit.\n"
            b"-- Empty until independently verified publication; no runtime network lookup.\n"
            b"return {\n"
            + (b'  track = "stable",\n' if track == "stable" else b"")
            + b"  targets = {\n  },\n}\n")


def check(repo, tag, candidate, promotion, *, historical=False):
    exact_commit(repo, candidate)
    exact_commit(repo, promotion)
    require(re.fullmatch(r"computer-host-lan-v\d+\.\d+\.\d+-rc\.[1-9]\d*", tag),
            "invalid RC tag")
    require(git(repo, "rev-parse", "--verify", "refs/tags/" + tag + "^{commit}").decode().strip()
            == candidate, "tag does not resolve to approved RC SHA")
    git(repo, "merge-base", "--is-ancestor", candidate, promotion)
    if historical:
        require(candidate == HISTORICAL_RC and tag == PREFIX + "1.0.0-rc.5",
                "historical exceptions are limited to the v1.0.0 RC")
    old_tree, new_tree = read_tree(repo, candidate), read_tree(repo, promotion)
    old, new = read_manifest(repo, old_tree), read_manifest(repo, new_tree)
    validate_manifests(old, new, tag, candidate, historical)
    expected = expected_sources(repo, old_tree, old, new)
    if "installer_channel" in old or "installer_channel" in new:
        template = blob(repo, old_tree, TEMPLATE)
        for path, data in generated(old, template).items():
            require(blob(repo, old_tree, path) == data, "RC generated asset drift: " + path)
        expected.update(generated(new, template))
    # The historical v1.0.0 tree predates the inventory generator. For
    # current promotions require both files, including the empty RC bytes.
    if not historical or UPDATE_INVENTORY in old_tree or UPDATE_INVENTORY in new_tree:
        require(blob(repo, old_tree, UPDATE_INVENTORY) == empty_inventory("rc"),
                "RC update inventory must be generated and empty")
        expected[UPDATE_INVENTORY] = empty_inventory("stable")
    for path, data in expected.items():
        require(blob(repo, new_tree, path) == data, "unexpected source content: " + path)

    notes = ROOT + "docs/release-notes/v" + new["integration"] + ".md"
    changes = []
    for path in sorted(old_tree.keys() | new_tree.keys()):
        before, after = old_tree.get(path), new_tree.get(path)
        if before == after:
            continue
        require(after is not None, "deleted path: " + path)
        if before is None:
            require(path == notes and after[:2] == ("100644", "blob"),
                    "unexpected new path: " + path)
            rule = "new stable release notes"
        else:
            require(before[:2] == after[:2], "mode/type changed: " + path)
            require(after[:2] == ("100644", "blob"), "non-regular changed path: " + path)
            if path in expected:
                rule = ("generated empty inventory track" if path == UPDATE_INVENTORY
                        else "exact version or generated invitation")
            elif path == MANIFEST:
                rule = "release metadata fields"
            elif path in DOCS or path == notes:
                rule = "release-facing documentation"
            elif historical and path in HISTORICAL_TESTS and (before[2], after[2]) == HISTORICAL_TESTS[path]:
                rule = "pinned historical test-only change"
            else:
                raise ValueError("unapproved changed path: " + path)
        changes.append({"path": path, "rule": rule, "old_blob": before[2] if before else None,
                        "new_blob": after[2]})
    require(notes in new_tree and new_tree[notes][:2] == ("100644", "blob"),
            "missing stable release notes")
    return {"status": "passed", "candidate_tag": tag, "candidate_sha": candidate,
            "promotion_sha": promotion, "historical_replay": historical, "changes": changes}


def workflow_check(repo, head):
    exact_commit(repo, head)
    manifest = read_manifest(repo, read_tree(repo, head))
    kind = stage(manifest)
    if kind != "stable":
        return {"status": "not-applicable", "promotion_sha": head, "reason": kind}
    # The already published v1.0.0 is a historical exception, not a new
    # stable candidate. Its frozen promotion is replayed separately in CI.
    if (manifest["integration"] == "1.0.0"
            and manifest["release_stage"] == "stable-published-v1.0.0"
            and manifest.get("last_published", {}).get("source_commit") == HISTORICAL_STABLE):
        return {"status": "not-applicable", "promotion_sha": head, "reason": "published v1.0.0 baseline"}
    # A published baseline on the integration/development line can contain
    # unrelated drivers and post-publication records. Replay the original
    # promotion on the immutable release commit instead of comparing that
    # later repository tree to RC1. Never exempt a stable candidate.
    if (manifest["integration"] == "1.1.0"
            and manifest["release_stage"] == "stable-published-v1.1.0"):
        tag = PREFIX + "1.1.0"
        rc_tag = tag + "-rc.1"
        published = manifest.get("last_published", {})
        require(isinstance(published, dict)
                and published.get("tag") == tag
                and published.get("source_commit") == PUBLISHED_V110
                and published.get("manifest_sha256") == PUBLISHED_V110_MANIFEST
                and published.get("url") == "https://github.com/ldeora/SmartThingsEdgeDrivers/releases/tag/" + tag
                and manifest.get("github_release") == published["url"],
                "published v1.1.0 baseline identity mismatch")
        require(manifest.get("stable_promotion") == {
            "candidate_tag": rc_tag, "candidate_sha": PUBLISHED_V110_RC},
            "published v1.1.0 RC pin mismatch")
        require(git(repo, "rev-parse", "--verify", "refs/tags/" + tag + "^{commit}").decode().strip()
                == PUBLISHED_V110, "published v1.1.0 tag mismatch")
        git(repo, "merge-base", "--is-ancestor", PUBLISHED_V110, head)
        check(repo, rc_tag, PUBLISHED_V110_RC, PUBLISHED_V110)
        return {"status": "not-applicable", "promotion_sha": head,
                "reason": "published v1.1.0 baseline", "published_sha": PUBLISHED_V110}
    pin = manifest.get("stable_promotion")
    require(isinstance(pin, dict) and set(pin) == {"candidate_tag", "candidate_sha"},
            "stable release requires reviewed stable_promotion pin")
    return check(repo, pin["candidate_tag"], pin["candidate_sha"], head)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=Path("."))
    parser.add_argument("--promotion-sha", required=True)
    parser.add_argument("--candidate-tag")
    parser.add_argument("--candidate-sha")
    parser.add_argument("--historical-replay", action="store_true")
    parser.add_argument("--workflow", action="store_true")
    parser.add_argument("--evidence", type=Path)
    args = parser.parse_args()
    try:
        if args.workflow:
            require(not (args.historical_replay or args.candidate_tag or args.candidate_sha),
                    "workflow uses only committed RC pin")
            result = workflow_check(args.repo, args.promotion_sha)
        else:
            require(args.candidate_tag and args.candidate_sha, "candidate tag and SHA required")
            result = check(args.repo, args.candidate_tag, args.candidate_sha,
                           args.promotion_sha, historical=args.historical_replay)
        output = json.dumps(result, indent=2, sort_keys=True) + "\n"
        if args.evidence:
            args.evidence.write_text(output, encoding="utf-8")
        print(output, end="")
    except (ValueError, KeyError, TypeError, OSError, subprocess.SubprocessError) as exc:
        print("Stable promotion rejected: " + str(exc), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
