#!/bin/bash
# Immutable published AMD64 -> exact assembled candidate, on disposable CI.
# Only installer/elevation processes inherit the private mount namespace.
# No physical power actions, no production permission remediation.
set -euo pipefail
test "$GITHUB_ACTIONS" = true
test "$RUNNER_ENVIRONMENT" = github-hosted
test "$(uname -m)" = x86_64
test "$(id -u)" -ne 0
test -d /run/systemd/system
test "$#" = 1
baseline="$1"
case "$baseline" in
  rc.3)
    old_version=0.4.7-rc.3
    old_digest=4334d16bf147f43fca4adc9f9a2c22d4e97855853915c9acdde063bd977a84bf
    ;;
  rc.4)
    old_version=0.4.8-rc.4
    old_digest=7ca83d7c66c4fdc44bbeb80289f28807553c53910f76cba1eacefd1acbf6965a
    ;;
  rc.5)
    old_version=0.4.9-rc.5
    old_digest=711e65bb98bb005c52311245f650a35814c8f8d0ba24f98473ae797e9d62040d
    ;;
  *) exit 2 ;;
esac
integration=$(python3 -c 'import json; print(json.load(open("computer-host-lan/release.json"))["integration"])')
version=$(python3 -c 'import json; print(json.load(open("computer-host-lan/release.json"))["agent"])')
# On main, release.json remains at rc.5 until the stable-promotion PR
# is incorporated. Permit this one baseline to run there as a same-version
# lifecycle check; on PR #271 the same lane becomes rc.5 -> stable (0.4.9).
# Keep the guard for rc.3 and rc.4 so their candidate must remain newer.
if [ "$version" = "$old_version" ] && [ "$integration" != 1.0.0-rc.5 ]; then
  echo 'Candidate agent version must differ from the historical baseline outside the pre-promotion main manifest' >&2
  exit 1
fi
candidate="$RUNNER_TEMP/qualified-candidate/computer-host-lan-v$integration-linux-x64-unsigned-installer"
old_name="computer-host-lan-v1.0.0-$baseline-linux-x64-unsigned-installer"
old="$RUNNER_TEMP/$old_name"
test ! -e "$old"
test ! -L "$old"
curl --fail --location --retry 3 --silent --show-error \
  "https://github.com/ldeora/SmartThingsEdgeDrivers/releases/download/computer-host-lan-v1.0.0-$baseline/$old_name" -o "$old"
printf '%s  %s\n' "$old_digest" "$old" | sha256sum -c -
(cd "$RUNNER_TEMP/qualified-candidate"; sha256sum -c SHA256SUMS.txt)
for binary in "$old" "$candidate"; do
  test -f "$binary"
  test ! -L "$binary"
  test "$(stat -c %u "$binary")" = "$(id -u)"
  chmod 0700 "$binary"
done
before_run="$(findmnt -T /run -no OPTIONS)"
before_tmp="$(findmnt -T /tmp -no OPTIONS)"
caller="$(id -u)"
namespace="$(readlink /proc/self/ns/mnt)"
checkout="$(pwd -P)"
rc=0
sudo -n unshare --mount --propagation private -- /bin/bash -s -- \
  "$old" "$candidate" "$baseline" "$old_version" "$version" "$caller" "$namespace" "$checkout" <<'ROOT' || rc=$?
set -euo pipefail
old="$1"
candidate="$2"
baseline="$3"
old_version="$4"
version="$5"
caller="$6"
outside_namespace="$7"
checkout="$8"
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
probe="$(mktemp -d /run/chl-cross-version.XXXXXXXX)"
unsafe_opt=0
cleanup() {
  result=$?
  if [ "$unsafe_opt" = 1 ]; then
    chmod 0755 /opt || result=1
  fi
  if [ "$result" != 0 ]; then
    for path in /opt /opt/linux-host-agent /usr/libexec/computer-host-lan \
        /usr/libexec/computer-host-lan.previous /usr/libexec/computer-host-lan.next \
        /usr/libexec/computer-host-lan-handoff /etc/systemd/system /etc/avahi/services; do
      stat -c '%n: type=%F uid=%u gid=%g mode=%a' -- "$path" 2>/dev/null || true
    done
    systemctl is-active linux-host-agent.service linux-host-agent-power.socket || true
  fi
  rm -f -- "$probe/reply.json" "$probe/selection.txt" || result=1
  rmdir -- "$probe" || result=1
  trap - EXIT
  exit "$result"
}
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

probe_execution() {
  python3 -I -S -B - "$1" <<'PY'
import errno, os, shutil, subprocess, sys, tempfile
policy = sys.argv[1]
for mount in ("/run", "/tmp"):
    noexec = bool(os.statvfs(mount).f_flag & os.ST_NOEXEC)
    assert noexec == (policy == "noexec"), f"{mount}: expected {policy}"
    with tempfile.TemporaryDirectory(prefix="chl-upgrade-probe-", dir=mount) as root:
        path = os.path.join(root, "probe")
        shutil.copyfile("/bin/true", path)
        os.chmod(path, 0o700)
        try:
            subprocess.run([path], check=True)
        except OSError as exc:
            assert noexec and exc.errno == errno.EACCES
        else:
            assert not noexec
    print("PASS root execution policy: " + mount + " " + policy)
PY
}
as_user() {
  local binary="$1"
  shift
  sudo -n -H -u "#$caller" -- /usr/bin/env TMPDIR=/tmp "$binary" "$@"
}
check_reply() {
  local binary="$1" operation="$2" expected="$3" rc=0
  shift 3
  as_user "$binary" cli "$operation" "$@" --elevation sudo </dev/null > "$probe/reply.json" || rc=$?
  python3 -I -S -B - "$probe/reply.json" "$operation" "$expected" "$rc" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
operation, expected, rc = sys.argv[2:]
print({k:d.get(k) for k in ("operation","status","error_code","privileged_transaction_state")})
assert d["schema_version"] == 1 and d["operation"] == operation
assert d["secrets_included"] is False
if expected == "unsafe_managed_parent":
    assert rc == "1" and d["status"] == "error" and d["error_code"] == expected
    assert not d.get("privileged_transaction_state")
else:
    assert rc == "0" and d["status"] == expected and not d.get("error_code")
    if operation == "status":
        assert d["privileged_transaction_state"] == "none"
    if operation == "recover":
        assert d["recovery_status"] in ("nothing_to_recover", "cleaned")
    if operation == "restore":
        assert d["credential_continuity"] == "verified"
PY
}
staging=/usr/libexec/computer-host-lan-handoff
helper=/usr/libexec/computer-host-lan
identity=/var/lib/linux-host-agent/installation-id
key=/var/lib/linux-host-agent/control-token
unit=/etc/systemd/system/linux-host-agent.service
dropin=/etc/systemd/system/linux-host-agent.service.d/enable-power.conf
agent=/opt/linux-host-agent/linux_host_agent.py
fingerprint() {
  local line
  line=$(sha256sum -- "$1")
  printf '%s\n' "$line" | cut -d' ' -f1
}
check_continuity() {
  test "$(fingerprint "$identity")" = "$id_hash"
  test "$(fingerprint "$key")" = "$key_hash"
}
check_candidate_payload() {
  # Require both the corrected installed helper and exact agent bytes.
  cmp -s "$helper/installer_transaction.py" "$checkout/computer-host-lan/linux-installer/bundle/scripts/installer_transaction.py"
  cmp -s "$helper/installer_root.py" "$checkout/computer-host-lan/linux-installer/bundle/scripts/installer_root.py"
  cmp -s "$agent" "$checkout/computer-host-lan/linux-installer/bundle/agent/linux_host_agent.py"
}
check_clean() {
  check_reply "$candidate" status passed
  test "$(stat -c '%u:%a' "$staging")" = 0:700
  test -z "$(find "$staging" -mindepth 1 -maxdepth 1 -print -quit)"
  for path in "$helper.previous" "$helper.next" "$helper.failed"; do
    test ! -e "$path"
    test ! -L "$path"
  done
}
check_runtime() {
  systemctl is-active --quiet linux-host-agent.service
  systemctl is-enabled --quiet linux-host-agent.service
  systemctl is-active --quiet linux-host-agent-power.socket
  systemctl is-enabled --quiet linux-host-agent-power.socket
  python3 -I -S -B - "$1" <<'PY'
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
        assert set(info["power_actions"]) == {"shutdown", "reboot", "suspend"}
        assert get("challenge")["nonce"]
        break
    except (OSError, ValueError, AssertionError, KeyError):
        time.sleep(1)
else:
    raise SystemExit("Expected historical/candidate runtime unavailable")
print("PASS runtime, telemetry and power challenge: " + sys.argv[1])
PY
}
# Read-only fingerprint of fixed product-owned trees and managed files.
# Include names, inodes, metadata and contents (not atime); never print
# the digest or private files. Record even missing paths and symlinks.
managed_fingerprint() {
  python3 -I -S -B - <<'PY'
import hashlib, os, stat
digest = hashlib.sha256()
def visit(path):
    try:
        info = os.lstat(path)
    except FileNotFoundError:
        digest.update(repr((path, "missing")).encode())
        return
    digest.update(repr((path, info.st_dev, info.st_ino, info.st_mode, info.st_uid,
                        info.st_gid, info.st_nlink, info.st_size,
                        info.st_mtime_ns, info.st_ctime_ns)).encode())
    if stat.S_ISDIR(info.st_mode):
        for name in sorted(os.listdir(path)):
            visit(os.path.join(path, name))
    elif stat.S_ISREG(info.st_mode):
        with open(path, "rb") as f:
            for chunk in iter(lambda: f.read(1024 * 1024), b""):
                digest.update(chunk)
    elif stat.S_ISLNK(info.st_mode):
        digest.update(os.readlink(path).encode())
    else:
        raise AssertionError("Unexpected type in fixed managed fixture")
for path in (
    "/opt/linux-host-agent", "/var/lib/linux-host-agent",
    "/var/lib/linux-host-agent-installer", "/var/lib/computer-host-installer",
    "/var/backups/linux-host-agent", "/usr/libexec/computer-host-lan",
    "/usr/libexec/computer-host-lan.previous", "/usr/libexec/computer-host-lan.next",
    "/usr/libexec/computer-host-lan.failed",
    "/etc/systemd/system/linux-host-agent.service",
    "/etc/systemd/system/linux-host-agent-power.service",
    "/etc/systemd/system/linux-host-agent-power.socket",
    "/etc/systemd/system/linux-host-agent.service.d/enable-power.conf",
    "/etc/systemd/system/linux-host-agent.service.d/90-wol-interface.conf",
    "/etc/avahi/services/linux-host-agent.service",
):
    visit(path)
print(digest.hexdigest())
PY
}

# Establish the immutable old installer on an explicit executable
# baseline, independently of the hosted runner's boot variant.
mount -o remount,bind,nosuid,nodev,exec /run
mount --bind /tmp /tmp
mount -o remount,bind,nosuid,nodev,exec /tmp
probe_execution exec
if [ "$baseline" = rc.4 ]; then
  # The old installer permitted this layout. Exercise that actual case,
  # not merely chmod after installation. Restore on every normal exit.
  unsafe_opt=1
  chmod 0777 /opt
fi
check_reply "$old" install installed --confirm INSTALL --power enable --wol leave
check_runtime "$old_version"
check_reply "$old" status passed
id_hash=$(fingerprint "$identity")
key_hash=$(fingerprint "$key")
old_dropin=$(fingerprint "$dropin")
old_unit=$(fingerprint "$unit")
old_agent=$(fingerprint "$agent")
old_helper=$(fingerprint "$helper/installer_transaction.py")
old_root_helper=$(fingerprint "$helper/installer_root.py")
if [ "$baseline" = rc.3 ]; then
  grep -q '^ExecStart=.*--enable-power-control$' "$dropin"
else
  grep -Fxq 'Environment=LINUX_HOST_ENABLE_POWER=1' "$dropin"
fi

# Never ask the legacy installer to work on noexec /run. The corrected
# candidate performs all operations from this point forward.
mount -o remount,bind,nosuid,nodev,noexec /run
mount -o remount,bind,nosuid,nodev,noexec /tmp
probe_execution noexec
check_clean
if [ "$baseline" = rc.4 ]; then
  test "$(stat -c '%u:%a' /opt)" = 0:777
  before=$(managed_fingerprint)
  old_pid=$(systemctl show linux-host-agent.service -p MainPID --value)
  test "$old_pid" -gt 1
  check_reply "$candidate" upgrade unsafe_managed_parent --confirm UPGRADE --power preserve --wol keep
  test "$(stat -c '%u:%a' /opt)" = 0:777
  test "$(managed_fingerprint)" = "$before"
  test "$(systemctl show linux-host-agent.service -p MainPID --value)" = "$old_pid"
  check_continuity
  check_runtime "$old_version"
  check_clean
  echo 'PASS published rc.4 unsafe-parent upgrade refused; helper, agent, credentials, backups and runtime unchanged'
  chmod 0755 /opt
  unsafe_opt=0
fi
test "$(stat -c '%u:%a' /opt)" = 0:755
check_reply "$candidate" upgrade installed --confirm UPGRADE --power preserve --wol keep
check_runtime "$version"
check_continuity
check_clean
check_candidate_payload
if [ "$baseline" = rc.5 ]; then
  # rc.5 -> stable is a version-only promotion: both privileged helpers
  # must remain byte-identical to the published rc.5 installation.
  test "$(fingerprint "$helper/installer_transaction.py")" = "$old_helper"
  test "$(fingerprint "$helper/installer_root.py")" = "$old_root_helper"
else
  # rc.3/rc.4 -> candidate includes the protected-handoff helper correction.
  test "$(fingerprint "$helper/installer_transaction.py")" != "$old_helper"
fi
grep -Fxq 'Environment=LINUX_HOST_ENABLE_POWER=1' "$dropin"
if grep -q '^ExecStart=' "$dropin"; then
  echo 'Legacy ExecStart override remains after upgrade' >&2
  exit 1
fi
systemctl show linux-host-agent.service -p Environment --value | grep -qw 'LINUX_HOST_ENABLE_POWER=1'
start=$(systemctl show linux-host-agent.service -p ExecStart --value)
case "$start" in
  *'/opt/linux-host-agent/linux_host_agent.py --bind 0.0.0.0 --port 8765'*) ;;
  *) echo 'Unexpected effective ExecStart' >&2; exit 1 ;;
esac
case "$start" in
  *'--enable-power-control'*) echo 'Legacy power flag remains' >&2; exit 1 ;;
esac
# Select the historical snapshot by its distinct baseline version.
check_reply "$candidate" backups passed
python3 -I -S -B - "$probe/reply.json" "$old_version" > "$probe/selection.txt" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
matches = [x for x in d["backups"] if x["version"] == sys.argv[2] and x["power"] == "enabled"]
assert len(matches) == 1, "Expected exactly one historical power-enabled snapshot"
print(matches[0]["name"], matches[0]["digest"])
PY
read -r name digest < "$probe/selection.txt"
check_reply "$candidate" restore restored --backup "$name" --backup-digest "$digest" --confirm RESTORE
check_runtime "$old_version"
check_continuity
check_clean
test "$(fingerprint "$dropin")" = "$old_dropin"
test "$(fingerprint "$unit")" = "$old_unit"
test "$(fingerprint "$agent")" = "$old_agent"
# Restore agent files, not the historical privileged helper.
cmp -s "$helper/installer_transaction.py" "$checkout/computer-host-lan/linux-installer/bundle/scripts/installer_transaction.py"
check_reply "$candidate" upgrade installed --confirm UPGRADE --power preserve --wol keep
check_runtime "$version"
check_continuity
check_clean
check_candidate_payload
check_reply "$candidate" recover passed --confirm RECOVER
check_clean
echo "PASS published $baseline -> assembled candidate -> historical restore -> re-upgrade on combined noexec installer mounts"
ROOT

test "$(findmnt -T /run -no OPTIONS)" = "$before_run"
test "$(findmnt -T /tmp -no OPTIONS)" = "$before_tmp"
test "$(stat -c '%u:%a' /opt)" = 0:755
test "$rc" = 0
echo 'PASS outer mount flags and disposable /opt restored'
