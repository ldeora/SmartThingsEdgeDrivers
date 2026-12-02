#!/bin/bash
# Real native systemd lifecycle, only on disposable hosted CI VMs.
# AMD64: assembled checksum-verified asset. ARM64: native test-only build.
# No actual shutdown, reboot, suspend or Wake-on-LAN command is sent.
set -euo pipefail
test "$GITHUB_ACTIONS" = true
test "$RUNNER_ENVIRONMENT" = github-hosted
test "$(id -u)" -ne 0
test -d /run/systemd/system
test "$#" = 3
candidate="$1"
version="$2"
policy="$3"
case "$(uname -m)" in
  x86_64)
    integration=$(python3 -c 'import json; print(json.load(open("computer-host-lan/release.json"))["integration"])')
    test "$candidate" = "$RUNNER_TEMP/qualified-candidate/computer-host-lan-v$integration-linux-x64-unsigned-installer"
    (cd "$RUNNER_TEMP/qualified-candidate"; sha256sum -c SHA256SUMS.txt)
    ;;
  aarch64)
    test "$candidate" = "$RUNNER_TEMP/chl-arm64-NOT-FOR-RELEASE"
    test "$policy" = both
    ;;
  *) exit 2 ;;
esac
test "$version" = "$(python3 -c 'import json; print(json.load(open("computer-host-lan/release.json"))["agent"])')"
case "$policy" in run|tmp|both) ;; *) exit 2 ;; esac
test -f "$candidate"
test ! -L "$candidate"
test "$(stat -c %u "$candidate")" = "$(id -u)"
test "$(stat -c %a "$candidate")" = 700
before_run="$(findmnt -T /run -no OPTIONS)"
before_tmp="$(findmnt -T /tmp -no OPTIONS)"
caller="$(id -u)"
namespace="$(readlink /proc/self/ns/mnt)"

sudo -n unshare --mount --propagation private -- /bin/bash -s -- "$candidate" "$version" "$policy" "$caller" "$namespace" <<'ROOT'
set -euo pipefail
candidate="$1"
version="$2"
policy="$3"
caller="$4"
outside_namespace="$5"
test "$(id -u)" = 0
test "$SUDO_UID" = "$caller"
test "$caller" != 0
test "$(readlink /proc/self/ns/mnt)" != "$outside_namespace"
test "$(findmnt -T /run -no TARGET)" = /run
test "$(stat -c %u /run)" = 0
test ! -L /run
test -d /tmp
test ! -L /tmp
test -d /opt
test ! -L /opt
test "$(stat -c '%u:%a' /opt)" = 0:755
# Change per-mount VFS flags only within the private namespace.
case "$policy" in
  run) run_policy=noexec; tmp_policy=exec ;;
  tmp) run_policy=exec; tmp_policy=noexec ;;
  both) run_policy=noexec; tmp_policy=noexec ;;
  *) exit 2 ;;
esac
mount -o "remount,bind,nosuid,nodev,$run_policy" /run
mount --bind /tmp /tmp
mount -o "remount,bind,nosuid,nodev,$tmp_policy" /tmp
for path in /run /tmp; do
  findmnt -T "$path" -no TARGET,FSTYPE,OPTIONS
done
python3 -I -S -B - "$run_policy" "$tmp_policy" <<'PY'
import errno, os, shutil, subprocess, sys, tempfile
for mount, policy in zip(("/run", "/tmp"), sys.argv[1:]):
    noexec = bool(os.statvfs(mount).f_flag & os.ST_NOEXEC)
    assert noexec == (policy == "noexec")
    with tempfile.TemporaryDirectory(prefix="chl-lifecycle-probe-", dir=mount) as root:
        path = os.path.join(root, "probe")
        shutil.copyfile("/bin/true", path)
        os.chmod(path, 0o700)
        try:
            subprocess.run([path], check=True)
        except OSError as exc:
            assert noexec and exc.errno == errno.EACCES
        else:
            assert not noexec
    print("PASS actual root execution policy: " + mount + " " + policy)
PY

probe="$(mktemp -d /run/chl-native-lifecycle.XXXXXXXX)"
staging=/usr/libexec/computer-host-lan-handoff
identity=/var/lib/linux-host-agent/installation-id
key=/var/lib/linux-host-agent/control-token
agent_unit=linux-host-agent.service
socket_unit=linux-host-agent-power.socket
managed_paths=(
  /opt/linux-host-agent/linux_host_agent.py
  /opt/linux-host-agent/power_helper.py
  /etc/systemd/system/linux-host-agent.service
  /etc/systemd/system/linux-host-agent-power.service
  /etc/systemd/system/linux-host-agent-power.socket
  /etc/systemd/system/linux-host-agent.service.d/enable-power.conf
  /etc/systemd/system/linux-host-agent.service.d/90-wol-interface.conf
  /etc/avahi/services/linux-host-agent.service
)
cleanup() {
  result=$?
  if [ "$result" != 0 ]; then
    # Fixed public metadata only, never journal contents or credential data.
    for path in /opt /opt/linux-host-agent /usr/libexec/computer-host-lan \
        /usr/libexec/computer-host-lan.previous /usr/libexec/computer-host-lan.next \
        "$staging" /etc/systemd/system /etc/avahi/services; do
      stat -c '%n: type=%F uid=%u gid=%g mode=%a' -- "$path" 2>/dev/null || true
    done
    systemctl is-active "$agent_unit" "$socket_unit" || true
  fi
  rm -f -- "$probe/reply.json" "$probe/preview.txt"
  rmdir -- "$probe"
  return "$result"
}
trap cleanup EXIT
as_user() {
  sudo -n -H -u "#$caller" -- /usr/bin/env TMPDIR=/tmp "$candidate" "$@"
}
check_reply() {
  local operation="$1" expected="$2" rc=0
  shift 2
  as_user cli "$operation" "$@" </dev/null > "$probe/reply.json" || rc=$?
  python3 -I -S -B - "$probe/reply.json" "$operation" "$expected" "$rc" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    d = json.load(f)
operation, expected, rc = sys.argv[2:]
# Only fixed public diagnostic enums, no full reply or credentials.
print({k:d.get(k) for k in ("operation","status","error_code",
                           "privileged_transaction_state","recovery_status")})
assert d["schema_version"] == 1 and d["operation"] == operation
assert d["secrets_included"] is False
if expected == "refused-reuse":
    assert rc == "1" and d["status"] == "error" and d["error_code"] == "preflight_failed"
else:
    assert rc == "0" and d["status"] == expected and not d.get("error_code")
    if operation == "status":
        assert d["privileged_transaction_state"] == "none"
    if operation == "recover":
        assert d["recovery_status"] in ("nothing_to_recover", "cleaned")
PY
}
check_status() {
  check_reply status passed --elevation sudo
  test "$(stat -c '%u:%a' "$staging")" = 0:700
  test -z "$(find "$staging" -mindepth 1 -maxdepth 1 -print -quit)"
  test ! -e /usr/libexec/computer-host-lan.previous
  test ! -e /usr/libexec/computer-host-lan.next
}
check_recover() {
  check_reply recover passed --confirm RECOVER --elevation sudo
  check_status
}
fingerprint() {
  local line
  line=$(sha256sum -- "$1")
  printf '%s\n' "$line" | cut -d' ' -f1
}
check_continuity() {
  test "$(fingerprint "$identity")" = "$id_hash"
  test "$(fingerprint "$key")" = "$key_hash"
}
check_uninstalled() {
  local path
  for path in "${managed_paths[@]}"; do
    test ! -e "$path"
    test ! -L "$path"
  done
  if systemctl is-active --quiet "$agent_unit" || systemctl is-active --quiet "$socket_unit" ||
      systemctl is-enabled --quiet "$agent_unit" || systemctl is-enabled --quiet "$socket_unit"; then
    echo 'Unexpected managed unit activity or enablement' >&2
    exit 1
  fi
}
check_runtime() {
  local power="$1"
  systemctl is-active --quiet "$agent_unit"
  systemctl is-enabled --quiet "$agent_unit"
  if [ "$power" = enabled ]; then
    systemctl is-active --quiet "$socket_unit"
    systemctl is-enabled --quiet "$socket_unit"
  else
    if systemctl is-active --quiet "$socket_unit" || systemctl is-enabled --quiet "$socket_unit"; then
      echo 'Monitoring-only install activated the power socket' >&2
      exit 1
    fi
  fi
  python3 -I -S -B - "$version" "$power" <<'PY'
import json, sys, time, urllib.request
for _ in range(25):
    try:
        def get(path):
            with urllib.request.urlopen("http://127.0.0.1:8765/v2/" + path, timeout=2) as reply:
                return json.load(reply)
        info, health, metrics = (get(p) for p in ("info","health","metrics"))
        assert info["protocol"] == "computer-host-agent" and info["api_version"] == 2
        assert info["platform"] == "linux" and info["agent_version"] == sys.argv[1]
        assert health["status"] == "running" and health["id"] == info["id"]
        assert metrics["id"] == info["id"] and metrics["platform"] == "linux"
        assert metrics["memory_total_bytes"] > 0 and metrics["disk_root_total_bytes"] > 0
        assert metrics["uptime_seconds"] >= 0
        if sys.argv[2] == "enabled":
            assert set(info["power_actions"]) == {"shutdown", "reboot", "suspend"}
            assert get("challenge")["nonce"]
        else:
            assert info["power_actions"] == []
        break
    except (OSError, ValueError, AssertionError, KeyError):
        time.sleep(1)
else:
    raise SystemExit("Expected native runtime unavailable")
print("PASS native runtime, telemetry and power policy: " + sys.argv[2])
PY
}
for path in /opt/linux-host-agent /var/lib/linux-host-agent \
    /var/lib/linux-host-agent-installer /var/lib/computer-host-installer \
    /var/backups/linux-host-agent /usr/libexec/computer-host-lan \
    /usr/libexec/computer-host-lan.previous /usr/libexec/computer-host-lan.next "$staging"; do
  test ! -e "$path"
  test ! -L "$path"
done
check_uninstalled
check_reply plan planned --action install --power enable --wol leave
as_user -live -preview </dev/null > "$probe/preview.txt"
grep -q 'REAL HOST — READ-ONLY INSPECTION' "$probe/preview.txt"
grep -q 'REAL READ-ONLY FILE PLAN' "$probe/preview.txt"
test ! -e "$staging"
check_status
check_recover
check_reply install installed --confirm INSTALL --power enable --wol leave --elevation sudo
check_runtime enabled
id_hash=$(fingerprint "$identity")
key_hash=$(fingerprint "$key")
check_status
check_reply repair installed --confirm REPAIR --power preserve --wol keep --elevation sudo
check_runtime enabled
check_continuity
check_status
check_recover
check_reply uninstall uninstalled --confirm UNINSTALL --elevation sudo
check_uninstalled
check_continuity
check_status
check_reply install refused-reuse --confirm REUSE --power disable --wol leave --elevation sudo
check_uninstalled
check_continuity
check_status
check_reply install installed --confirm INSTALL --power disable --wol leave --elevation sudo
check_runtime disabled
check_continuity
check_status
check_reply uninstall uninstalled --confirm UNINSTALL --elevation sudo
check_uninstalled
check_continuity
check_recover
echo 'PASS complete native install, repair, status/recover, uninstall, REUSE refusal, retained-state reinstall and final uninstall'
ROOT

test "$(findmnt -T /run -no OPTIONS)" = "$before_run"
test "$(findmnt -T /tmp -no OPTIONS)" = "$before_tmp"
echo "PASS $policy lifecycle; outer mount flags unchanged"
