#!/bin/bash
# Immutable published rc.4 paired control only. NOT candidate qualification.
# The remount is confined to a private mount namespace on a disposable VM.
set -euo pipefail
test "$GITHUB_ACTIONS" = true
test "$RUNNER_ENVIRONMENT" = github-hosted
test "$(uname -m)" = x86_64
test "$(id -u)" -ne 0
test -d /run/systemd/system
test "$#" = 1
candidate="$1"
test "$candidate" = "$RUNNER_TEMP/computer-host-lan-v1.0.0-rc.4-linux-x64-unsigned-installer"
printf '%s  %s\n' 7ca83d7c66c4fdc44bbeb80289f28807553c53910f76cba1eacefd1acbf6965a "$candidate" | sha256sum -c -
test "$(stat -c %a "$candidate")" = 700
test "$(stat -c %u "$candidate")" = "$(id -u)"
test ! -L "$candidate"
before="$(findmnt -T /run -no OPTIONS)"
caller="$(id -u)"
namespace="$(readlink /proc/self/ns/mnt)"

for policy in exec noexec; do
sudo -n unshare --mount --propagation private -- /bin/bash -s -- "$candidate" "$caller" "$namespace" "$policy" <<'ROOT'
set -euo pipefail
candidate="$1"
caller="$2"
outside_namespace="$3"
policy="$4"
case "$policy" in exec|noexec) ;; *) exit 2 ;; esac
test "$(id -u)" = 0
test "$SUDO_UID" = "$caller"
test "$caller" != 0
test "$(readlink /proc/self/ns/mnt)" != "$outside_namespace"
test "$(findmnt -T /run -no TARGET)" = /run
test "$(stat -c %u /run)" = 0
test ! -L /run
# MS_REMOUNT|MS_BIND updates VFS mount flags, not the underlying filesystem.
# unshare --propagation private prevents propagation to the hosted VM.
mount -o "remount,bind,nosuid,nodev,$policy" /run
findmnt -T /run -no TARGET,FSTYPE,OPTIONS
python3 -I -S -B - "$policy" <<'PY'
import os, sys
noexec = bool(os.statvfs("/run").f_flag & os.ST_NOEXEC)
assert noexec == (sys.argv[1] == "noexec")
print("ST_NOEXEC:", noexec)
PY

probe="$(mktemp -d /run/chl-regression.XXXXXXXX)"
trap 'rm -f -- "$probe/installer" "$probe/status.json" "$probe/install.json"; rmdir -- "$probe"' EXIT
install -m 0700 /bin/true "$probe/installer"
python3 -I -S -B - "$probe/installer" "$policy" <<'PY'
import errno, subprocess, sys
try:
    subprocess.run([sys.argv[1]], check=True)
except OSError as exc:
    if sys.argv[2] != "noexec" or exc.errno != errno.EACCES:
        raise
    print("PASS root exec probe refused with EACCES")
else:
    if sys.argv[2] != "exec":
        raise SystemExit("Unexpected executable /run")
    print("PASS root exec probe succeeded")
PY

assert_clean() {
  for path in /opt/linux-host-agent /var/lib/linux-host-agent \
      /usr/libexec/computer-host-lan /usr/libexec/computer-host-lan.previous \
      /usr/libexec/computer-host-lan.next \
      /etc/systemd/system/linux-host-agent.service \
      /etc/systemd/system/linux-host-agent-power.socket \
      /var/backups/linux-host-agent/wizard-transactions/journal.json; do
    test ! -e "$path"
    test ! -L "$path"
  done
  if systemctl is-active --quiet linux-host-agent.service ||
      systemctl is-active --quiet linux-host-agent-power.socket; then
    echo 'Unexpected managed service or socket active' >&2
    exit 1
  fi
}
assert_clean
if [ "$policy" = exec ]; then
  sudo -n -H -u "#$caller" -- "$candidate" cli status --elevation sudo </dev/null > "$probe/status.json"
  python3 -I -S -B - "$probe/status.json" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    d = json.load(f)
assert d["schema_version"] == 1 and d["operation"] == "status"
assert d["status"] == "passed" and d["privileged_transaction_state"] == "none"
assert not d.get("error_code") and d["secrets_included"] is False
print("PASS published rc.4 positive control: privileged status on exec /run")
PY
  assert_clean
  exit 0
fi
for action in status install; do
  args=(cli "$action" --elevation sudo)
  if [ "$action" = install ]; then
    args+=(--confirm INSTALL --power enable --wol leave)
  fi
  rc=0
  sudo -n -H -u "#$caller" -- "$candidate" "${args[@]}" </dev/null > "$probe/$action.json" || rc=$?
  test "$rc" = 1
  python3 -I -S -B - "$probe/$action.json" "$action" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    d = json.load(f)
assert d["schema_version"] == 1
assert d["operation"] == sys.argv[2]
assert d["status"] == "error" and d["error_code"] == "outcome_unknown"
assert d["secrets_included"] is False
print("PASS published rc.4 negative control: " + sys.argv[2] + " refused")
PY
  assert_clean
done
ROOT
test "$(findmnt -T /run -no OPTIONS)" = "$before"
done
echo 'PASS paired exec/noexec control isolated mount policy without changing outer mount flags or managed state'
