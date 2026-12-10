# Troubleshooting

Use the [Windows](install-windows.md) or [Linux](install-linux.md) installer matching your release. Do not substitute development binaries.

## Hub or computer not found

Confirm computer and hub are on the same trusted LAN and that client isolation or VLAN rules do not prevent communication. Install Computer Host LAN, not the old Linux Host LAN driver. Windows Setup can retry hub search or accept the hub's IPv4 manually. In SmartThings, Scan nearby is for new devices only; refresh an existing device instead.

## Firewall and Avahi

The hub needs TCP 8765 (or the configured port) on the computer; discovery needs local UDP 5353/mDNS. Never forward the agent port to the Internet or disable firewall protections.

Windows PowerShell:

```powershell
Get-Service ComputerHostAgent
Get-NetConnectionProfile
Invoke-RestMethod http://127.0.0.1:8765/v2/health
```

Linux terminal:

```sh
systemctl status linux-host-agent.service
systemctl status avahi-daemon.service
curl -fsS http://127.0.0.1:8765/v2/health
avahi-browse -rt _computerhost._tcp
```

Use the actual configured port if different. A successful local health request does not establish hub reachability. Windows Setup opens a Private-profile rule scoped to the hub or explicitly selected LocalSubnet. Only change the network to Private if it is genuinely trusted. This TCP rule is created in Windows Defender Firewall only; Setup does not configure a third-party firewall or open mDNS. If a third-party security suite supplies the active firewall, it may ignore the Windows rule. Add an equivalent inbound allow rule in that suite for TCP 8765 (or the configured agent port), limited to the SmartThings hub's IP, and permit local multicast DNS/DNS-SD traffic on UDP 5353 on the trusted LAN. Keep both limited to the trusted network; do not disable the firewall, broadly open the agent port or expose it to the Internet. Linux does not automatically change firewall rules or start Avahi. Check the trusted LAN's firewall zone and allow agent TCP only from the hub where practical, plus the required local mDNS traffic. Verify Avahi is running and advertising; if the directory was absent at install time, install/start Avahi according to your distribution and repair the agent installation.

### Avahi / mDNS

Before installing the agent, check that the Avahi daemon is running:

```sh
systemctl is-active avahi-daemon.service
```

If Avahi is missing, install the daemon and browsing tools appropriate for
your distribution. Examples (choose only the applicable one):

- Debian/Ubuntu: `sudo apt install avahi-daemon avahi-utils`
- Fedora: `sudo dnf install avahi avahi-tools`
- Gentoo: `net-dns/avahi` (ensure the distribution's D-Bus and systemd
  integration is available).

On a trusted systemd host, if permitted by your local policy, enable and
start the installed daemon with
`sudo systemctl enable --now avahi-daemon.service`.
Install the prerequisites before running the agent installer: it only
installs the managed Avahi service file when `/etc/avahi/services` exists.
If you installed Avahi afterward, resolve any pending recovery first, then
rerun the verified installer. The interactive wizard automatically chooses
upgrade when it detects an existing installation. Alternatively, use the
documented `cli repair --confirm REPAIR` action with an already-authorized
noninteractive elevation provider (see [Linux CLI](install-linux.md#noninteractive-cli)). Do not delete the retained
identity or SmartThings device.

After installation, verify the agent advertisement on the local network:

```sh
avahi-browse -rt _computerhost._tcp
```

Look for your computer and its expected address/port, not just any
Computer Host LAN agent. A local result does not establish that the hub
can see it. Keep multicast DNS (UDP 5353) available on the trusted
hub-facing network; guest isolation, VLANs or multicast filtering may
prevent discovery. Do not expose mDNS to untrusted networks.

### firewalld and other firewalls

If firewalld is active, inspect the runtime configuration as administrator:

```sh
sudo firewall-cmd --get-active-zones
sudo firewall-cmd --zone=ZONE --list-all
```

Replace `ZONE` with the zone that actually applies to the hub's traffic;
check the interface and any source-based zone assignments. Use the
agent's configured TCP port (default 8765) and the hub's actual IPv4.
For example, the following adds a **temporary, hub-scoped IPv4 rule**
for testing only. Replace both the example zone `home` and the reserved
documentation address `192.0.2.20` with your own values, and adjust the port
if necessary. Do not use this rule on an untrusted network.

```sh
sudo firewall-cmd --zone=home --add-rich-rule='rule family="ipv4" source address="192.0.2.20/32" port port="8765" protocol="tcp" accept' --timeout=5m
```

The rule expires after five minutes. If hub connectivity works, add
the same reviewed rule to the permanent configuration. Replace the zone,
hub IPv4 and port just as for the temporary rule:

```sh
sudo firewall-cmd --permanent --zone=home --add-rich-rule='rule family="ipv4" source address="192.0.2.20/32" port port="8765" protocol="tcp" accept'
sudo firewall-cmd --reload
```

Before reloading, review the permanent configuration and any unrelated
runtime-only rules: reloading replaces runtime policy with permanent policy,
which can remove other temporary rules and affect connectivity. Do not reload
until it is safe for your host. The temporary test rule is replaced by the
permanent rule, as intended. Verify hub connectivity again. Check runtime
and permanent policy separately; avoid copying unrelated runtime rules
into permanent policy. Reserve the hub's IP or update the rule if it changes.

Check mDNS separately on the trusted LAN (firewalld's `mdns` service may be
appropriate there). If using UFW, nftables or another firewall, apply
the equivalent hub-scoped rule using that firewall's own administration
tools. A missing firewalld warning does not mean the firewall is inactive
or that traffic is permitted. Do not disable the firewall, broadly open
the agent port or forward it to the Internet.

## IP address changed

A computer address change and a hub address change are different. Allow the driver to rediscover the computer; verify any manual host override still points at the correct host. If the hub's address changed, a hub-scoped Windows firewall rule may need an explicit scope update using Setup or [Set-WindowsHubAddress.ps1](install-windows.md#powershell-fallback). Update any Linux hub-scoped firewall rule as well. A router DHCP reservation for the hub helps prevent this. Never delete the device or reset its key to repair an address change. If recovery does not occur, report the elapsed time and exact versions.

## Power command refused or generic app error

A refused command may produce a generic network/server error in SmartThings even while monitoring works. Not every error means refusal. Check host power opt-in, Enable shutdown/reboot/suspend in device settings, and that Power control key contains the matching 64 hexadecimal characters copied from the computer's installation. A missing or malformed key in the device preferences can prevent a power request; a missing/unsafe Windows host token can leave monitoring available with power disabled. After reusing rc.2 state, enable remote power again during setup if it was previously enabled. After host power is enabled, SmartThings may take time to recognize the newly available actions (about one minute observed on Gentoo, not a guaranteed maximum). Refresh the device and allow metadata to update before testing a new deliberate command; never repeat an earlier request whose acceptance is uncertain. Do not publish the key. Check redacted logs for refusal or transport failures.

See [Host Status and the switch](smartthings.md#host-status-and-the-switch). An accepted request is not proof of completed shutdown or reboot. Never replay a power command that might already have been accepted. Save work and keep physical access.

## Metrics missing

Refresh the existing device and check service health using the commands above. Confirm the installed agent and driver versions. Some fields are optional on older protocol-v2 agents. Windows does not fabricate CPU temperature or Linux load averages. Linux filesystem available space may exclude reserved blocks; Used + Available need not equal Total.

## Firmware version tile shows no update

The checked-in beta.5 release source keeps its update-target inventory empty. A separate, verified beta.5 advertising Edge package is assigned to the Beta Testers channel and includes targets for the published beta.5 agent; eligible beta.4 hosts can receive a manual offer. The SmartThings Update action only acknowledges the offer and starts a pending request. It does not download, run or install the agent. Download the matching published installer, verify its SHA-256, and run it manually after confirming the correct beta driver is installed. Do not substitute a CI artifact or create a local update target. The physical Pi tester displayed an offer while still on the beta.4 agent but did not request or install it; the maintainer has intentionally deferred the beta.5 Pi update and will provide the final v1.1.0 release directly after publication. The physical Windows offer lifecycle is also unqualified. No automatic privileged updater is present.

## Wake or Sleep controls are missing

The v1.1 Linux driver can assign the computer-host-linux-nowake profile
when the agent reports a valid hardware-capability record with both
Wake-on-LAN and suspend explicitly unsupported. This profile retains
monitoring, Switch and Restart, but deliberately omits Wake and Sleep.
It is not a preference that can be changed in the app, and manually
switching profiles is not a supported workaround.

On a confirmed Pi, Switch On is rejected without sending a magic packet
or publishing Starting. Shutdown and reboot may still be advertised if
host power is explicitly enabled; Stage A pilot installations keep power
disabled and must not send remote power commands. The coordinated beta.4 physical Pi monitoring-only upgrade and visible
no-wake migration passed (#297); ordinary reboot and optional power were not
captured. No beta.5 Pi upgrade is planned. The pilot tester will receive the final
v1.1.0 release after publication with installation coordinated directly by
the maintainer. Existing beta.1 pilot participants must preserve their
installation and follow the [immutable pilot guide](raspberry-pi-pilot.md).

## Sleep or Wake-on-LAN not working

Check the NIC's wake support, firmware settings, supported sleep states, and network connectivity. On Windows, `powercfg /a` reports supported sleep states. On Linux, `cat /sys/power/mem_sleep` can show available suspend modes. WOL is best effort; Modern Standby, hibernate, Fast Startup and S5 wake vary by device. A confirmed Raspberry Pi reports WOL unsupported: do not try to configure it, and retain WOL Keep. On other Linux hosts, choose maintenance 2 → change power or WOL settings, then Configure on a supported wired adapter. Fresh setup suggests Configure only after positive non-Pi hardware classification; upgrades retain the existing policy. Ordinary-user ethtool may report permission denied; hardware support is checked after authorization. If ethtool is missing or support cannot be checked, the agent can install without WOL and shows a warning. Install ethtool if missing and retry setup. If a network policy or ownership conflict is reported, leave it unchanged and investigate NetworkManager or /etc/systemd/network. Windows NIC WOL remains manual. Verify that the running agent has supplied WOL metadata and retain physical recovery access. Do not assume every advertised power action succeeds on every host.

## Uptime looks too long (Windows)

The agent reports the time since Windows last really started, the same value as Task Manager (Performance → CPU → Up time). With Fast Startup, commonly enabled on Windows 11, "Shut down" can retain the kernel session, so the uptime continues; Restart resets it. Some network adapters cannot wake from this kind of shutdown. If Wake-on-LAN works from sleep but not after Shut down, try disabling Fast Startup (Control Panel → Power Options → Choose what the power buttons do).

## Installer refuses unsafe state or upgrade fails

Stop and preserve installation identity, credentials, rollback material and journals. Follow [upgrade and recovery](upgrade.md); do not purge state or delete a pending protected journal to bypass refusal. After rc.2 uninstall, use menu option 1 and REUSE before attempting historical restore. If reuse cannot be validated, seek support; a deliberate [completely fresh installation](upgrade.md#start-completely-fresh) creates a different SmartThings device and requires rebuilding routines. Never use that path simply to repair an upgrade.

### Linux installer executable permissions

If Setup stops before administrator authorization with
`running installer image has unsafe metadata`, verify the installer against
its published SHA-256 checksum and run `chmod 700` on the verified file,
then start it again as your ordinary user. On systems with a group-writable
download default (for example Ubuntu with umask 002), `chmod u+x` alone
can leave mode 0764, which the protected handoff intentionally refuses.

If the file is on a USB stick or network share that cannot enforce the
required Unix permissions, download or copy it to a private directory on
an executable local Linux filesystem (for example under your home
directory), verify the checksum there, and set mode 700 before running it.
Do not bypass the check by running the installer as root, changing
filesystem security policy, or loosening permissions. If the refusal
persists, report the error and file mode/ownership; do not share keys.

### Linux installer filesystem refusal

The published rc.3 and rc.4 installers can report `outcome_unknown`
before installing anything when `/run` is mounted `noexec`. On an affected
host, use the v1.0.0 release; do not make `/run`
or temporary storage executable as a workaround. Keep the existing agent,
identity, credentials and recovery material. A version-matched installer
must be obtained from the trusted release page, not an ordinary CI build.

Stable v1.0.0, beta.4 and beta.5 support `noexec` on `/run`
and their bundled temporary storage, but the fixed protected executable
handoff location under `/usr/libexec/computer-host-lan-handoff` must be
writable and executable. Use only the matching published release installer;
for beta.5, wait until the matching prerelease is published and follow the separate beta enrollment and download instructions.
The following refusal codes distinguish problems:

| Code | What to check |
| --- | --- |
| `handoff_noexec` | Actual mount policy at the protected staging directory (or its existing parent) |
| `handoff_unavailable` | Root ownership, real directories, permissions, free/writable storage and executable mount policy |
| `untrusted_root_launcher` | Obtain a verified installer, run as an ordinary user; do not call internal bootstrap modes |
| `unsafe_managed_parent` | Root ownership, directory type and no group/other write permission on managed parents and their ancestors |

Have an administrator inspect the reported layout. Read-only inspection
commands include `findmnt -T /run`, `findmnt -T /tmp`,
`findmnt -T /usr/libexec` (or the nearest existing parent), and
`namei -l /opt/linux-host-agent`, `namei -l /etc/systemd/system`,
`namei -l /etc/systemd/system/linux-host-agent.service.d` and
`namei -l /etc/avahi/services`. A missing managed leaf is not itself
an unsafe parent. For staging also inspect
`namei -l /usr/libexec/computer-host-lan-handoff` if present.
Do not recursively change permissions or ownership, follow unexpected
links, disable mount restrictions or delete installer state. Correct only
a verified unsafe layout in accordance with the administrator's policy;
if the protected executable storage cannot be provided, the installer
cannot perform privileged operations on that layout.

A definite pre-bootstrap refusal does not establish that an earlier
transaction is clean. For an unknown result, check status first and do
not retry a modifying operation blindly. If recovery reports an unsafe
managed parent and a pending transaction, retain the evidence, correct
the verified path and retry **Recover**, not Upgrade or Install.

### Abandoned Linux installer handoffs

The v1.0.0 and later candidate installers create a root-owned 0700 directory
`/usr/libexec/computer-host-lan-handoff`. It normally contains no files
after an operation. Abrupt termination or shutdown may leave a
`handoff-<32 lowercase hexadecimal digits>/installer` entry (a full or
partial installer copy). These copies persist across reboot and uninstall,
are not reused by the installer, and are not automatically reclaimed.
There is no need to remove an empty staging root.

An administrator may inspect it locally, for example:

```sh
sudo ls -ld -- /usr/libexec/computer-host-lan-handoff
sudo ls -la -- /usr/libexec/computer-host-lan-handoff
```

Use the following limited cleanup procedure only during an exclusive
maintenance window when **all** installer, elevation and bootstrap
processes are known to have exited, no transaction is active or pending,
and no new installer can start. Status alone or an available bootstrap
lock is not proof of this: staging precedes that lock. If any process,
transaction, entry or ownership is uncertain, leave it in place and seek
support.

Inspect the exact entry using `ls -ld` and `stat` without following
links; confirm the staging root and its parent chain are protected real
directories. Confirm the selected child is a root-owned 0700 real
directory with the expected name and contains only the expected
root-owned regular single-link `installer` file (or is empty).
Remove only that verified inactive file, then remove its now-empty
directory with `rmdir`. Do not execute a retained copy, use recursive
deletion, wildcard deletion or an automated sweep, or remove unknown
entries. The installed helper `/usr/libexec/computer-host-lan`, its
promotion siblings, `/var/lib/computer-host-installer`, private state,
backups and journals are **not** abandoned handoff copies and must not be
removed as part of this procedure.

### Windows state or configuration refusal

If Setup or the ZIP installer reports unusual state ownership or permissions,
do not delete or purge the folder. Preserve the installation identity and
control key privately. A rejected preflight leaves the existing service and
files unchanged.

Older installations or manually changed state may be owned by an individual
administrator instead of the built-in Administrators group. If an
administrator has verified that the affected entry is genuine installation
state, its original owner is trusted, its permissions are otherwise safe,
and the entry and its parent path are not links or reparse points, correct
only the reported ownership. For example, **only if the reported entry is
the state directory itself**, in an elevated Command Prompt:

```bat
icacls "%ProgramData%\ComputerHostAgent" /setowner *S-1-5-32-544
```

The SID selects the built-in Administrators group regardless of Windows
display language. If a particular retained file is reported instead, have
the administrator inspect that file and correct its owner individually.
Do not recursively change ownership, reset access permissions, or follow
links to bypass validation. Keep a private backup of legitimate state
before making changes. Retry Setup only after the correction succeeds.
Changing ownership does not remove unsafe access permissions or prove
that a previously exposed key is still trustworthy. If ownership, access
or provenance is uncertain, stop and seek assistance; if the key could
have been exposed, arrange deliberate credential recovery and replacement
rather than continuing with a potentially compromised key.

If the refusal concerns the configured HTTP port, have the administrator
inspect the existing appsettings.json under the Computer Host Agent
program directory. Preserve the valid custom port, or explicitly choose
a valid replacement (1024–65535); removing the Port setting selects the
default 8765. Do not delete the entire configuration file to bypass the
check.

### Windows credential or firewall recovery refusal

**Missing or invalid control key.** If the existing service previously had
power enabled, the installer refuses to replace a missing key automatically.
When power is requested, a malformed or oversized retained key is also
refused. If you have a verified private backup of the original key for this
same installation, have an administrator recover it using the existing
protected state permissions. If exposure is suspected, arrange deliberate
credential replacement instead. To continue monitoring without power,
explicitly choose monitoring-only in Setup (or the ZIP installer's
`-DisablePower` option) and disable power commands in the SmartThings
device preferences. This leaves the retained state in place. Never post
the key or delete the state directory to bypass this check.

**Missing or invalid installation identity.** Preserve the state and any
rollback material. Have an administrator recover the original, verified
installation-id from a private backup of this same computer, with safe
ownership and permissions. Do not copy another computer's identity, invent
a UUID or delete the SmartThings device. If no verified original identity
is available, seek assistance before choosing a deliberately fresh
installation; a new identity creates a different SmartThings device.

**Firewall rule exists without a registered service.** This may indicate
manual service removal or incomplete cleanup. First check whether an
upgrade snapshot exists; if it does, follow [upgrade and recovery](upgrade.md)
rather than removing rules. Have an administrator inspect the named rule
in Windows Defender Firewall with Advanced Security, its program path,
direction, protocol, port, profile and remote scope. Only if the service
is confirmed absent and the rule is verified as an unused leftover of this
installation should the administrator remove that specific rule, then
retry with the intended hub address. For example, in elevated PowerShell,
after those checks:

```powershell
Remove-NetFirewallRule -PolicyStore PersistentStore -Name ComputerHostAgent-TCP8765
```

Do not remove an unknown or unrelated rule, other firewall rules, or the
private state folder.

**Unsupported or disabled existing firewall rule.** An upgrade refuses
when it cannot reliably restore the rule's settings. A disabled rule may
be intentional. Do not automatically enable it or broaden its scope to
bypass the refusal. Ask an administrator to inspect the rule and any
local policy, preserve its original settings, and determine whether the
supported Private-profile, inbound TCP rule with the intended hub address
or explicitly chosen LocalSubnet scope is appropriate. Correct the rule
only after that decision, then retry. If the rule must remain customized
or disabled, seek assistance; the ZIP installer's explicit
`-SkipFirewall` option leaves firewall configuration untouched and requires
the administrator to manage the network access separately.

If cleanup or restoration was reported incomplete, retain all remaining
rollback material and state, and follow [upgrade and recovery](upgrade.md).
Do not treat incomplete cleanup as a successful installation.

## Reporting a problem

Report exact OS, agent and driver versions, symptoms, whether local health works, and redacted logs. Never share control keys, nonces, signatures, UUIDs, IPs or MAC addresses. See [security](../SECURITY.md).

### Collect diagnostics safely

- Windows: from the version-matched fallback ZIP, run
  ` .\scripts\Collect-WindowsDiagnostics.ps1 ` following its help. Review the
  collected report before attaching anything. `powercfg /a` is useful for
  sleep/wake issues.
- Linux: the version-matched source-only ZIP contains the read-only
  `scripts/beta-report.sh` (use `--port PORT` for a custom agent port).
  Do not elevate legacy source installation scripts. Read service status and
  relevant journal messages locally, and redact them before sharing.
- SmartThings: note the actual installed Edge driver version, hub firmware,
  platform and elapsed time. Debug logging is optional; turn it off afterwards.
  Do not post unreviewed driver logs or screenshots.

Report ordinary bugs in the [issue tracker](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/new/choose)
or the [Community discussion](https://community.smartthings.com/t/st-edge-computer-host-lan-bring-windows-and-linux-computers-into-smartthings-public-beta/312605).
For security concerns use the private reporting procedure in [SECURITY](../SECURITY.md).
See the [volunteer checklist](testing.md) for useful test cases.

## Linux power configuration refusal

An upgrade refuses an unrecognized or unsafe `enable-power.conf` rather than
silently overwriting administrator settings. Keep the original file and check
its ownership, permissions and contents. See [power configuration compatibility](https://github.com/ldeora/SmartThingsEdgeDrivers/blob/computer-host-lan-v1.0.0/computer-host-lan/docs/reference/linux-installer.md#power-configuration-compatibility)
for the recognized templates and safe administrative review. Do not delete
private state, credentials or backups to work around the refusal.

### Agent rejects the host name (HTTP 421)

With Host validation enabled in the agent, a custom Static host address
may be refused even if DNS resolves correctly. After the configured
failure threshold, Host Status can show **Unknown**; the hub log shows
`HTTP status 421 (agent rejected host name; use the IP address or configure an agent host alias)`.
This is an HTTP refusal, not evidence that the computer is off or
suspended. However, the hub may fail to resolve the configured name
before it sends any HTTP request. A resolver/transport failure can also
lead to Unknown, but it is not an HTTP 421 and does not prove that the
agent received an unauthorized Host value. The hydra beta.4 physical
qualification encountered this limitation: the hub could not resolve
the attempted mDNS name, so no live 421 was observed; the maintainer
accepted the overall physical qualification alongside automated 421
rejection coverage. See the
[beta.4 acceptance record](https://github.com/ldeora/SmartThingsEdgeDrivers/blob/e1a2d74f6f514f63dfa8c946429e388aeed05d49/computer-host-lan/docs/design/v1.1-beta4-hydra-physical-acceptance.md).

Use the computer's IP address or authorize its exact trusted DNS alias
in the agent settings
([Linux](install-linux.md#static-host-address-using-a-custom-dns-name-v11),
[Windows](install-windows.md#static-host-address-using-a-custom-dns-name-v11)).
Do not delete the device, reset its identity/key, or disable firewall
protection. After correcting the address or alias, press Refresh.
