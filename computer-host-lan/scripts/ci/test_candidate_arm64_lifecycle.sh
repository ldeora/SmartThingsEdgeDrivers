#!/bin/sh
# Exercise the exact candidate on an isolated ARM64 GitHub-hosted systemd VM.
# No real reboot, shutdown, suspend or Wake-on-LAN action is invoked.
set -eu
test "$GITHUB_ACTIONS" = true
test "$RUNNER_ENVIRONMENT" = github-hosted
test "$(uname -m)" = aarch64
test -d /run/systemd/system
test "$(id -u)" -ne 0
sudo -n true
test ! -e /opt/linux-host-agent
test ! -e /var/lib/linux-host-agent
qualification_script="$(dirname "$(realpath "$0")")/qualify_suspend_inhibitors.py"
test -f "$qualification_script"
cd "$RUNNER_TEMP"
candidate="$RUNNER_TEMP/qualified-candidate/computer-host-lan-v$1-linux-arm64-unsigned-installer"
(cd "$RUNNER_TEMP/qualified-candidate"; sha256sum -c SHA256SUMS.txt)
chmod u+x "$candidate"
identity=/var/lib/linux-host-agent/installation-id
key=/var/lib/linux-host-agent/control-token

fingerprint() {
  digest_line=$(sudo -n sha256sum "$1") || return 1
  printf '%s\n' "$digest_line" | cut -d' ' -f1
}
check_status() {
  "$candidate" cli status --elevation sudo > status.json
  python3 -c 'import json; d=json.load(open("status.json")); assert d["privileged_transaction_state"] == "none"'
}
# Fixed, public filesystem metadata only: no content, keys, IDs or hashes.
# Capture on failure to locate a protection-check refusal or an
# interrupted transaction without adding noise to successful runs.
uninstall_diagnostics() {
  printf '%s\n' '=== Uninstall diagnostic: fixed managed paths ==='
  for path in / /opt /opt/linux-host-agent /opt/linux-host-agent/linux_host_agent.py \
      /etc /etc/avahi /etc/avahi/services /etc/avahi/services/linux-host-agent.service \
      /usr /usr/libexec /usr/libexec/computer-host-lan \
      /usr/libexec/computer-host-lan.previous /usr/libexec/computer-host-lan.next; do
    sudo -n stat -c '%n: type=%F uid=%u gid=%g mode=%a links=%h' -- "$path" 2>/dev/null || true
  done
  systemctl is-active linux-host-agent.service linux-host-agent-power.socket || true
  "$candidate" cli status --elevation sudo | python3 -c 'import json,sys; d=json.load(sys.stdin); print({k:d.get(k) for k in ("status","error_code","privileged_transaction_state")})' || true
}
uninstall_candidate() {
  if "$candidate" cli uninstall --confirm UNINSTALL --elevation sudo; then
    return 0
  else
    result=$?
    uninstall_diagnostics
    return "$result"
  fi
}
check_continuity() {
  test "$(fingerprint "$identity")" = "$id_hash"
  test "$(fingerprint "$key")" = "$key_hash"
}
# Observe the actual installed agent invocation, with its normal unit
# restrictions. Compare the fixed-enum diagnostic to the same installed
# probe outside the unit as linuxhost; never print raw journal or state.
check_hardware_probe() {
  invocation=$(systemctl show -p InvocationID --value linux-host-agent.service)
  test -n "$invocation"
  test "$(systemctl show -p ProtectKernelTunables --value linux-host-agent.service)" = yes
  test "$(systemctl show -p PrivateDevices --value linux-host-agent.service)" = yes
  sudo -n -u linuxhost /usr/bin/python3 -B -c 'import sys,json; sys.path.insert(0,"/opt/linux-host-agent"); import linux_host_agent as a; print(json.dumps(a.hardware_probe_summary(),sort_keys=True))' > hardware-outside.json
  # Startup diagnostics now run asynchronously; wait for the actual invocation.
  attempts=0
  until sudo -n journalctl -b "_SYSTEMD_INVOCATION_ID=$invocation" --no-pager -o cat | grep -q '^Computer Host suspend policy probe: '; do
    attempts=$((attempts + 1))
    test "$attempts" -lt 20
    sleep 1
  done
  sudo -n journalctl --sync
  sudo -n journalctl -b "_SYSTEMD_INVOCATION_ID=$invocation" --no-pager -o cat | python3 -c '
import json, sys
prefix = "Computer Host hardware probe: "
lines = list(sys.stdin)
rows = [json.loads(line[len(prefix):]) for line in lines if line.startswith(prefix)]
assert len(rows) == 1, "expected exactly one diagnostic for current agent invocation"
policy_prefix = "Computer Host suspend policy probe: "
policies = [json.loads(line[len(policy_prefix):]) for line in lines if line.startswith(policy_prefix)]
assert len(policies) == 1, "expected one read-only policy diagnostic for current invocation"
actual = rows[0]
with open("hardware-outside.json") as f:
    outside = json.load(f)
assert actual == outside, "service sandbox probe differs from unprivileged host probe"
assert actual["architecture"] == "arm64" and actual["architecture_state"] == "supported"
assert actual["userspace_bits"] == 64
assert actual["access"]["power_state"] == "read", "kernel power state unreadable"
assert all(v in ("read", "absent", "unreadable", "invalid", "not_read") for v in actual["access"].values())
print("PASS ARM64 installed agent hardware probe under service sandbox:", json.dumps(actual, sort_keys=True))
policy = policies[0]
assert set(policy) == {"virtualization", "logind", "assessment"}
assert policy["assessment"] in ("unknown", "unavailable"), "hosted VM must not be a suspend candidate"
if actual["suspend"] == "unsupported":
    assert policy == {"virtualization": "not_checked", "logind": "not_checked", "assessment": "unavailable"}
else:
    assert policy["virtualization"] == "detected", "expected positive hosted virtualization detection in actual service"
    assert policy["logind"] in ("yes", "no", "challenge", "na", "inhibited", "inhibitor-blocked", "challenge-inhibitor-blocked", "unknown")
print("PASS ARM64 installed agent read-only suspend policy evidence:", json.dumps(policy, sort_keys=True))
'
  rm -f hardware-outside.json
}
# Socket activation and actual root-side read-only policy query. The only
# bytes sent are the dedicated status request; never send a power action.
check_root_suspend_status() {
  sudo -n -u linuxhost /usr/bin/python3 - <<'PY'
import json, socket
with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as conn:
    conn.settimeout(8)
    conn.connect("/run/linux-host-agent/power.sock")
    conn.sendall(b"suspend-status\n")
    data = b""
    while len(data) < 256 and not data.endswith(b"\n"):
        chunk = conn.recv(256 - len(data))
        if not chunk:
            break
        data += chunk
assert data.endswith(b"\n")
status = json.loads(data)
assert set(status) == {"kernel", "virtualization", "logind", "eligibility", "inhibitor_observation"}
assert status["kernel"] in ("supported", "unsupported", "unknown")
assert status["eligibility"] in ("unsupported", "unknown")
assert status["inhibitor_observation"] in ("blocked", "clear", "not_checked")
if status["kernel"] == "unsupported":
    assert status["virtualization"] == "not_checked" and status["logind"] == "not_checked"
else:
    assert status["virtualization"] == "detected"
    if status["kernel"] == "supported":
        assert status["inhibitor_observation"] in ("blocked", "clear"), "root sandbox blocking properties unavailable"
    assert status["logind"] in ("yes", "no", "challenge", "na", "inhibited",
                                "inhibitor-blocked", "challenge-inhibitor-blocked")
print("PASS ARM64 socket-activated root suspend status:", json.dumps(status, sort_keys=True))
PY
  systemctl is-active --quiet linux-host-agent-power.service
  test "$(systemctl show -p User --value linux-host-agent-power.service)" = root
  test "$(systemctl show -p ProtectKernelTunables --value linux-host-agent-power.service)" = yes
  test "$(systemctl show -p NoNewPrivileges --value linux-host-agent-power.service)" = yes
  test "$(systemctl show -p ProtectSystem --value linux-host-agent-power.service)" = strict
}
check_runtime() {
  systemctl is-active --quiet linux-host-agent.service
  systemctl is-enabled --quiet linux-host-agent.service
  if [ "$2" = enabled ]; then
    systemctl is-active --quiet linux-host-agent-power.socket
    systemctl is-enabled --quiet linux-host-agent-power.socket
  fi
  python3 - "$1" "$2" <<'PY'
import json, sys, time, urllib.request
for _ in range(25):
    try:
        def get(path):
            with urllib.request.urlopen("http://127.0.0.1:8765/v2/" + path, timeout=2) as reply:
                return json.load(reply)
        info = get("info")
        health = get("health")
        metrics = get("metrics")
        assert info["protocol"] == "computer-host-agent" and info["api_version"] == 2
        assert info["platform"] == "linux" and info["agent_version"] == sys.argv[1]
        assert "hardware-capabilities-v1" in info["features"]
        hardware = info["hardware"]
        assert hardware["architecture"] == "arm64"
        assert hardware["architecture_state"] == "supported" and hardware["userspace_bits"] == 64
        assert hardware["wake_on_lan"] == "unknown"
        assert hardware["suspend"] in ("unknown", "unsupported")
        assert "wol-metadata" in info["features"]
        assert health["status"] == "running" and health["id"] == info["id"]
        assert metrics["id"] == info["id"] and metrics["platform"] == "linux"
        assert metrics["memory_total_bytes"] > 0 and metrics["disk_root_total_bytes"] > 0
        assert metrics["uptime_seconds"] >= 0
        if sys.argv[2] == "enabled":
            assert set(info["power_actions"]) == {"shutdown", "reboot"}
            assert get("challenge")["nonce"]
        else:
            assert info["power_actions"] == []
        break
    except (OSError, ValueError, AssertionError, KeyError):
        time.sleep(1)
else:
    raise SystemExit("Expected ARM64 runtime unavailable")
print("PASS ARM64 runtime, telemetry and power policy: " + sys.argv[2])
PY
  check_hardware_probe
  if [ "$2" = enabled ]; then
    check_root_suspend_status
  fi
}
"$candidate" cli install --confirm INSTALL --power enable --wol leave --elevation sudo
check_runtime "$2" enabled
python3 -I -S -B "$qualification_script"
id_hash=$(fingerprint "$identity")
key_hash=$(fingerprint "$key")
check_status
"$candidate" cli repair --confirm REPAIR --power preserve --wol keep --elevation sudo
check_runtime "$2" enabled
check_continuity
check_status
uninstall_candidate
if systemctl is-active --quiet linux-host-agent.service || systemctl is-active --quiet linux-host-agent-power.socket; then
  echo 'Managed service or power socket still active after uninstall' >&2
  exit 1
fi
test ! -e /opt/linux-host-agent/linux_host_agent.py
test ! -e /etc/systemd/system/linux-host-agent.service
check_continuity
check_status
# A normal v2 uninstall retains its ownership record. REUSE is reserved
# for legacy retained state without that record; verify its refusal first.
if "$candidate" cli install --confirm REUSE --power disable --wol leave --elevation sudo > refused-reuse.json; then
  echo 'Unexpected legacy REUSE acceptance for retained v2 state' >&2
  exit 1
fi
python3 -c 'import json; d=json.load(open("refused-reuse.json")); assert d["status"] == "error" and d["operation"] == "install" and d["error_code"] == "preflight_failed"'
test ! -e /opt/linux-host-agent/linux_host_agent.py
test ! -e /etc/systemd/system/linux-host-agent.service
if systemctl is-active --quiet linux-host-agent.service || systemctl is-active --quiet linux-host-agent-power.socket; then
  echo 'Unexpected service activation after REUSE refusal' >&2
  exit 1
fi
check_continuity
check_status
echo 'PASS legacy REUSE refused for retained v2 state without mutation'
"$candidate" cli install --confirm INSTALL --power disable --wol leave --elevation sudo
check_runtime "$2" disabled
check_continuity
check_status
uninstall_candidate
check_continuity
check_status
echo 'PASS exact ARM64 candidate install, repair, uninstall, retained-state reinstall and final uninstall'
