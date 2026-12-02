#!/bin/bash
# Shared setup for native lifecycle qualification on disposable hosted VMs.
# This is test infrastructure, not an installer or a host remediation tool.
set -euo pipefail
test "$GITHUB_ACTIONS" = true
test "$RUNNER_ENVIRONMENT" = github-hosted
test "$#" = 1
case "$1" in x86_64|aarch64) ;; *) exit 2 ;; esac
test "$(uname -m)" = "$1"
test "$(id -u)" -ne 0
test -d /run/systemd/system
test -d /opt
test ! -L /opt
test "$(stat -c %u /opt)" = 0
for path in /opt/linux-host-agent /var/lib/linux-host-agent \
    /var/lib/linux-host-agent-installer /var/lib/computer-host-installer \
    /var/backups/linux-host-agent /usr/libexec/computer-host-lan \
    /usr/libexec/computer-host-lan.next /usr/libexec/computer-host-lan.previous \
    /usr/libexec/computer-host-lan-handoff \
    /etc/systemd/system/linux-host-agent.service \
    /etc/systemd/system/linux-host-agent-power.service \
    /etc/systemd/system/linux-host-agent-power.socket \
    /etc/systemd/system/linux-host-agent.service.d/enable-power.conf \
    /etc/systemd/system/linux-host-agent.service.d/90-wol-interface.conf \
    /etc/avahi/services/linux-host-agent.service; do
  test ! -e "$path"
  test ! -L "$path"
done
if systemctl is-active --quiet linux-host-agent.service ||
    systemctl is-active --quiet linux-host-agent-power.socket; then
  echo 'Unexpected managed unit activity before qualification' >&2
  exit 1
fi
# Hosted /opt can be mode 0777. Only normalize this disposable fixture.
stat -c '%n: type=%F uid=%u gid=%g mode=%a' /opt
sudo -n chmod 0755 /opt
test "$(stat -c %a /opt)" = 755
sudo -n apt-get update
sudo -n apt-get install -y avahi-daemon ethtool
sudo -n systemctl start avahi-daemon
