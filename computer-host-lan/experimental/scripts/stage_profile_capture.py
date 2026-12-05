"""Stage a separate, inert legacy-profile diagnostic package. Never upload it.

The profile is read from the exact published rc.5 Git object. The package
key and runtime are independent of Computer Host LAN. An authorized scan
on an isolated hub, or on a production hub under a separately reviewed
discovery-isolation plan, may create one disposable LAN fixture; no host
is discovered or contacted. No production device should be switched to it.
"""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[2]
RC5 = "e543e59735151ad785f3bff8111453810b3da089"
PROFILES = {
    "basic": ("computer-host", "4ffc75a991df6bc14089588e5e3f4f460caf01d5"),
    "linux": ("computer-host-linux", "c40768e0676590a229abe6256fa09f595918f618"),
    "windows": ("computer-host-windows", "6a249bc478656bb61bcb46c37148ea5319c5eb46"),
}
TEMPLATE = '''-- Isolated diagnostic only. No host discovery, network I/O, power,
-- capability handlers, metadata mutation, polling or persistent fields.
local Driver=require "st.driver"
local log=require "log"
local Capture=require "profile_capture"
local DNI="chl-profile-capture-@KIND@-v1"
local attempted=false
local function capture(_,device)
  if device.device_network_id~=DNI then
    log.warn("CHL_PROFILE_CAPTURE refused non-fixture device")
    return
  end
  Capture.capture(device,log.info)
end
local function discover(driver,_,should_continue)
  if attempted or (should_continue and not should_continue()) then return end
  -- Refuse a mixed/nonempty device set, including an existing fixture.
  for _ in pairs(driver:get_devices()) do return end
  attempted=true
  local ok=pcall(function()
    driver:try_create_device({type="LAN",device_network_id=DNI,
      label="CHL profile capture @KIND@",profile="@PROFILE@",
      manufacturer="Computer Host diagnostic",model="Profile fixture",
      vendor_provided_label="CHL profile capture @KIND@"})
  end)
  if not ok then log.error("CHL_PROFILE_CAPTURE fixture creation failed") end
end
Driver("CHL profile capture @KIND@",{
  discovery=discover,
  lifecycle_handlers={init=capture,infoChanged=capture},
}):run()
'''


class StageRefusal(ValueError):
    """Fixed, operator-actionable validation reason; no raw OS/Git errors."""


def git(*args):
    return subprocess.check_output(["git", "--no-replace-objects", *args],
                                   cwd=ROOT, timeout=30)


def blob_id(data):
    return hashlib.sha1(f"blob {len(data)}\0".encode() + data).hexdigest()


def read_profile(kind):
    name, expected = PROFILES[kind]
    path = f"computer-host-lan/edge-driver/profiles/{name}.yaml"
    raw = git("show", f"{RC5}:{path}")
    if blob_id(raw) != expected:
        raise StageRefusal("published profile blob mismatch")
    # Also refuse silently staging a different profile in the current checkout.
    if (ROOT / "edge-driver/profiles" / (name + ".yaml")).read_bytes() != raw:
        raise StageRefusal("checkout legacy profile differs from published rc.5")
    return raw


def stage(kind, output):
    output = Path(output).absolute()
    if output.is_symlink() or output.exists():
        raise StageRefusal("output must be new")
    output = output.resolve()
    repo = Path(git("rev-parse", "--show-toplevel").decode().strip()).resolve()
    if output == repo or repo in output.parents:
        raise StageRefusal("stage outside repository")
    if git("status", "--porcelain", "--untracked-files=normal").strip():
        raise StageRefusal("use a clean reviewed checkout")
    source_commit = git("rev-parse", "HEAD").decode().strip()
    if len(source_commit) != 40 or any(c not in "0123456789abcdef" for c in source_commit):
        raise StageRefusal("invalid checkout commit")
    name, expected = PROFILES[kind]
    profile = read_profile(kind)
    capture = (ROOT / "experimental/profile-capture/profile_capture.lua").read_bytes()
    package_key = f"computer-host-lan-capture-{kind}"
    files = {
        "config.yaml": (f"name: CHL profile capture {kind}\n"
                        f"packageKey: {package_key}\n"
                        "permissions:\n  lan: {}\n  discovery: {}\n"
                        "description: Isolated inert profile shape diagnostic\n").encode(),
        f"profiles/{name}.yaml": profile,
        "src/init.lua": TEMPLATE.replace("@KIND@", kind).replace("@PROFILE@", name).encode(),
        "src/profile_capture.lua": capture,
    }
    receipt = {"schema": 1, "kind": "private-profile-capture",
               "diagnostic_checkout": source_commit,
               "profile_source": RC5, "profile_blob": expected,
               "package_key": package_key, "profile": name,
               "files": {n: hashlib.sha256(v).hexdigest() for n, v in files.items()}}
    # Receipt is outside the CLI project; no automatic upload or install.
    output.mkdir(mode=0o700)
    try:
        for path, data in files.items():
            dest = output / "driver" / path
            dest.parent.mkdir(parents=True, exist_ok=True)
            with dest.open("xb") as stream:
                stream.write(data)
        (output / "receipt.json").write_text(json.dumps(receipt, sort_keys=True, indent=2) + "\n")
    except BaseException:
        shutil.rmtree(output)
        raise
    return receipt


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile", required=True, choices=PROFILES)
    parser.add_argument("--stage", required=True, type=Path)
    args = parser.parse_args()
    try:
        receipt = stage(args.profile, args.stage)
    except StageRefusal as exc:
        parser.exit(1, f"Profile capture staging refused: {exc}\n")
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        parser.exit(1, f"Profile capture staging refused: {type(exc).__name__}\n")
    print("Staged private diagnostic:", receipt["package_key"])
    print("No package upload, hub installation, device creation or assignment performed.")


if __name__ == "__main__":
    main()
