#!/bin/sh
# Real systemd upgrade on a disposable GitHub-hosted VM only.
set -eu
test "$GITHUB_ACTIONS" = true
test "$RUNNER_ENVIRONMENT" = github-hosted
test -d /run/systemd/system
test "$(id -u)" -ne 0
sudo -n true
test ! -e /opt/linux-host-agent
test ! -e /var/lib/linux-host-agent
cd "$RUNNER_TEMP"
old=computer-host-lan-v1.0.0-rc.3-linux-x64-unsigned-installer
curl --fail --location --retry 3 --silent --show-error \
  "https://github.com/ldeora/SmartThingsEdgeDrivers/releases/download/computer-host-lan-v1.0.0-rc.3/$old" -o "$old"
printf '%s  %s\n' 4334d16bf147f43fca4adc9f9a2c22d4e97855853915c9acdde063bd977a84bf "$old" | sha256sum -c -
candidate="$RUNNER_TEMP/qualified-candidate/computer-host-lan-v$1-linux-x64-unsigned-installer"
(cd "$RUNNER_TEMP/qualified-candidate"; sha256sum -c SHA256SUMS.txt)
chmod u+x "$old" "$candidate"
dropin=/etc/systemd/system/linux-host-agent.service.d/enable-power.conf
identity=/var/lib/linux-host-agent/installation-id
key=/var/lib/linux-host-agent/control-token
unit=/etc/systemd/system/linux-host-agent.service
# Compare credentials privately; do not print their contents or hashes.
fingerprint() {
  digest_line=$(sudo -n sha256sum "$1") || return 1
  printf '%s\n' "$digest_line" | cut -d' ' -f1
}
check_runtime() {
  systemctl is-active --quiet linux-host-agent.service
  systemctl is-enabled --quiet linux-host-agent.service
  systemctl is-active --quiet linux-host-agent-power.socket
  systemctl is-enabled --quiet linux-host-agent-power.socket
  python3 - "$1" <<'PY'
import json, sys, urllib.request, time
for attempt in range(25):
    try:
        def get(path):
            with urllib.request.urlopen("http://127.0.0.1:8765/v2/" + path, timeout=2) as reply:
                return json.load(reply)
        info = get("info")
        health = get("health")
        assert info["protocol"] == "computer-host-agent" and info["api_version"] == 2
        assert info["platform"] == "linux" and info["agent_version"] == sys.argv[1]
        expected = {"shutdown", "reboot", "suspend"} if sys.argv[1] == "0.4.7-rc.3" else {"shutdown", "reboot"}
        assert set(info["power_actions"]) == expected
        assert health["status"] == "running" and health["id"] == info["id"]
        assert get("challenge")["nonce"]
        break
    except (OSError, ValueError, AssertionError, KeyError):
        time.sleep(1)
else:
    raise SystemExit("Expected runtime/power challenge unavailable")
print("PASS Linux runtime, power advertisement and challenge: " + sys.argv[1])
PY
}
check_status() {
  "$candidate" cli status --elevation sudo > status.json
  python3 -c 'import json; d=json.load(open("status.json")); assert d["privileged_transaction_state"] == "none"'
}
check_continuity() {
  test "$(fingerprint "$identity")" = "$id_hash"
  test "$(fingerprint "$key")" = "$key_hash"
}
"./$old" cli install --confirm INSTALL --power enable --wol leave --elevation sudo
check_runtime 0.4.7-rc.3
sudo -n grep -q '^ExecStart=.*--enable-power-control$' "$dropin"
id_hash=$(fingerprint "$identity")
key_hash=$(fingerprint "$key")
old_dropin=$(fingerprint "$dropin")
old_unit=$(fingerprint "$unit")
old_agent=$(fingerprint /opt/linux-host-agent/linux_host_agent.py)
"$candidate" cli upgrade --confirm UPGRADE --power preserve --wol keep --elevation sudo
check_runtime "$2"
check_continuity
check_status
sudo -n grep -Fxq 'Environment=LINUX_HOST_ENABLE_POWER=1' "$dropin"
if sudo -n grep -q '^ExecStart=' "$dropin"; then
  echo 'Legacy ExecStart override remains after upgrade' >&2
  exit 1
fi
systemctl show linux-host-agent.service -p ExecStart -p Environment
systemctl show linux-host-agent.service -p Environment --value | grep -qw 'LINUX_HOST_ENABLE_POWER=1'
start=$(systemctl show linux-host-agent.service -p ExecStart --value)
case "$start" in
  *'/opt/linux-host-agent/linux_host_agent.py --bind 0.0.0.0 --port 8765'*) ;;
  *) echo 'Unexpected effective ExecStart' >&2; exit 1 ;;
esac
case "$start" in
  *'--enable-power-control'*) echo 'Legacy power flag remains' >&2; exit 1 ;;
esac
"$candidate" cli backups --elevation sudo > backups.json
python3 - > backup-selection.txt <<'PY'
import json
d=json.load(open("backups.json"))
assert d["status"] == "passed"
matches=[x for x in d["backups"] if x["version"] == "0.4.7-rc.3" and x["power"] == "enabled"]
assert len(matches) == 1, "Expected exactly one rc.3 power-enabled snapshot"
print(matches[0]["name"], matches[0]["digest"])
PY
read -r name digest < backup-selection.txt
"$candidate" cli restore --backup "$name" --backup-digest "$digest" --confirm RESTORE --elevation sudo
check_runtime 0.4.7-rc.3
check_continuity
check_status
test "$(fingerprint "$dropin")" = "$old_dropin"
test "$(fingerprint "$unit")" = "$old_unit"
test "$(fingerprint /opt/linux-host-agent/linux_host_agent.py)" = "$old_agent"
"$candidate" cli upgrade --confirm UPGRADE --power preserve --wol keep --elevation sudo
check_runtime "$2"
check_continuity
check_status
echo 'PASS published rc.3 -> candidate -> historical rc.3 restore -> candidate'
