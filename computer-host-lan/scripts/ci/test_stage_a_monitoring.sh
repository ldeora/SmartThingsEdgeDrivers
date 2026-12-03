#!/bin/bash
# Exact assembled ARM64 candidate, fresh monitoring-only installation.
# Disposable GitHub-hosted CI only. No authenticated power request or WOL send.
set -euo pipefail
test "$GITHUB_ACTIONS" = true
test "$RUNNER_ENVIRONMENT" = github-hosted
test "$(uname -m)" = aarch64
test "$(id -u)" -ne 0
test -d /run/systemd/system
test "$#" = 2
integration="$1"
version="$2"
test "$integration" = "$(python3 -c 'import json; print(json.load(open("computer-host-lan/release.json"))["integration"])')"
test "$version" = "$(python3 -c 'import json; print(json.load(open("computer-host-lan/release.json"))["agent"])')"
candidate="$RUNNER_TEMP/qualified-candidate/computer-host-lan-v$integration-linux-arm64-unsigned-installer"
test -f "$candidate"
test ! -L "$candidate"
test "$(stat -c %u "$candidate")" = "$(id -u)"
(cd "$RUNNER_TEMP/qualified-candidate"; sha256sum -c SHA256SUMS.txt)
chmod 0700 "$candidate"
umask 077
probe=$(mktemp -d "$RUNNER_TEMP/chl-stage-a.XXXXXXXX")
trap 'rm -rf -- "$probe"' EXIT
agent=linux-host-agent.service
socket=linux-host-agent-power.socket
for p in /opt/linux-host-agent /var/lib/linux-host-agent \
    /var/lib/linux-host-agent-installer /var/lib/computer-host-installer \
    /var/backups/linux-host-agent /usr/libexec/computer-host-lan \
    /usr/libexec/computer-host-lan-handoff; do
  test ! -e "$p"
  test ! -L "$p"
done
if systemctl is-active --quiet "$agent" || systemctl is-active --quiet "$socket" ||
    systemctl is-enabled --quiet "$agent" || systemctl is-enabled --quiet "$socket"; then
  echo 'Unexpected managed unit activity before fresh install' >&2
  exit 1
fi

# Match the installer's wired hardware predicate, not interface names or MACs.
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

# Ownership inspection is distinct from the actual runtime WOL setting.
# No raw installer replies, MACs, profiles, or configuration digests in logs.
check_wol_ownership() {
  local nic count=0
  local phase="$1"
  while IFS= read -r nic; do
    "$candidate" cli wol-check --wol-interface "$nic" --elevation sudo > "$probe/wol.json"
    python3 -I -S -B - "$probe/wol.json" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    d = json.load(f)
assert d["schema_version"] == 1 and d["operation"] == "wol-check"
assert d["status"] == "passed" and d["wol_status"] == "not_managed"
assert d["secrets_included"] is False
PY
    count=$((count + 1))
  done < "$probe/nics"
  if [ "$count" -eq 0 ]; then
    printf 'NOT QUALIFIED: %s wol-check not exercised (0 eligible wired adapters)\n' "$phase"
  else
    printf 'PASS %s wol-check: %s eligible wired adapters, all not_managed\n' "$phase" "$count"
  fi
}
# Compare all persistent systemd-network and NetworkManager configuration,
# including symlink targets, without printing file names or bytes. Observe
# runtime WOL where ethtool supplies valid fields. Unknown is not a pass.
snapshot_wol() {
  sudo -n python3 -I -S -B - "$probe/nics" <<'PY'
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
check_wol_ownership before
snapshot_wol > "$probe/before.json"
# A read-only ownership check must not create retained agent state.
test ! -e /var/lib/linux-host-agent
test ! -L /var/lib/linux-host-agent

"$candidate" cli plan --action install --power disable --wol keep > "$probe/plan.json"
python3 -I -S -B - "$probe/plan.json" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    d = json.load(f)
assert d["schema_version"] == 1 and d["operation"] == "plan"
assert d["status"] == "planned" and d["planned_action"] == "install"
assert d["secrets_included"] is False
PY
"$candidate" cli install --confirm INSTALL --power disable --wol keep --elevation sudo > "$probe/install.json"
python3 -I -S -B - "$probe/install.json" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    d = json.load(f)
assert d["schema_version"] == 1 and d["operation"] == "install"
assert d["status"] == "installed" and not d.get("error_code")
assert d["secrets_included"] is False
PY
systemctl is-active --quiet "$agent"
systemctl is-enabled --quiet "$agent"
test "$(systemctl show "$socket" -p ActiveState --value)" = inactive
test "$(systemctl is-enabled "$socket" || true)" = disabled
echo 'PASS fresh monitoring-only install; power socket inactive and disabled'
for p in /etc/systemd/system/linux-host-agent.service.d/90-wol-interface.conf \
    /etc/systemd/system/linux-host-agent.service.d/enable-power.conf; do
  test ! -e "$p"
  test ! -L "$p"
done
echo 'PASS WOL interface and power opt-in drop-ins absent'

# Verify healthy protocol v2 monitoring before exercising refusal. Requests
# deliberately omit credentials/signatures and never obtain a valid nonce.
python3 -I -S -B - "$version" <<'PY'
import json, sys, time, urllib.error, urllib.request
base = "http://127.0.0.1:8765/v2/"
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
def get(path):
    with opener.open(base + path, timeout=2) as reply:
        return json.load(reply)
for _ in range(25):
    try:
        info, health, metrics = (get(p) for p in ("info", "health", "metrics"))
        assert info["protocol"] == "computer-host-agent" and info["api_version"] == 2
        assert info["agent_version"] == sys.argv[1] and info["platform"] == "linux"
        assert info["power_actions"] == []
        assert health["status"] == "running" and health["id"] == info["id"]
        assert metrics["id"] == info["id"] and metrics["platform"] == "linux"
        assert metrics["memory_total_bytes"] > 0 and metrics["disk_root_total_bytes"] > 0
        assert metrics["uptime_seconds"] >= 0
        break
    except (OSError, ValueError, AssertionError, KeyError):
        time.sleep(1)
else:
    raise SystemExit("Expected monitoring-only runtime unavailable")
def refused(path, method):
    req = urllib.request.Request(base + path, method=method,
                                 data=b"" if method == "POST" else None)
    try:
        with opener.open(req, timeout=2):
            raise SystemExit("Unexpected success from disabled power endpoint")
    except urllib.error.HTTPError as e:
        assert e.code == 403
        assert json.load(e)["error"] == "power control disabled"
        e.close()
    print("PASS HTTP 403 " + method + " /v2/" + path)
refused("challenge", "GET")
for action in ("shutdown", "reboot", "suspend"):
    refused("power/" + action, "POST")
assert get("health")["status"] == "running"
PY
check_wol_ownership after
snapshot_wol > "$probe/after.json"
python3 -I -S -B - "$probe/before.json" "$probe/after.json" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    before = json.load(f)
with open(sys.argv[2]) as f:
    after = json.load(f)
assert before == after, "Observed WOL or persistent network configuration changed"
print("PASS persistent network configuration and installer WOL ownership files unchanged")
eligible = len(before["runtime"])
observed = sum(v is not None for v in before["runtime"].values())
print(f"WOL runtime observation: {observed}/{eligible} eligible wired adapters")
if not eligible:
    print("NOT QUALIFIED: no eligible wired adapter; hardware WOL observation not exercised")
elif observed != eligible:
    print("NOT QUALIFIED: incomplete hardware WOL observation; physical Pi check required")
else:
    print("PASS observed hosted NIC WOL modes unchanged (not physical Pi evidence)")
PY
"$candidate" cli status --elevation sudo > "$probe/status.json"
python3 -I -S -B - "$probe/status.json" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    d = json.load(f)
assert d["privileged_transaction_state"] == "none"
assert d["secrets_included"] is False
PY
"$candidate" cli uninstall --confirm UNINSTALL --elevation sudo > "$probe/uninstall.json"
python3 -I -S -B - "$probe/uninstall.json" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    d = json.load(f)
assert d["status"] == "uninstalled" and d["secrets_included"] is False
PY
if systemctl is-active --quiet "$agent" || systemctl is-active --quiet "$socket" ||
    systemctl is-enabled --quiet "$agent" || systemctl is-enabled --quiet "$socket"; then
  echo 'Unexpected managed unit activity after uninstall' >&2
  exit 1
fi
echo 'PASS Stage A fresh monitoring-only qualification; no authenticated power or Wake request'
