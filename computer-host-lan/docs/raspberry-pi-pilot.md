# Raspberry Pi pilot — Computer Host LAN v1.1.0-beta.1

**Stage A: monitoring only.** This is a controlled, unsigned Raspberry Pi pilot, not a general v1.1 release or a declaration of Raspberry Pi support. Use only the exact qualified pilot ZIP from the published beta.1 release. Ordinary Linux and Windows installations should stay on stable v1.0.0. Existing pilot participants must keep their current agent, power and WOL settings unchanged; do not run another installer until migration instructions are provided.

## 1. Scope and prerequisites

The initial target is Raspberry Pi OS Lite 64-bit (Trixie or Legacy Bookworm) on a Pi 5 or Pi 4; Zero 2 W and other models can follow by agreement. Use a spare/test host with local recovery access, a trusted LAN and a SmartThings hub on the same network. Ethernet is preferred for the first pilot. Do not use a critical production host. Both kernel and userspace must be ARM64; 32-bit userspace is outside this pilot. systemd, Python 3.10+ and Avahi are required. The hub needs access to TCP 8765 and local mDNS (UDP 5353). Do not open the agent port to the Internet or disable network security controls.

Before receiving the package, run the following read-only checks as an ordinary user. Review the output before sending it to the maintainer. Do not post IP/MAC addresses, serial numbers, credentials or complete system logs.

~~~sh
printf 'Model: '; tr -d '\000' < /proc/device-tree/model; printf '\n'
grep -E '^(PRETTY_NAME|VERSION_CODENAME)=' /etc/os-release
uname -m
uname -r
dpkg --print-architecture
getconf LONG_BIT
python3 --version
systemctl --version | head -n 1
systemctl is-active avahi-daemon NetworkManager || true
for p in /run /tmp /usr/libexec /opt; do
    findmnt -T "$p" -no TARGET,FSTYPE,OPTIONS
done
stat -c '%n %U:%G %a' / /opt /usr/libexec /etc/systemd/system 2>/dev/null
command -v ethtool || echo 'ethtool: not installed'
cat /sys/power/state 2>/dev/null || true
free -m
df -h /
~~~

Report Ethernet or Wi-Fi separately; do not use ip link in shared output. If the machine already has Computer Host LAN, stop and consult the maintainer. The first pilot is a fresh install, not an upgrade or migration. Do not change mount flags, directory ownership/mode, WOL or power settings to pass a check.

## 2. Verify the supplied package

The published pilot ZIP supplies the ARM64 executable, its SHA-256 sidecar, build-info JSON, target-specific notices, checksum manifest and matching pilot guide. Confirm the expected source commit and installer SHA-256 through the maintainer's trusted communication channel. A checksum supplied with an unsigned executable is integrity evidence, not proof of publisher identity.

In a private download directory, run as your ordinary user:

~~~sh
name=computer-host-lan-v1.1.0-beta.1-linux-arm64-unsigned-installer
(
    set -eu
    for f in "$name" "$name.sha256" "$name.build-info.json" \
        computer-host-lan-v1.1.0-beta.1-linux-arm64-third-party-notices.txt \
        SHA256SUMS.txt; do
        test -f "$f"
        test ! -L "$f"
    done
    sha256sum --check "$name.sha256"
    sha256sum --check --ignore-missing SHA256SUMS.txt
    python3 -m json.tool "$name.build-info.json"
)
~~~

Do not proceed unless the four ARM64 files and SHA256SUMS.txt are present, all four ARM64 files report OK in the unified manifest check, and the installer digest and build-info match the maintainer's approved record (integration 1.1.0-beta.1, Linux agent 0.5.0-beta.1, runtime linux-arm64, exact candidate commit). A missing or mismatched file is a stop condition. Do not run any rc.5-labelled ARM64 build, source script or unqualified CI artifact.

## 3. Install with power disabled and WOL Keep

If a wired adapter is present, collect the existing WOL setting before installation where observable. With local administrator authorization, use ethtool on that specific adapter and record only the Supports Wake-on and Wake-on fields; if unavailable, record NOT TESTED. Do not set or change WOL. The optional installer wol-check reports installer ownership, not actual NIC support; record only the wol_status/error_code, before and after if available.

Run the verified installer as an ordinary user, not with a sudo prefix.

~~~sh
chmod u+x "./$name"
"./$name" cli plan --action install --power disable --wol keep
"./$name"
~~~

In the wizard, choose disabled power control, and explicitly choose **Keep existing WOL configuration**. A fresh wired install otherwise defaults to Configure, even with power disabled. Do not pin a WOL interface. Review the plan before typing INSTALL. The installer will request administrator authorization.

Alternatively, on a host with suitable noninteractive authorization, use:

~~~sh
"./$name" cli install --confirm INSTALL --power disable --wol keep
~~~

If installation reports a refusal or uncertain result, stop, retain state and consult the maintainer. Do not repeatedly retry, remove credentials or relax security policy.

## 4. SmartThings

Use the existing public Computer Host LAN Edge driver (stable 0.4.9), not the candidate Edge package. See the [SmartThings setup guide](smartthings.md) for channel enrollment and discovery. Scan nearby once for the new host. Do not delete/re-pair an existing device. Leave Enable shutdown/reboot/suspend off and the power key and WOL MAC override unset.

**Do not use On, Off, Wake, Restart or Sleep or create routines invoking them.** The current public driver can still send a magic packet and display Starting when On/Wake is requested despite disabled power commands. This is a known limitation; Stage A does not test remote power.

## 5. Acceptance checklist

Record PASS, FAIL, NOT TESTED or N/A for each check; do not infer missing results.

| Check | Expected observation |
| --- | --- |
| Preview and fresh install | Clean completion, terminal restored, no unexpected prompts or duplicate device |
| Host service | Active, enabled |
| Power socket | Inactive, disabled; no power opt-in/WOL interface drop-ins |
| WOL | Before/after ownership and available hardware modes unchanged; missing observation NOT TESTED |
| Discovery | One Computer Host LAN device, existing public driver |
| Monitoring | Running status, CPU/RAM/root storage/uptime; temperature/load where supported |
| Local reboot | Host returns; service resumes automatically; same device and metrics recover |
| Soak | 24 hours monitoring where practical, no unexpected errors or resource growth |
| Status and repair | Only with maintainer agreement; clean transaction, device identity remains |
| Uninstall and retained-state reinstall | Only if agreed, using the matching installer; keep identity and network policy, reinstall with INSTALL and disabled power/WOL Keep |
| Physical mount observation | Record actual /run and /tmp policy; no remounting |

A local read-only service check:

~~~sh
systemctl is-active linux-host-agent.service
systemctl is-enabled linux-host-agent.service
systemctl is-active linux-host-agent-power.socket || true
systemctl is-enabled linux-host-agent-power.socket || true
for p in /etc/systemd/system/linux-host-agent.service.d/enable-power.conf \
         /etc/systemd/system/linux-host-agent.service.d/90-wol-interface.conf; do
    if test -e "$p" || test -L "$p"; then
        printf 'Unexpected drop-in: %s\n' "$p"
    fi
done
~~~

Do not send power requests or magic packets as part of physical Stage A. Automated CI already tests the disabled endpoint refusals. Local reboot is an ordinary operating system action, not an Edge command; save work first and ensure local recovery access.

## 6. Report and stop conditions

Send model, OS/kernel/userspace architecture, transport, hub model/firmware and actual driver version, approved installer digest, mount flags, checklist outcomes, and concise sanitized symptoms. Do not post installation IDs, key/token values, hashes of credentials, MAC addresses, IP addresses, raw journal output or configuration files. Screenshots must be reviewed/redacted. Stop if the agent or socket state differs, a WOL change is observed, or recovery becomes uncertain. Use the [troubleshooting guide](troubleshooting.md) and contact the maintainer before making changes.

There is no physical remote shutdown, reboot, suspend or Wake-on-LAN qualification in Stage A. Hardware-dependent capability handling and later power testing belong to a separate stage.
