"""D8b2a: stage only verified advertising Edge source; no SmartThings calls.

Run from the clean exact published checkout. The approval record is obtained
from the fixed public repository at a merged evidence PR's exact commit.
A staging receipt describes inputs, not an installed SmartThings package.
"""
from __future__ import annotations

import argparse
import base64
import binascii
from datetime import datetime
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import subprocess
from urllib.parse import quote

if __package__:
    from . import generate_agent_update_inventory as inventory
else:
    import generate_agent_update_inventory as inventory

ROOT = inventory.ROOT
PREFIX = "computer-host-lan/edge-driver/"
INVENTORY_PATH = "src/computerhost/agent_update_targets.lua"
ARTIFACT = "computer-host-lan-complete-unsigned-candidate"
WORKFLOW = ".github/workflows/computer-host-release.yml"
REPO_ID = 895807249
RECORD_LIMIT = 128 * 1024
FILE_LIMIT = 8 * 1024 * 1024
TREE_LIMIT = 32 * 1024 * 1024
require = inventory.require


def digest(raw):
    return hashlib.sha256(raw).hexdigest()


def positive(value):
    return type(value) is int and value > 0


def utc(value):
    require(isinstance(value, str)
            and re.fullmatch(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z", value),
            "invalid UTC evidence timestamp")
    datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ")
    return value


def record_path(manifest):
    return "computer-host-lan/release-evidence/" + manifest["release_candidate_tag"] + ".json"


def validate_record(raw, manifest, commit):
    require(len(raw) <= RECORD_LIMIT, "approval record too large")
    record = inventory.strict_json(raw)
    keys = {"schema_version", "source_commit", "tag", "track", "qualification",
            "manifest_sha256", "assets", "scope"}
    require(isinstance(record, dict) and set(record) == keys
            and type(record["schema_version"]) is int and record["schema_version"] == 1,
            "invalid approval record schema")
    track = inventory.package_track(manifest)
    require(track in ("beta", "rc", "stable") and record["track"] == track
            and record["source_commit"] == commit and record["tag"] == manifest["release_candidate_tag"],
            "approval record release identity mismatch")
    qual = record["qualification"]
    require(isinstance(qual, dict) and set(qual) == {"run_id", "run_attempt", "artifact_id", "artifact_name"}
            and all(positive(qual[k]) for k in ("run_id", "run_attempt", "artifact_id"))
            and qual["artifact_name"] == ARTIFACT, "invalid qualification record")
    pin = record["manifest_sha256"]
    require(isinstance(pin, str) and inventory.SHA.fullmatch(pin), "invalid approved checksum digest")
    rows = record["assets"]
    require(isinstance(rows, dict) and 0 < len(rows) < 100, "invalid approved asset set")
    assets = {}
    for name, row in rows.items():
        require(inventory.ASSET.fullmatch(name) and isinstance(row, dict)
                and set(row) == {"sha256", "size"} and isinstance(row["sha256"], str)
                and inventory.SHA.fullmatch(row["sha256"]) and positive(row["size"]),
                "invalid approved asset row")
        assets[name] = (row["sha256"], row["size"])
    require("SHA256SUMS.txt" in assets and assets["SHA256SUMS.txt"][0] == pin,
            "approval checksum pin mismatch")
    require(track != "rc" or manifest.get("installer_channel") == "beta",
            "RC advertising requires Beta Testers routing")
    scope = record["scope"]
    require(scope in ("complete", "partial-beta") and (track == "beta" or scope == "complete"),
            "invalid release scope")
    return record, assets


def fetch_approval(manifest, commit, evidence_commit, pr_number, fetch):
    require(isinstance(evidence_commit, str) and inventory.COMMIT.fullmatch(evidence_commit)
            and evidence_commit != commit and positive(pr_number), "invalid evidence reference")
    path = record_path(manifest)
    pr = fetch(f"/pulls/{pr_number}")
    base = pr.get("base") or {}
    repo = base.get("repo") or {}
    require(pr.get("number") == pr_number and pr.get("merged") is True
            and pr.get("state") == "closed" and pr.get("merge_commit_sha") == evidence_commit
            and repo.get("id") == REPO_ID
            and base.get("ref") == "v1.1/development"
            and pr.get("changed_files") == 1, "evidence PR not merged at the approved commit")
    merged_at = utc(pr.get("merged_at"))
    changed = fetch(f"/pulls/{pr_number}/files?per_page=100")
    require(isinstance(changed, list) and len(changed) == 1
            and changed[0].get("filename") == path and changed[0].get("status") == "added",
            "evidence PR must add exactly the immutable release record")
    obj = fetch("/contents/" + quote(path, safe="/") + "?ref=" + evidence_commit)
    require(obj.get("type") == "file" and obj.get("path") == path
            and obj.get("encoding") == "base64" and type(obj.get("size")) is int
            and 0 < obj["size"] <= RECORD_LIMIT and isinstance(obj.get("content"), str),
            "invalid pinned evidence content")
    raw = base64.b64decode("".join(obj["content"].splitlines()), validate=True)
    require(len(raw) == obj["size"], "approval record size mismatch")
    blob = hashlib.sha1(f"blob {len(raw)}\0".encode() + raw).hexdigest()
    require(obj.get("sha") == blob and changed[0].get("sha") == blob,
            "approval record differs from merged PR file")
    record, assets = validate_record(raw, manifest, commit)
    # The independent review and maintainer approval are process evidence in
    # the PR; a merged PR is not a cryptographic proof of reviewer identity.
    # Recheck the recorded run attempt, not a mutable latest-run selection.
    q = record["qualification"]
    run = fetch(f"/actions/runs/{q['run_id']}/attempts/{q['run_attempt']}")
    require(run.get("id") == q["run_id"] and run.get("run_attempt") == q["run_attempt"]
            and run.get("head_sha") == commit and run.get("path") == WORKFLOW
            and (run.get("head_repository") or {}).get("id") == REPO_ID
            and run.get("event") in ("push", "workflow_dispatch")
            and run.get("status") == "completed" and run.get("conclusion") == "success"
            and utc(run.get("updated_at")) <= merged_at, "qualification run mismatch")
    # The artifact metadata endpoint remains readable after retention expiry.
    # Do not require expired == false: the reviewed record retains the ID and
    # this check binds that ID to the exact successful workflow/source.
    artifact = fetch(f"/actions/artifacts/{q['artifact_id']}")
    workflow = artifact.get("workflow_run") or {}
    require(artifact.get("id") == q["artifact_id"]
            and artifact.get("name") == ARTIFACT
            and workflow.get("id") == q["run_id"]
            and workflow.get("head_sha") == commit,
            "qualification artifact identity mismatch")
    # Independent pre-publication download/qualification is mandatory; the
    # public asset bytes are reverified here. This metadata check does not
    # claim to retrieve artifact bytes after retention expiry.
    return record, assets, raw, merged_at, path


def require_coverage(track, scope, targets):
    complete = inventory.complete_targets(targets)
    require(track in ("stable", "beta", "rc") and scope in ("complete", "partial-beta")
            and (scope == "complete" or track == "beta"), "invalid release scope")
    require(bool(targets), "empty advertising inventory")
    if track in ("stable", "rc") or scope == "complete":
        require(complete, "complete stable/approved release inventory required")
    else:
        require(track == "beta" and scope == "partial-beta" and not complete,
                "partial beta scope mismatch")


def git(*args):
    return subprocess.check_output(["git", "--no-replace-objects", *args], cwd=ROOT, timeout=60)


def source_tree(commit):
    """Read committed blobs, not ignored/untracked worktree files."""
    require(inventory.COMMIT.fullmatch(commit), "invalid source commit")
    raw = git("ls-tree", "--full-tree", "-r", "-z", commit, "--", PREFIX)
    result = {}
    total = 0
    for row in raw.split(b"\0"):
        if not row:
            continue
        meta, name = row.decode("utf-8").split("\t", 1)
        mode, kind, oid = meta.split(" ")
        require(mode in ("100644", "100755") and kind == "blob"
                and inventory.COMMIT.fullmatch(oid) and name.startswith(PREFIX),
                "unsupported committed Edge tree entry")
        name = name[len(PREFIX):]
        path = PurePosixPath(name)
        require(path.as_posix() == name and not path.is_absolute()
                and all(re.fullmatch(r"[A-Za-z0-9._-]+", part) and part not in (".", "..")
                        for part in path.parts)
                and name not in result, "invalid committed Edge path")
        size = int(git("cat-file", "-s", oid))
        require(0 <= size <= FILE_LIMIT and total + size <= TREE_LIMIT,
                "Edge source tree exceeds bounds")
        data = git("cat-file", "blob", oid)
        require(len(data) == size, "committed blob size mismatch")
        total += size
        result[name] = (mode, data)
    require("config.yaml" in result and "src/init.lua" in result
            and INVENTORY_PATH in result, "incomplete committed Edge tree")
    return result


def json_bytes(value):
    return (json.dumps(value, sort_keys=True, indent=2, ensure_ascii=True) + "\n").encode("utf-8")


def prepare(manifest, commit, evidence_commit, pr_number, downloads, fetch=inventory.public_json,
            read_tree=source_tree):
    record, assets, raw, merged_at, path = fetch_approval(
        manifest, commit, evidence_commit, pr_number, fetch)
    targets = inventory.verify_publication(manifest, commit, record["manifest_sha256"],
        downloads, fetch, expected_assets=assets, approved_before=merged_at)
    track = record["track"]
    require_coverage(track, record["scope"], targets)
    tree = read_tree(commit)
    require(tree[INVENTORY_PATH] == ("100644", inventory.render(track, {}).encode()),
            "committed inventory must be generated and empty")
    generated = inventory.render(track, targets).encode()
    tree[INVENTORY_PATH] = ("100644", generated)
    receipt = {
        "schema_version": 1, "kind": "edge-source-stage", "source_commit": commit,
        "tag": record["tag"], "track": track, "scope": record["scope"],
        "edge_driver": manifest["edge_driver"], "targets": targets,
        "approval": {"pr": pr_number, "commit": evidence_commit, "path": path,
                     "merged_at": merged_at, "sha256": digest(raw)},
        "qualification": record["qualification"],
        "manifest_sha256": record["manifest_sha256"],
        "inventory_sha256": digest(generated),
        "files": {name: {"mode": mode, "sha256": digest(data), "size": len(data)}
                  for name, (mode, data) in sorted(tree.items())},
    }
    return tree, raw, json_bytes(receipt)


def materialize(output, tree, raw, receipt):
    # Exclusive directory; never overwrite a prior stage. Remove partial
    # output on failure. On success retain receipt and record outside the
    # actual CLI input directory so they cannot become packaged content.
    output.mkdir(mode=0o700)
    try:
        for name, (mode, data) in sorted(tree.items()):
            path = output / "edge-driver" / name
            path.parent.mkdir(parents=True, exist_ok=True)
            with path.open("xb") as stream:
                stream.write(data)
            path.chmod(0o755 if mode == "100755" else 0o644)
        for name, data in (("approval.json", raw), ("receipt.json", receipt)):
            path = output / name
            with path.open("xb") as stream:
                stream.write(data)
            path.chmod(0o644)
        check_stage(output, tree, raw, receipt)
    except BaseException:
        shutil.rmtree(output)
        raise


def check_stage(output, tree, raw, receipt):
    expected = {"approval.json": ("100644", raw), "receipt.json": ("100644", receipt)}
    expected.update({"edge-driver/" + name: item for name, item in tree.items()})
    dirs = {str(parent) for name in expected for parent in PurePosixPath(name).parents
            if str(parent) != "."}
    require(output.is_dir() and not output.is_symlink(), "invalid stage directory")
    actual_files, actual_dirs = set(), set()
    for path in output.rglob("*"):
        rel = path.relative_to(output).as_posix()
        require(not path.is_symlink(), "stage contains symlink")
        if path.is_dir():
            actual_dirs.add(rel)
        else:
            require(path.is_file() and rel in expected, "unexpected stage entry")
            mode, data = expected[rel]
            metadata = path.stat()
            require(stat.S_IMODE(metadata.st_mode) == (0o755 if mode == "100755" else 0o644)
                    and metadata.st_size == len(data)
                    and path.read_bytes() == data, "staged file differs from verified input")
            actual_files.add(rel)
    require(actual_files == set(expected) and actual_dirs == dirs, "stage tree coverage mismatch")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--published", type=Path, required=True)
    parser.add_argument("--evidence-commit", required=True)
    parser.add_argument("--evidence-pr", type=int, required=True)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--stage", type=Path)
    mode.add_argument("--check-stage", type=Path)
    args = parser.parse_args()
    # Linux operator tooling, same executable-mode policy as Git.
    checkout = Path(git("rev-parse", "--show-toplevel").decode().strip()).resolve()
    selected = args.stage if args.stage is not None else args.check_stage
    require(not selected.is_symlink(), "unsafe stage path")
    output = selected.resolve()
    downloads = args.published.resolve()
    require(not output.is_relative_to(checkout) and not output.is_relative_to(downloads)
            and not downloads.is_relative_to(output), "stage must be separate from checkout and downloads")
    commit = inventory.clean_source_commit()
    manifest_bytes = git("show", commit + ":computer-host-lan/release.json")
    require((ROOT / "release.json").read_bytes() == manifest_bytes,
            "checkout manifest differs from committed source")
    manifest = inventory.strict_json(manifest_bytes)
    tree, raw, receipt = prepare(manifest, commit, args.evidence_commit,
                                 args.evidence_pr, args.published)
    if args.stage is not None:
        materialize(output, tree, raw, receipt)
    else:
        check_stage(output, tree, raw, receipt)
    print("PASS verified Edge source stage; receipt SHA256=" + digest(receipt))
    print("No SmartThings package creation, qualification or assignment performed")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, TypeError, AttributeError, binascii.Error,
            subprocess.SubprocessError, inventory.BadZipFile) as exc:
        raise SystemExit(f"Edge source staging refused: {type(exc).__name__}") from None
