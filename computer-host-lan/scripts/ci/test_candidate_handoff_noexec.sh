#!/bin/bash
# Native source-build smoke only, not a release artifact or full lifecycle gate.
set -euo pipefail
test "$GITHUB_ACTIONS" = true
test "$RUNNER_ENVIRONMENT" = github-hosted
test "$(uname -m)" = x86_64
test "$(id -u)" -ne 0
test -d /run/systemd/system
test "$#" = 1
binary="$1"
test "$binary" = "$RUNNER_TEMP/chl-handoff-test-only"
test ! -L "$binary"
test "$(stat -c %u "$binary")" = "$(id -u)"
test "$(stat -c %a "$binary")" = 700
run_options="$(findmnt -T /run -no OPTIONS)"
tmp_options="$(findmnt -T /tmp -no OPTIONS)"
caller="$(id -u)"
namespace="$(readlink /proc/self/ns/mnt)"

sudo -n unshare --mount --propagation private -- /bin/bash -s -- "$binary" "$caller" "$namespace" <<'ROOT'
set -euo pipefail
binary="$1"
caller="$2"
outside_namespace="$3"
test "$(id -u)" = 0
test "$SUDO_UID" = "$caller"
test "$caller" != 0
test "$(readlink /proc/self/ns/mnt)" != "$outside_namespace"
test "$(findmnt -T /run -no TARGET)" = /run
test "$(stat -c %u /run)" = 0
test ! -L /run
test -d /tmp
test ! -L /tmp
mount -o remount,bind,nosuid,nodev,noexec /run
# Never remount the root filesystem when /tmp is not its own mount.
mount --bind /tmp /tmp
mount -o remount,bind,nosuid,nodev,noexec /tmp
for path in /run /tmp; do
  findmnt -T "$path" -no TARGET,FSTYPE,OPTIONS
done
python3 -I -S -B -c 'import os; assert all(os.statvfs(p).f_flag & os.ST_NOEXEC for p in ("/run","/tmp")); print("PASS both runtime and temporary mounts are noexec")'

staging=/usr/libexec/computer-host-lan-handoff
probe="$(mktemp -d /run/chl-handoff-smoke.XXXXXXXX)"
trap 'rm -f -- "$probe/status.json" "$probe/plan.json" "$probe/preview.txt" "$probe/refusal.json" "$probe/parent-refusal.json"; rmdir -- "$probe"' EXIT
as_user() {
  sudo -n -H -u "#$caller" -- /usr/bin/env TMPDIR=/tmp "$binary" "$@"
}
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
test ! -e "$staging"
test ! -L "$staging"
as_user cli plan --action install --power enable --wol leave </dev/null > "$probe/plan.json"
python3 -I -S -B - "$probe/plan.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["schema_version"] == 1 and d["operation"] == "plan"
assert d["status"] == "planned" and d["secrets_included"] is False
print("PASS bundled CLI read-only plan on noexec temporary storage")
PY
as_user -live -preview </dev/null > "$probe/preview.txt"
grep -q 'REAL HOST — READ-ONLY INSPECTION' "$probe/preview.txt"
grep -q 'REAL READ-ONLY FILE PLAN' "$probe/preview.txt"
echo 'PASS bundled wizard read-only preview on noexec temporary storage'
assert_clean
test ! -e "$staging"

as_user cli status --elevation sudo </dev/null > "$probe/status.json"
python3 -I -S -B - "$probe/status.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["status"] == "passed" and d["operation"] == "status"
assert d["privileged_transaction_state"] == "none"
assert not d.get("error_code") and d["secrets_included"] is False
print("PASS privileged status on combined noexec /run and /tmp")
PY
test "$(stat -c '%u:%a' "$staging")" = 0:700
test -z "$(find "$staging" -mindepth 1 -maxdepth 1 -print -quit)"
assert_clean

# Exercise the real Go bootstrap before helper promotion on a deliberately
# unsafe disposable-host /opt. chmod is not namespace-local: restore it
# explicitly and never run this fixture on a user's machine.
test "$(stat -c '%u:%a' /opt)" = 0:755
test ! -L /opt
trap 'chmod 0755 /opt; rm -f -- "$probe/status.json" "$probe/plan.json" "$probe/preview.txt" "$probe/refusal.json" "$probe/parent-refusal.json"; rmdir -- "$probe"' EXIT
chmod 0777 /opt
rc=0
as_user cli install --confirm INSTALL --power enable --wol leave --elevation sudo </dev/null > "$probe/parent-refusal.json" || rc=$?
test "$rc" = 1
python3 -I -S -B - "$probe/parent-refusal.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["schema_version"] == 1 and d["operation"] == "install"
assert d["status"] == "error" and d["error_code"] == "unsafe_managed_parent"
assert not d.get("privileged_transaction_state") and d["secrets_included"] is False
print("PASS unsafe managed parent refused before helper promotion")
PY
test "$(stat -c '%u:%a' /opt)" = 0:777
assert_clean
test ! -e /var/backups/linux-host-agent
chmod 0755 /opt

# Refuse actual non-executable staging storage, without making any other
# system directory noexec or modifying its outer-namespace mount policy.
mount --bind "$staging" "$staging"
mount -o remount,bind,nosuid,nodev,noexec "$staging"
python3 -I -S -B - "$staging" <<'PY'
import os, sys
assert os.statvfs(sys.argv[1]).f_flag & os.ST_NOEXEC
PY
rc=0
as_user cli status --elevation sudo </dev/null > "$probe/refusal.json" || rc=$?
test "$rc" = 1
python3 -I -S -B - "$probe/refusal.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["schema_version"] == 1 and d["operation"] == "status"
assert d["status"] == "error" and d["error_code"] == "handoff_noexec"
assert not d.get("privileged_transaction_state") and d["secrets_included"] is False
print("PASS specific pre-bootstrap staging noexec refusal")
PY
test -z "$(find "$staging" -mindepth 1 -maxdepth 1 -print -quit)"
assert_clean
ROOT

test "$(findmnt -T /run -no OPTIONS)" = "$run_options"
test "$(findmnt -T /tmp -no OPTIONS)" = "$tmp_options"
echo 'PASS candidate handoff smoke; outer runtime and temporary mount flags unchanged'
