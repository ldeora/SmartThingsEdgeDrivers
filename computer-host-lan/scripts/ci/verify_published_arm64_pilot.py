"""CI verification of the exact published beta.1 pilot, before execution."""
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import stat
import sys
import zipfile

ZIP_SIZE = 4138066
ZIP_SHA = "68cf6ea63db61905380c80e383c2c9258c153832852affa836c75ff3e907289d"
INSTALLER_SHA = "81bf4d17da6ce340404cce31df0b31e0daac950a28553f6e9b2994a584ab852d"
SOURCE = "feffc36de7d66036d10ea74a7062924ff92231b0"
NAME = "computer-host-lan-v1.1.0-beta.1-linux-arm64-unsigned-installer"
NOTICES = "computer-host-lan-v1.1.0-beta.1-linux-arm64-third-party-notices.txt"
REQUIRED = {NAME, NAME + ".sha256", NAME + ".build-info.json", NOTICES, "SHA256SUMS.txt"}


def digest(raw):
    return hashlib.sha256(raw).hexdigest()


def verify(archive, output):
    assert archive.is_file() and not archive.is_symlink()
    assert archive.stat().st_size == ZIP_SIZE and digest(archive.read_bytes()) == ZIP_SHA
    files = {}
    with zipfile.ZipFile(archive) as z:
        for member in z.infolist():
            p = PurePosixPath(member.filename)
            assert not p.is_absolute() and ".." not in p.parts and "\\" not in member.filename
            if p.name not in REQUIRED:
                continue
            assert not member.is_dir() and p.name not in files
            mode = (member.external_attr >> 16) & 0xFFFF
            assert stat.S_IFMT(mode) in (0, stat.S_IFREG)
            assert member.file_size <= 64 * 1024 * 1024
            files[p.name] = z.read(member)
    assert set(files) == REQUIRED
    assert digest(files[NAME]) == INSTALLER_SHA
    assert files[NAME + ".sha256"].decode("ascii") == f"{INSTALLER_SHA}  {NAME}\n"
    manifest = {}
    for line in files["SHA256SUMS.txt"].decode("ascii").splitlines():
        match = re.fullmatch(r"([0-9a-f]{64})  ([^/\\]+)", line)
        assert match and match[2] not in manifest
        manifest[match[2]] = match[1]
    for name in REQUIRED - {"SHA256SUMS.txt"}:
        assert manifest.get(name) == digest(files[name])
    info = json.loads(files[NAME + ".build-info.json"])
    expected = {"integration":"1.1.0-beta.1", "agent":"0.5.0-beta.1",
                "edge_driver":"0.5.0-beta.1", "agent_protocol":2,
                "source_commit":SOURCE, "runtime":"linux-arm64", "goarch":"arm64",
                "goarch_level":"GOARM64=v8.0", "sha256":INSTALLER_SHA,
                "unsigned":True, "attested":False, "reproducible":True}
    for key, value in expected.items():
        assert type(info[key]) is type(value) and info[key] == value
    output.mkdir(mode=0o700)
    for name, raw in files.items():
        with (output / name).open("xb") as f:
            f.write(raw)
    print("PASS pinned published beta.1 ZIP, installer, sidecars and source metadata")


if __name__ == "__main__":
    verify(Path(sys.argv[1]), Path(sys.argv[2]))
