#!/bin/bash
# Real native systemd lifecycle, only on disposable hosted CI VMs.
# AMD64 and ARM64: assembled checksum-verified assets; ARM64 also retains
# the independent native test-only source build lane.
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
    test "$policy" = both
    if [ "$candidate" != "$RUNNER_TEMP/chl-arm64-NOT-FOR-RELEASE" ]; then
      integration=$(python3 -c 'import json; print(json.load(open("computer-host-lan/release.json"))["integration"])')
      test "$candidate" = "$RUNNER_TEMP/qualified-candidate/computer-host-lan-v$integration-linux-arm64-unsigned-installer"
      (cd "$RUNNER_TEMP/qualified-candidate"; sha256sum -c SHA256SUMS.txt)
    fi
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

# Only the assembled AMD64 combined lane changes the disposable VM's
# outer mount flags. All other lanes constrain the installer namespace.
scope=private
if [ "$(uname -m)" = x86_64 ] && [ "$policy" = both ]; then
  scope=host
fi
printf 'Outer mount flags before (%s): /run %s; /tmp %s\n' "$scope" "$before_run" "$before_tmp"
# Keep the outer launcher POSIX-parseable for the reference syntax gate.
if [ "$scope" = private ]; then
  set -- unshare --mount --propagation private --
else
  set --
fi
rc=0
sudo -n "$@" /bin/bash -s -- "$candidate" "$version" "$policy" "$caller" "$namespace" "$scope" <<'ROOT' || rc=$?
set -euo pipefail
candidate="$1"
version="$2"
policy="$3"
caller="$4"
outside_namespace="$5"
scope="$6"
test "$(id -u)" = 0
test "$SUDO_UID" = "$caller"
test "$caller" != 0
case "$scope" in
  private) test "$(readlink /proc/self/ns/mnt)" != "$outside_namespace" ;;
  host)
    test "$(uname -m)" = x86_64
    test "$policy" = both
    test "$(readlink /proc/self/ns/mnt)" = "$outside_namespace"
    test "$(readlink /proc/1/ns/mnt)" = "$outside_namespace"
    test "$(cat /proc/1/comm)" = systemd
    ;;
  *) exit 2 ;;
esac
test "$(findmnt -T /run -no TARGET)" = /run
test "$(stat -c %u /run)" = 0
test ! -L /run
test -d /tmp
test ! -L /tmp
test -d /opt
test ! -L /opt
test "$(stat -c '%u:%a' /opt)" = 0:755
# Guard the clean host again before changing mount flags.
for path in /opt/linux-host-agent /var/lib/linux-host-agent \
    /var/lib/linux-host-agent-installer /var/lib/computer-host-installer \
    /var/backups/linux-host-agent /usr/libexec/computer-host-lan \
    /usr/libexec/computer-host-lan.previous /usr/libexec/computer-host-lan.next \
    /usr/libexec/computer-host-lan-handoff /etc/systemd/system/linux-host-agent.service; do
  test ! -e "$path"
  test ! -L "$path"
done
if systemctl is-active --quiet linux-host-agent.service ||
    systemctl is-active --quiet linux-host-agent-power.socket; then
  exit 1
fi

# Save VFS flags (not filesystem-wide options) before touching /run.
# Install cleanup before the first remount; on a failed hosted test
# restore the mount flags as well as recording the lifecycle failure.
original_run_vfs="$(findmnt -T /run -no VFS-OPTIONS)"
original_tmp_vfs="$(findmnt -T /tmp -no VFS-OPTIONS)"
mount_exec_policy() {
  case ",$1," in
    *,noexec,*) printf '%s\n' noexec ;;
    *) printf '%s\n' exec ;;
  esac
}
original_run_policy="$(mount_exec_policy "$original_run_vfs")"
original_tmp_policy="$(mount_exec_policy "$original_tmp_vfs")"
probe_execution() {
python3 -I -S -B - "$1" "$2" <<'PY'
import errno, os, shutil, subprocess, sys, tempfile
for mount, policy in zip(("/run", "/tmp"), sys.argv[1:]):
    noexec = bool(os.statvfs(mount).f_flag & os.ST_NOEXEC)
    assert noexec == (policy == "noexec"), (
        f"{mount}: expected {policy}, observed {'noexec' if noexec else 'exec'}"
    )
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

}
if [ "$scope" = host ]; then
  echo 'Verify actual execution before changing disposable host policy'
  probe_execution "$original_run_policy" "$original_tmp_policy"
fi
run_changed=0
tmp_bound=0
probe=
restore_mounts() {
  local failed=0
  if [ "$scope" = host ]; then
    if [ "$tmp_bound" = 1 ]; then
      umount /tmp || failed=1
      findmnt -T /tmp -no TARGET,FSTYPE,OPTIONS || failed=1
    fi
    if [ "$run_changed" = 1 ]; then
      # findmnt lists noexec when set, but normally omits exec. A bind
      # remount must explicitly clear noexec when restoring an exec mount.
      mount -o "remount,bind,$original_run_vfs,$original_run_policy" /run || failed=1
      findmnt -T /run -no TARGET,FSTYPE,OPTIONS || failed=1
    fi
  fi
  return "$failed"
}
trap 'result=$?; restore_mounts || result=1; exit "$result"' EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

# Private lanes isolate the installer; the host lane also covers PID 1
# and newly started services. Never remount the root filesystem.
case "$policy" in
  run) run_policy=noexec; tmp_policy=exec ;;
  tmp) run_policy=exec; tmp_policy=noexec ;;
  both) run_policy=noexec; tmp_policy=noexec ;;
  *) exit 2 ;;
esac
if [ "$scope" = host ]; then
  # Preserve existing VFS flags except the explicitly tested exec policy.
  run_vfs=$(printf '%s\n' "$original_run_vfs" | sed -E 's/(^|,)(noexec|exec)(,|$)/\1/g; s/,$//')
  mount -o "remount,bind,$run_vfs,noexec" /run
else
  mount -o "remount,bind,nosuid,nodev,$run_policy" /run
fi
run_changed=1
mount --bind /tmp /tmp
tmp_bound=1
mount -o "remount,bind,nosuid,nodev,$tmp_policy" /tmp
for path in /run /tmp; do
  findmnt -T "$path" -no TARGET,FSTYPE,OPTIONS
done
probe_execution "$run_policy" "$tmp_policy"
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
  rm -f -- "$probe/reply.json" "$probe/preview.txt" || result=1
  rmdir -- "$probe" || result=1
  restore_mounts || result=1
  if [ "$scope" = host ] && [ "$result" = 0 ]; then
    echo 'Verify actual execution after restoring disposable host policy'
    probe_execution "$original_run_policy" "$original_tmp_policy" || result=1
  fi
  trap - EXIT
  exit "$result"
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
  local pid
  pid=$(systemctl show "$agent_unit" -p MainPID --value)
  test "$pid" -gt 1
  # Measure the actual systemd service namespace, not just the
  # installer's namespace. PrivateTmp may create a separate service mount.
  python3 -I -S -B - "$pid" "$scope" <<'PY'
import os, sys
pid, scope = sys.argv[1:]
for process in ("1", pid):
    for path in ("/run", "/tmp"):
        restricted = bool(os.statvfs("/proc/" + process + "/root" + path).f_flag & os.ST_NOEXEC)
        print("Runtime mount evidence: " + ("PID 1" if process == "1" else "agent") +
              " " + path + " ST_NOEXEC=" + str(restricted))
        if scope == "host":
            assert restricted, "host-wide noexec did not reach systemd/agent runtime"
PY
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
        import platform
        assert "hardware-capabilities-v1" in info["features"]
        hardware = info["hardware"]
        assert hardware["architecture"] == {"x86_64": "amd64", "aarch64": "arm64"}[platform.machine()]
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
echo "PASS complete native lifecycle (installer mount scope: $scope)"
ROOT

test "$(findmnt -T /run -no OPTIONS)" = "$before_run"
test "$(findmnt -T /tmp -no OPTIONS)" = "$before_tmp"
test "$rc" = 0
echo "PASS $policy lifecycle ($scope); original outer mount flags restored"
