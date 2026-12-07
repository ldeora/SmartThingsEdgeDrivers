# Raspberry Pi beta.4 qualification — preflight and coordinated upgrade

**Status: preflight procedure only. This document does not authorize an upgrade.**

The published v1.1.0-beta.1 Raspberry Pi pilot is immutable. Existing
participants should keep the beta.1 agent, the public stable Edge driver
0.4.9, their device and all installation settings unchanged until the
maintainer provides explicit, version-matched upgrade authorization.

The v1.1.0-beta.4 candidate is private and unpublished. There is no general
beta.4 tester channel or public download. Do not use a private development
channel invitation unless the maintainer has explicitly supplied it for this
qualification.

For the original monitoring-only installation, use the
[beta.1 Stage A pilot guide](../raspberry-pi-pilot.md). This document covers
the additional beta.4 hardware-classification preflight and records the
sequence planned for a separately authorized pilot upgrade.

## 1. Scope and prerequisites

The current target is Raspberry Pi OS Lite 64-bit (Trixie or Legacy
Bookworm) on a Raspberry Pi 4 or Pi 5. Zero 2 W and other models require
separate maintainer agreement. The exact model, OS release, kernel,
userspace ABI and network transport of an individual pilot must be recorded
before qualification.
Use a spare/test host with local recovery access and a trusted LAN. Ethernet
is preferred. Do not use a critical production host.

The beta.4 Linux ARM64 installer requires a 64-bit ARM64 kernel and userspace,
systemd, Python 3.10 or later, and Avahi for SmartThings discovery. The hub
must reach the agent over TCP 8765 (or the configured port), and local mDNS
must work on the trusted LAN. Do not expose the agent port to the Internet,
disable a firewall, or change mount flags to pass a preflight.

## 2. Preserve the existing pilot

Before doing anything, record privately:

- Current agent version (the published pilot is beta.1 / agent 0.5.0-beta.1).
- Actual installed SmartThings Edge driver version (the public channel is
  stable 0.4.9).
- Pi model, OS release, kernel, uname -m, userspace architecture and bitness.
- Hub model and firmware, network transport, and whether monitoring is healthy.
- Whether power is disabled and the existing WOL configuration.

Do not share installation IDs, control keys, MAC addresses, IP addresses,
serial numbers or unredacted logs. Do not uninstall the agent, delete the
SmartThings device, scan nearby again for the existing host, reset its
identity, enable remote power, configure WOL, or create power routines.

## 3. Read-only system preflight

Run as an ordinary user. Review the output locally before sharing it:

~~~sh
printf 'Model: '; tr -d '\000' < /proc/device-tree/model; printf '\n'
grep -E '^(PRETTY_NAME|VERSION_CODENAME)=' /etc/os-release
uname -m
uname -r
dpkg --print-architecture
getconf LONG_BIT
python3 --version
systemctl --version | head -n 1
systemctl is-active avahi-daemon || true
for p in /run /tmp /usr/libexec /opt; do
    findmnt -T "$p" -no TARGET,FSTYPE,OPTIONS
done
stat -c '%n %U:%G %a' / /opt /usr/libexec /etc/systemd/system 2>/dev/null
command -v ethtool || echo 'ethtool: not installed'
cat /sys/power/state 2>/dev/null || true
free -m
df -h /
~~~

Expected architecture is aarch64 / arm64 with 64-bit userspace.
The installer needs protected writable/executable staging under
/usr/libexec; noexec on /run and temporary storage is supported.
Managed parent directories must satisfy the installer ownership and
permission checks. Do not alter the system to make a check pass.

## 4. Verify and preview the exact beta.4 installer

Proceed only after the maintainer supplies the exact approved ARM64 candidate,
its SHA-256 sidecar, build-info JSON and SHA256SUMS.txt, plus the approved
source commit and installer digest through a trusted communication channel.
The expected installer filename is:

**computer-host-lan-v1.1.0-beta.4-linux-arm64-unsigned-installer**

In the private download directory, run as your ordinary user (substitute
the exact sidecar filename supplied with the package):

~~~sh
sha256sum --check ./computer-host-lan-v1.1.0-beta.4-linux-arm64-unsigned-installer.sha256
sha256sum --check --ignore-missing SHA256SUMS.txt
python3 -m json.tool ./computer-host-lan-v1.1.0-beta.4-linux-arm64-unsigned-installer.build-info.json
~~~

Compare the full installer digest, manifest, build-info, integration
version 1.1.0-beta.4, Linux agent version 0.5.0-beta.4, runtime
linux-arm64 and source commit with the maintainer's approved record.
A checksum proves file integrity relative to the supplied manifest; it
does not authenticate an unsigned publisher. Stop on any missing or
mismatched file. Do not substitute a beta.1, rc.5-labelled, ordinary CI
or locally rebuilt installer.

Make the supplied installer executable for your user and run only the
read-only live preview:

~~~sh
chmod u+x ./computer-host-lan-v1.1.0-beta.4-linux-arm64-unsigned-installer
./computer-host-lan-v1.1.0-beta.4-linux-arm64-unsigned-installer -live -preview
~~~

Run this without sudo. Require a successful preview, the exact
classification:

**Hardware classification: Raspberry Pi (Wake-on-LAN and suspend unsupported)**

and the expected model. The preview must not change the running agent,
power setting, WOL configuration, service, device or mount policy. If the
classification is missing, inconclusive, disagrees with the model, or
reports an unexpected architecture or layout, stop and send sanitized
evidence to the maintainer. Do not proceed to installation.

## 5. Coordinated upgrade sequence — not yet authorized

The intended sequence for a future, explicitly approved pilot is:

1. The maintainer confirms the exact beta.4 ARM64 installer digest, package
   build metadata, tester scope and recovery plan.
2. The participant upgrades the host agent first, in place, using the
   approved beta.4 installer and the maintainer's version-matched procedure.
   Preserve the existing identity and key. Keep remote power disabled and
   retain the existing WOL policy (WOL Keep); do not change either setting.
3. Verify agent version 0.5.0-beta.4, normal monitoring, service recovery
   after an ordinary local reboot, identity continuity and the absence of
   unintended power/WOL configuration changes.
4. Only after the agent check, the maintainer coordinates assignment of the
   exact private beta.4 Edge package through an explicitly supplied channel
   instruction. The public invitation is not a substitute.
5. With the Linux agent reporting the v1.1 hardware record with both WOL
   and suspend explicitly unsupported, the beta.4 driver is designed to
   select the computer-host-linux-nowake profile for a new Pi device or
   request the qualified one-time migration for an existing Linux device. This
   driver/profile transition has been tested with inert stand-ins on a real
   hub, not yet with a physical Pi. Observe the actual device/profile and
   preserve the existing device identity; do not delete or re-pair it.

Do not perform steps 2–5 until the maintainer explicitly authorizes them.
The exact physical Pi beta.1-to-beta.4 upgrade and migration remain open
qualification gates.

## 6. Expected no-wake profile and Stage A limits

The Linux no-wake profile retains monitoring, the Switch component and
Restart. It removes the Wake and Sleep controls. This does **not** mean
that shutdown and reboot are universally unsupported by Raspberry Pi
hardware; the agent may advertise those HTTP actions when host power is
explicitly enabled. The existing Stage A pilot remains monitoring-only:
keep host power disabled, do not enter a power key, and do not send
Switch On/Off, Wake, Restart or Sleep commands.

With the beta.4 candidate's update inventory empty, the firmware tile
reports the verified installed agent version and no update offer. It does
not install software. No automatic or privileged agent updater is present.

Physical remote power, WOL, Stage B/C acceptance and any change to the
monitoring-only policy require a separate qualification plan, tester
consent and local recovery access.

## 7. Stop conditions and reporting

Stop without making further changes if:

- The approved package, digest, build-info or source commit does not match.
- The live preview fails or does not positively identify the expected Pi.
- A mount, ownership, permissions, service or WOL check is unexpected.
- The upgrade result is uncertain, identity continuity is not established,
  or monitoring does not recover.
- The private driver package/channel does not match the maintainer's
  explicit instruction.
- The SmartThings device is duplicated, changes identity unexpectedly,
  or the profile differs from the qualified no-wake shape.

Do not try an older installer, reverse the driver profile, reset the
migration journal, delete the device, or improvise a rollback. Preserve
the installation and contact the maintainer.

A useful report includes the exact integration/agent/driver versions,
source commit and approved installer digest, Pi model, OS/kernel,
userspace architecture/bitness, hub model/firmware, network transport,
preflight outcome, profile and sanitized symptoms. Remove IP/MAC addresses,
serial numbers, UUIDs, tokens, keys, room/location labels and raw logs.

This procedure is a controlled qualification aid, not a public support
claim, general installer guide, release announcement or permission to
distribute the beta.4 candidate.
