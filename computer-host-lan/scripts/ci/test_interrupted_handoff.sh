#!/bin/bash
# Native hosted CI only. No fault injection in the shipped installer.
set -euo pipefail
test "$GITHUB_ACTIONS" = true
test "$RUNNER_ENVIRONMENT" = github-hosted
test "$(uname -m)" = x86_64
test "$(id -u)" -ne 0
test -d /run/systemd/system
test "$#" = 0
checkout="$(pwd -P)"
integration=$(python3 -c 'import json; print(json.load(open("computer-host-lan/release.json"))["integration"])')
candidate="$RUNNER_TEMP/qualified-candidate/computer-host-lan-v$integration-linux-x64-unsigned-installer"
(cd "$RUNNER_TEMP/qualified-candidate"; sha256sum -c SHA256SUMS.txt)
test -f "$candidate"
test ! -L "$candidate"
test "$(stat -c %u "$candidate")" = "$(id -u)"
chmod 0700 "$candidate"
digest=$(sha256sum "$candidate" | cut -d' ' -f1)
caller="$(id -u)"
namespace="$(readlink /proc/self/ns/mnt)"
run_flags="$(findmnt -T /run -no OPTIONS)"
tmp_flags="$(findmnt -T /tmp -no OPTIONS)"
rc=0
sudo -n unshare --mount --propagation private -- /bin/bash -s -- \
  "$checkout" "$candidate" "$digest" "$caller" "$namespace" <<'ROOT' || rc=$?
set -euo pipefail
checkout="$1"
candidate="$2"
digest="$3"
caller="$4"
outside_namespace="$5"
test "$(id -u)" = 0
test "$SUDO_UID" = "$caller"
test "$caller" != 0
test "$(uname -m)" = x86_64
test "$(readlink /proc/self/ns/mnt)" != "$outside_namespace"
test "$(findmnt -T /run -no TARGET)" = /run
test "$(stat -c %u /run)" = 0
test ! -L /run
test -d /tmp
test ! -L /tmp
test "$(stat -c '%u:%a' /opt)" = 0:755
test ! -L /opt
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
mount -o remount,bind,nosuid,nodev,noexec /run
mount --bind /tmp /tmp
mount -o remount,bind,nosuid,nodev,noexec /tmp
findmnt -T /run -no TARGET,FSTYPE,OPTIONS
findmnt -T /tmp -no TARGET,FSTYPE,OPTIONS
/usr/bin/python3 -I -S -B "$checkout/computer-host-lan/scripts/ci/test_interrupted_handoff.py" \
  "$checkout" "$candidate" "$digest" "$caller"
ROOT
test "$(findmnt -T /run -no OPTIONS)" = "$run_flags"
test "$(findmnt -T /tmp -no OPTIONS)" = "$tmp_flags"
test "$rc" = 0
echo 'PASS interrupted handoff qualification; outer mount flags unchanged'
