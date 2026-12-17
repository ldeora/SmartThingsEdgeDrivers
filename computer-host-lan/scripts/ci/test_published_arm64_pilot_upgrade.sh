#!/bin/bash
# CI-only published beta.1 ARM64 pilot or direct beta.4/beta.5 Linux installer
# -> exact assembled source candidate. Mount changes stay private; power stays disabled.
set -euo pipefail
test "$GITHUB_ACTIONS" = true
test "$RUNNER_ENVIRONMENT" = github-hosted
test "$(id -u)" -ne 0
test -d /run/systemd/system
test "$#" = 1 || test "$#" = 3
case "$1" in exec|noexec) ;; *) exit 2 ;; esac
policy="$1"
baseline="${2:-beta.1}"
runtime="${3:-linux-arm64}"
case "$runtime" in
  linux-arm64) machine=aarch64; arch=arm64; asset_arch=arm64 ;;
  linux-amd64) machine=x86_64; arch=amd64; asset_arch=x64 ;;
  *) exit 2 ;;
esac
test "$(uname -m)" = "$machine"
case "$baseline" in
  beta.1) test "$runtime" = linux-arm64; old_version=0.5.0-beta.1 ;;
  beta.4) old_version=0.5.0-beta.4 ;;
  beta.5) old_version=0.5.0-beta.5 ;;
  *) exit 2 ;;
esac
checkout="$(pwd -P)"
integration=$(python3 -c 'import json; print(json.load(open("computer-host-lan/release.json"))["integration"])')
version=$(python3 -c 'import json; print(json.load(open("computer-host-lan/release.json"))["agent"])')
candidate="$RUNNER_TEMP/qualified-candidate/computer-host-lan-v$integration-linux-$asset_arch-unsigned-installer"
(cd "$RUNNER_TEMP/qualified-candidate"; sha256sum -c SHA256SUMS.txt)
python3 -I -B - "$checkout" "$RUNNER_TEMP/qualified-candidate" "$(git rev-parse HEAD)" "$runtime" <<'PY'
import json, sys
from pathlib import Path
checkout, assets, commit = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
sys.path.insert(0, str(checkout / "computer-host-lan/scripts/ci"))
from linux_release_metadata import validate_metadata
manifest = json.loads((checkout / "computer-host-lan/release.json").read_text())
validate_metadata(assets, manifest, commit, sys.argv[4])
PY
umask 077
work=$(mktemp -d "$RUNNER_TEMP/chl-published-arm64.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
if [ "$baseline" = beta.1 ]; then
  zip_name=computer-host-lan-v1.1.0-beta.1-raspberry-pi-pilot-feffc36.zip
  old_name=computer-host-lan-v1.1.0-beta.1-linux-arm64-unsigned-installer
  curl --fail --location --retry 3 --silent --show-error \
    "https://github.com/ldeora/SmartThingsEdgeDrivers/releases/download/computer-host-lan-v1.1.0-beta.1/$zip_name" -o "$work/$zip_name"
  python3 -I -S -B "$checkout/computer-host-lan/scripts/ci/verify_published_arm64_pilot.py" "$work/$zip_name" "$work/verified"
  old="$work/verified/$old_name"
else
  old_tag="computer-host-lan-v1.1.0-$baseline"
  old_name="$old_tag-linux-$asset_arch-unsigned-installer"
  url="https://github.com/ldeora/SmartThingsEdgeDrivers/releases/download/$old_tag"
  case "$baseline" in
    beta.4) manifest_digest=df3d25eaf65cfe8c56f1dc828c0426a3184a59a14e828dadb97ff893a4a2892e ;;
    beta.5) manifest_digest=defd372caa4cd19e0a348d3a2e0bc931ecbbb9fffe46885f49627a19b17960fe ;;
  esac
  case "$baseline:$runtime" in
    beta.4:linux-amd64) old_digest=838d2ab7347ffc6919501d96927947a1f24fe942e4a1ac4513d597b05e5b2992 ;;
    beta.4:linux-arm64) old_digest=db46d582605d4689453b1fdb956a5b465d9a066eb02a8431c6cbf7730e54f90d ;;
    beta.5:linux-amd64) old_digest=8438bbc1413bbf226b6fc3bd1c70afffb33679642e9944262c912025673d90e6 ;;
    beta.5:linux-arm64) old_digest=ec68d096b779da44d9b1fb505b2bbed3b6b2458b04d8e88391b642e07db5a35a ;;
    *) exit 2 ;;
  esac
  old="$work/$old_name"
  curl --fail --location --retry 3 --silent --show-error "$url/SHA256SUMS.txt" -o "$work/SHA256SUMS.txt"
  (cd "$work"; printf '%s  SHA256SUMS.txt\n' "$manifest_digest" | sha256sum -c -)
  python3 -I -S -B - "$work/SHA256SUMS.txt" "$old_name" "$old_digest" <<'PY'
import re, sys
from pathlib import Path
entries = []
for line in Path(sys.argv[1]).read_text().splitlines():
    match = re.fullmatch(r"([0-9a-f]{64})  ([A-Za-z0-9._-]+)", line)
    assert match, "Invalid historical checksum entry"
    entries.append((match[2], match[1]))
assert len(entries) == len(set(name for name, _ in entries)) == 12
assert dict(entries).get(sys.argv[2]) == sys.argv[3], "Pinned historical installer mismatch"
PY
  curl --fail --location --retry 3 --silent --show-error "$url/$old_name" -o "$old"
  (cd "$work"; printf '%s  %s\n' "$old_digest" "$old_name" | sha256sum -c -)
fi
if [ "$old_version" = "$version" ]; then
  test "$baseline" = beta.5
  test "$integration" = 1.1.0-beta.5
  echo 'Same-version beta.5 replacement qualification (not a cross-version RC upgrade)'
fi
for binary in "$old" "$candidate"; do
  test -f "$binary"; test ! -L "$binary"
  test "$(stat -c %u "$binary")" = "$(id -u)"
  chmod 0700 "$binary"
done
if cmp -s "$old" "$candidate"; then exit 1; fi
before_run="$(findmnt -T /run -no OPTIONS)"
before_tmp="$(findmnt -T /tmp -no OPTIONS)"
namespace="$(readlink /proc/self/ns/mnt)"
caller="$(id -u)"
rc=0
sudo -n unshare --mount --propagation private -- /bin/bash -s -- \
  "$old" "$candidate" "$version" "$policy" "$caller" "$namespace" "$checkout" "$old_version" "$baseline" "$arch" <<'ROOT' || rc=$?
set -euo pipefail
old="$1"; candidate="$2"; version="$3"; policy="$4"; caller="$5"; outside="$6"; checkout="$7"
old_version="$8"; baseline="$9"; arch="${10}"
test "$(id -u)" = 0
test "$SUDO_UID" = "$caller"
test "$(readlink /proc/self/ns/mnt)" != "$outside"
test "$(findmnt -T /run -no TARGET)" = /run
test "$(stat -c %u /run)" = 0
test ! -L /run
test -d /tmp; test ! -L /tmp
test "$(stat -c '%u:%a' /opt)" = 0:755
test ! -L /opt
for path in /opt/linux-host-agent /var/lib/linux-host-agent \
  /var/lib/linux-host-agent-installer /var/lib/computer-host-installer \
  /var/backups/linux-host-agent /usr/libexec/computer-host-lan \
  /usr/libexec/computer-host-lan.previous /usr/libexec/computer-host-lan.next \
  /usr/libexec/computer-host-lan.failed /usr/libexec/computer-host-lan-handoff \
  /etc/systemd/system/linux-host-agent.service \
  /etc/systemd/system/linux-host-agent-power.socket \
  /etc/systemd/system/linux-host-agent-power.service \
  /etc/systemd/system/linux-host-agent.service.d/enable-power.conf \
  /etc/systemd/system/linux-host-agent.service.d/90-wol-interface.conf \
  /etc/avahi/services/linux-host-agent.service; do
  test ! -e "$path"; test ! -L "$path"
done
if systemctl is-active --quiet linux-host-agent.service || systemctl is-active --quiet linux-host-agent-power.socket; then exit 1; fi
umask 077
probe=$(mktemp -d /run/chl-pilot-upgrade.XXXXXXXX)
trap 'rm -rf -- "$probe"' EXIT
probe_execution() {
  python3 -I -S -B - "$1" <<'PY'
import errno, os, shutil, subprocess, sys, tempfile
for mount in ("/run", "/tmp"):
    noexec = bool(os.statvfs(mount).f_flag & os.ST_NOEXEC)
    assert noexec == (sys.argv[1] == "noexec")
    with tempfile.TemporaryDirectory(prefix="chl-pilot-exec-", dir=mount) as root:
        path = os.path.join(root, "probe")
        shutil.copyfile("/bin/true", path)
        os.chmod(path, 0o700)
        try:
            subprocess.run([path], check=True)
        except OSError as exc:
            assert noexec and exc.errno == errno.EACCES
        else:
            assert not noexec
    print("PASS root execution policy: " + mount + " " + sys.argv[1])
PY
}
mount -o remount,bind,nosuid,nodev,exec /run
mount --bind /tmp /tmp
mount -o remount,bind,nosuid,nodev,exec /tmp
probe_execution exec
python3 -I -S -B - <<'PY' > "$probe/nics"
from pathlib import Path
import re
for p in sorted(Path("/sys/class/net").iterdir()):
    n = p.name
    if n in (".", "..", "lo") or n.startswith("-") or not re.fullmatch(r"[A-Za-z0-9_.-]{1,15}", n):
        continue
    if ((p / "type").read_text().strip() == "1" and (p / "device").exists()
            and not (p / "wireless").exists() and not (p / "phy80211").exists()
            and "DEVTYPE=wlan" not in (p / "uevent").read_text().splitlines()):
        print(n)
PY

snapshot_wol() {
  python3 -I -S -B - "$probe/nics" <<'PY'
import hashlib, json, os, re, stat, subprocess, sys
from pathlib import Path
def snapshot(root):
    root = Path(root)
    if not os.path.lexists(root):
        return None
    assert root.is_dir() and not root.is_symlink()
    out = {}
    for p in sorted(root.rglob("*")):
        s = p.lstat()
        if stat.S_ISLNK(s.st_mode):
            data = ("link", os.readlink(p))
        elif stat.S_ISREG(s.st_mode):
            data = ("file", hashlib.sha256(p.read_bytes()).hexdigest())
        elif stat.S_ISDIR(s.st_mode):
            data = ("dir", "")
        else:
            raise SystemExit("Unexpected network configuration file type")
        out[str(p.relative_to(root))] = (s.st_uid, s.st_gid, stat.S_IMODE(s.st_mode), data)
    return out
runtime = {}
for nic in Path(sys.argv[1]).read_text().splitlines():
    runtime[nic] = None
    for args in (["ethtool", nic], ["ethtool", "--disable-netlink", nic]):
        p = subprocess.run(args, capture_output=True, text=True, timeout=10,
                           env={"PATH":"/usr/sbin:/usr/bin:/sbin:/bin","LC_ALL":"C"})
        if p.returncode:
            continue
        supported = re.findall(r"(?m)^\s*Supports Wake-on:\s*(\S+)\s*$", p.stdout)
        current = re.findall(r"(?m)^\s*Wake-on:\s*(\S+)\s*$", p.stdout)
        if (len(supported) == len(current) == 1 and
                all(re.fullmatch(r"(?:d|[pumbagfs]+)", x) for x in supported + current)):
            runtime[nic] = [supported[0], current[0]]
            break
print(json.dumps({"runtime":runtime, "persistent": {
    p: snapshot(p) for p in ("/etc/systemd/network",
        "/etc/NetworkManager/system-connections",
        "/run/NetworkManager/system-connections",
        "/var/lib/linux-host-agent-installer/wol")}}, sort_keys=True))
PY
}
snapshot_wol > "$probe/wol-before.json"
check_wol() {
  snapshot_wol > "$probe/wol-current.json"
  cmp -s "$probe/wol-before.json" "$probe/wol-current.json" || { echo 'Observed network/WOL state changed' >&2; return 1; }
}
check_reply() {
  local binary="$1" operation="$2" expected="$3" rc=0
  shift 3
  sudo -n -H -u "#$caller" -- /usr/bin/env TMPDIR=/tmp "$binary" cli "$operation" "$@" --elevation sudo </dev/null > "$probe/reply.json" || rc=$?
  python3 -I -S -B - "$probe/reply.json" "$operation" "$expected" "$rc" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
operation, expected, rc = sys.argv[2:]
print({k:d.get(k) for k in ("operation","status","error_code","privileged_transaction_state")})
assert rc == "0", f"{operation}: installer exit code {rc}"
assert d["schema_version"] == 1, f"{operation}: reply schema mismatch"
assert d["operation"] == operation, f"{operation}: reply operation mismatch"
assert d["status"] == expected, f"{operation}: expected status {expected}"
assert not d.get("error_code"), f"{operation}: unexpected error code"
assert d["secrets_included"] is False, f"{operation}: secret-free reply required"
if operation == "status":
    assert d["privileged_transaction_state"] == "none", "Unresolved privileged transaction"
if operation == "restore":
    assert d["credential_continuity"] == "verified", "Restore credential continuity not verified"
if operation == "recover":
    assert d["recovery_status"] in ("nothing_to_recover", "cleaned"), "Unexpected recovery status"
PY
}
identity=/var/lib/linux-host-agent/installation-id
key=/var/lib/linux-host-agent/control-token
agent=/opt/linux-host-agent/linux_host_agent.py
power_helper=/opt/linux-host-agent/power_helper.py
helper=/usr/libexec/computer-host-lan
staging=/usr/libexec/computer-host-lan-handoff
fingerprint() { sha256sum -- "$1" | cut -d' ' -f1; }
check_continuity() {
  test "$(fingerprint "$identity")" = "$id_hash" || { echo 'Installation identity changed' >&2; return 1; }
  test "$(fingerprint "$key")" = "$key_hash" || { echo 'Control key changed' >&2; return 1; }
}
check_clean() {
  check_reply "$1" status passed
  test "$(stat -c '%u:%a' "$staging")" = 0:700
  test -z "$(find "$staging" -mindepth 1 -maxdepth 1 -print -quit)"
  for path in "$helper.previous" "$helper.next" "$helper.failed"; do test ! -e "$path"; test ! -L "$path"; done
}
check_runtime() {
  systemctl is-active --quiet linux-host-agent.service
  systemctl is-enabled --quiet linux-host-agent.service
  test "$(systemctl show linux-host-agent-power.socket -p ActiveState --value)" = inactive
  test "$(systemctl is-enabled linux-host-agent-power.socket || true)" = disabled
  if systemctl is-active --quiet linux-host-agent-power.service; then exit 1; fi
  for path in /etc/systemd/system/linux-host-agent.service.d/enable-power.conf \
      /etc/systemd/system/linux-host-agent.service.d/90-wol-interface.conf; do
    test ! -e "$path"; test ! -L "$path"
  done
  python3 -I -S -B - "$1" "$2" "$identity" "$baseline" "$arch" <<'PY'
import json, sys, time, urllib.error, urllib.request
from pathlib import Path
phase, version, id_path, baseline, arch = sys.argv[1:]
expected_id = Path(id_path).read_text().strip()
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
def get(path):
    with opener.open("http://127.0.0.1:8765/v2/" + path, timeout=2) as reply:
        return json.load(reply)
for _ in range(25):
    try:
        info, health, metrics = (get(p) for p in ("info","health","metrics"))
        for response in (info,health,metrics):
            assert response["protocol"] == "computer-host-agent" and response["api_version"] == 2
            assert response["id"] == expected_id and response["platform"] == "linux"
        assert info["agent_version"] == version and info["power_actions"] == []
        assert health["status"] == "running"
        assert metrics["memory_total_bytes"] > 0 and metrics["disk_root_total_bytes"] > 0
        assert metrics["uptime_seconds"] >= 0
        if phase == "historical" and baseline == "beta.1":
            assert "hardware-capabilities-v1" not in info["features"] and "hardware" not in info
        else:
            assert "hardware-capabilities-v1" in info["features"]
            h = info["hardware"]
            assert h["architecture"] == arch and h["architecture_state"] == "supported"
            assert h["userspace_bits"] == 64
            if arch == "arm64":
                assert h["wake_on_lan"] == "unknown"
            else:
                assert h["wake_on_lan"] in ("supported", "unsupported", "unknown")
            assert h["suspend"] in ("unknown","unsupported")
            assert "wol-metadata" in info["features"]
        break
    except (OSError, ValueError, AssertionError, KeyError):
        time.sleep(1)
else:
    raise SystemExit("Expected monitoring-only runtime unavailable: " + phase)
try:
    get("challenge")
except urllib.error.HTTPError as e:
    assert e.code == 403
    e.close()
else:
    raise SystemExit("Unexpected enabled power challenge")
print("PASS monitoring-only identity, telemetry, metadata and disabled challenge: " + phase)
PY
  check_wol
}
managed=(
  "$agent" "$power_helper"
  /etc/systemd/system/linux-host-agent.service
  /etc/systemd/system/linux-host-agent-power.service
  /etc/systemd/system/linux-host-agent-power.socket
  /etc/avahi/services/linux-host-agent.service
)
check_reply "$old" install installed --confirm INSTALL --power disable --wol keep
check_runtime historical "$old_version"
check_clean "$old"
id_hash=$(fingerprint "$identity")
key_hash=$(fingerprint "$key")
for path in "${managed[@]}"; do sha256sum -- "$path"; done > "$probe/old-files"
check_reply "$old" backups passed
cp "$probe/reply.json" "$probe/before-backups"
if [ "$policy" = noexec ]; then
  mount -o remount,bind,nosuid,nodev,noexec /run
  mount -o remount,bind,nosuid,nodev,noexec /tmp
fi
probe_execution "$policy"
check_candidate_payload() {
  local rel="$checkout/computer-host-lan/linux-installer/bundle"
  cmp -s "$agent" "$rel/agent/linux_host_agent.py"
  cmp -s "$power_helper" "$rel/agent/power_helper.py"
  cmp -s "$helper/installer_transaction.py" "$rel/scripts/installer_transaction.py"
  cmp -s "$helper/installer_root.py" "$rel/scripts/installer_root.py"
}
check_reply "$candidate" upgrade installed --confirm UPGRADE --power preserve --wol keep
check_runtime candidate "$version"
check_continuity
check_clean "$candidate"
check_candidate_payload
check_reply "$candidate" backups passed
python3 -I -S -B - "$probe/before-backups" "$probe/reply.json" "$old_version" > "$probe/selection" <<'PY'
import json, sys
before, after = (json.load(open(p))["backups"] for p in sys.argv[1:3])
known = {x["name"] for x in before}
new = [x for x in after if x["name"] not in known]
assert len(new) == 1, f"Expected exactly one newly created historical snapshot, got {len(new)}"
item = new[0]
# Diagnostics go to stderr, NOT the private name/digest selection file.
print("Historical snapshot summary:", {k: item.get(k) for k in
      ("version", "power", "coverage", "agent_active", "agent_enabled")},
      file=sys.stderr, flush=True)
assert item["version"] == sys.argv[3], "Historical snapshot agent version mismatch"
# Preserve on a disabled installation omits the power drop-in from
# generate_plan, so the snapshot records neither presence nor absence.
assert item["power"] == "keep", "Historical snapshot must preserve the existing power choice"
assert item["coverage"] == "partial", "Historical preserve snapshot must have partial coverage"
assert item["agent_active"] is True, "Historical agent was not active at capture"
assert item["agent_enabled"] is True, "Historical agent was not enabled at capture"
print(item["name"], item["digest"])
PY
read -r name digest < "$probe/selection"
check_reply "$candidate" restore restored --backup "$name" --backup-digest "$digest" --confirm RESTORE
check_runtime historical "$old_version"
check_continuity
check_clean "$candidate"
sha256sum --check --status "$probe/old-files" || { echo 'Restored historical managed-file bytes differ' >&2; exit 1; }
echo 'PASS exact historical managed-file bytes restored'
cmp -s "$helper/installer_transaction.py" "$checkout/computer-host-lan/linux-installer/bundle/scripts/installer_transaction.py" || { echo 'Protected installer transaction engine changed during restore' >&2; exit 1; }
cmp -s "$helper/installer_root.py" "$checkout/computer-host-lan/linux-installer/bundle/scripts/installer_root.py" || { echo 'Protected installer root helper changed during restore' >&2; exit 1; }
echo 'PASS current protected installer helper retained after restore'
check_reply "$candidate" upgrade installed --confirm UPGRADE --power preserve --wol keep
check_runtime candidate "$version"
check_continuity
check_clean "$candidate"
check_candidate_payload
check_reply "$candidate" repair installed --confirm REPAIR --power preserve --wol keep
check_runtime candidate "$version"
check_continuity
check_clean "$candidate"
check_reply "$candidate" recover passed --confirm RECOVER
check_clean "$candidate"
check_reply "$candidate" uninstall uninstalled --confirm UNINSTALL
check_continuity
check_wol
check_clean "$candidate"
test ! -e "$agent"
if systemctl is-active --quiet linux-host-agent.service || systemctl is-active --quiet linux-host-agent-power.socket; then exit 1; fi
python3 -I -S -B - "$probe/wol-before.json" <<'PY'
import json, sys
d=json.load(open(sys.argv[1]))
n=len(d["runtime"]); observed=sum(v is not None for v in d["runtime"].values())
print(f"WOL runtime observed: {observed}/{n} eligible wired adapters; physical Pi WOL NOT QUALIFIED")
PY
echo "PASS published $baseline ($arch) -> assembled candidate -> historical restore -> re-upgrade -> repair -> uninstall ($policy private namespace)"
ROOT
test "$(findmnt -T /run -no OPTIONS)" = "$before_run" || { echo 'Outer /run mount flags changed' >&2; exit 1; }
test "$(findmnt -T /tmp -no OPTIONS)" = "$before_tmp" || { echo 'Outer /tmp mount flags changed' >&2; exit 1; }
echo 'PASS outer mount flags unchanged'
test "$rc" = 0
