# Install on Windows

Use the instructions matching the version of the package you downloaded.

For opt-in Windows v1.1.0-rc.1 testing, use the matching prerelease only when published on the
[GitHub Releases page](https://github.com/ldeora/SmartThingsEdgeDrivers/releases) and verify that the matching RC driver 0.5.0-rc.1 is available before installation. Keep local recovery access.
For ordinary Windows installations, use
[stable v1.0.0 and its matching guide](https://github.com/ldeora/SmartThingsEdgeDrivers/blob/computer-host-lan-v1.0.0/computer-host-lan/README.md).

## 1. Prepare and download

Use Windows 11 x64 and a SmartThings hub on the same trusted private LAN.
For RC1 testing, download the exact
`computer-host-lan-v1.1.0-rc.1-windows-x64-unsigned-setup.exe` and
`SHA256SUMS.txt` from the matching prerelease on the
[GitHub Releases page](https://github.com/ldeora/SmartThingsEdgeDrivers/releases).
Do not substitute ordinary CI artifacts or an older installer. In PowerShell
in the download directory:

```powershell
Get-FileHash -Algorithm SHA256 -LiteralPath '.\computer-host-lan-v1.1.0-rc.1-windows-x64-unsigned-setup.exe'
```

Compare the full hash with the corresponding manifest entry. Stop on mismatch. Windows packages are unsigned; unknown publisher, SmartScreen and Smart App Control may warn or block. A matching checksum is not publisher authentication or a code signature. Do not disable protections to run an untrusted file.

## 2. Run Setup

For RC1 testing, install the driver from the separate
[beta tester invitation](https://bestow-regional.api.smartthings.com/invite/KajaobWDLW23) first,
verify the exact driver version and existing device operation (if upgrading),
and only then upgrade the agent. For a fresh installation, install the RC
driver before the agent. Setup, installed connection HTML and fallback
instructions provide the matching beta invitation. For older packages, use
the invitation in the matching release guide.
If you accidentally return the hub to stable 0.4.9, reinstall Computer Host LAN
from the beta channel, verify the installed RC driver 0.5.0-rc.1 and check existing
device monitoring. Do not delete devices or downgrade the agent.
Run the verified Setup as administrator.

The screenshots below show the actual Windows Setup from v1.1.0-beta.5,
captured automatically on a Windows CI runner in
[workflow run 48292781622](https://github.com/ldeora/SmartThingsEdgeDrivers/actions/runs/48292781622)
on 9 December 2026. They illustrate the wizard; your downloaded Setup will
show its own version and release-specific invitation. The example hub address
192.0.2.20 is reserved for documentation; use your own hub address instead.

![Setup welcome page (v1.1.0-beta.5)](images/windows-setup/01-welcome.png)

**Upgrading?** Run Setup directly over the previous Setup or ZIP installation; do not uninstall or purge state first. An existing installation shows a keep-current-settings summary when its hub/firewall scope and power preference are valid. Click Next to keep them; choose Change settings only when needed. Missing or ambiguous scope requires an explicit selection. See [upgrade](upgrade.md).

![Upgrade page that keeps the current settings (v1.1.0-beta.5)](images/windows-setup/02-upgrade.png)

**SmartThings hub.** Confirm the discovered hub, use Search again, or type its IP address; the status line then shows the address Setup will use. Give the hub a fixed IP address in your router. Prefer the hub-only Private firewall rule; choose the local-network option under Advanced options only if necessary.

![Hub address entered manually, with Advanced options expanded](images/windows-setup/02-hub-address.png)

If you cannot determine the hub address, the [local-network option](images/windows-setup/02-hub-local-network-option.png) permits devices on the trusted Private network to connect instead. During an upgrade, [the previous hub address can be retained](images/windows-setup/02-hub-retained-address.png).

**Power management.** Leave "Allow SmartThings to shut down, restart and put this PC to sleep" off for first-time monitoring. To switch the PC on from SmartThings, enable Wake-on-LAN in the network adapter's properties and in the BIOS/UEFI; Setup does not change these settings.

![Monitoring-only installation, with optional power control left unchecked](images/windows-setup/03-power-monitoring-only.png)

If you intend to use shutdown, restart or sleep, [enable the optional power-control checkbox](images/windows-setup/03-power-enabled.png). Existing installations retain their power-control setting unless you change it.

## 3. Connect to SmartThings

Follow [SmartThings setup](smartthings.md#add-a-computer). Refresh an existing device instead of pairing again.

After a new installation, Setup shows the connection page below. Use the
**Open driver channel** or **Copy invitation link** button in your actual
Setup, or the matching invitation above.

The example shows the beta.5 Beta Testers invitation. For your release,
use the invitation in your own Setup or its matching installation guide.
Do not copy the address from the image.

![Connect to SmartThings page (v1.1.0-beta.5 Beta Testers channel)](images/windows-setup/04-connect.png)

If you enabled power control, Setup can show the private power control key.
A successful upgrade skips the connection page; if the existing power key
was retained, Setup also skips the key page. Keep the existing key private.

## 4. Check operation

Verify CPU, RAM, disk, uptime and host status. Windows ARM64 is not a supported installer target; this guide is for Windows x64. If a valid retained key was kept, no new key setup is needed. If monitoring is not working, check [troubleshooting](troubleshooting.md). Optional remote power requires host opt-in, Enable shutdown/reboot/suspend and the matching private 64-hex Power control key in device settings. Save work and keep physical access before testing. Sleep and Wake-on-LAN depend on hardware.

See [upgrade and recovery](upgrade.md).

## 5. Maintenance and network changes

Use Windows Installed apps for normal removal (identity/key retained). To
update the hub IP, use the matching package's Set-WindowsHubAddress.ps1 as described in [PowerShell fallback](#powershell-fallback). For an abandoned upgrade
snapshot use Setup's recovery or the matching ZIP's documented restore
script. See [maintenance journeys](upgrade.md) before a reinstall or fresh start.

## 6. Frequently asked questions

### What does Setup install, and where can I see it?

- **Program files** in `C:\Program Files\Computer Host Agent`: the agent with its own .NET runtime (nothing else to install), its settings file `appsettings.json`, a `Docs` folder (connection guide, licence, third-party notices) and an `Installer` folder with maintenance scripts.
- **A Windows service**, "Computer Host Agent (monitoring)" (`ComputerHostAgent`). It runs as the limited LocalService account and starts with Windows. See `services.msc`.
- **A firewall rule**, "Computer Host Agent (trusted LAN)": incoming TCP 8765 by default (or your configured port), Private networks only, limited to your hub (or the local network if you chose that option). See Windows Defender Firewall → Advanced settings → Inbound Rules.
- **The installation identity and key** in `C:\ProgramData\ComputerHostAgent`.
- **A Start menu entry**, Computer Host LAN → Connect to SmartThings, and **an entry in Settings → Apps → Installed apps**: "Computer Host LAN - Windows Agent".

Setup installs no drivers, scheduled tasks or browser components. Its hub search runs from a temporary folder and is not kept.

### Why does Setup refuse to upgrade my existing installation?

Setup and the ZIP installer refuse unusual state-folder permissions or an
invalid configured port before changing the existing installation. Do not
delete the state folder or remove your SmartThings device. If a trusted
individual administrator owns the original state, an administrator may
be able to correct ownership without losing the device or key. Follow the
[Windows state and configuration troubleshooting instructions](troubleshooting.md#windows-state-or-configuration-refusal)
before retrying.

### How do I uninstall it?

Settings → Apps → Installed apps → "Computer Host LAN - Windows Agent" → Uninstall. This removes the service, program files, firewall rule and Start menu entry.

`C:\ProgramData\ComputerHostAgent` stays on purpose, so a later reinstall continues as the same SmartThings device. For deliberate permanent removal of identity and credentials, follow [start completely fresh or retire a computer](upgrade.md#start-completely-fresh). Removing the driver from the hub is optional and affects other computers using it.

### Is Setup available in German?

Not yet. The device capabilities include German translations; Setup itself is English. A German Setup is planned for v1.2 ([#210](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/210)).

### Why does the uptime show several days although I shut the PC down?

See [Windows uptime and Fast Startup](troubleshooting.md#uptime-looks-too-long-windows).

## PowerShell fallback

Prefer graphical Setup on Windows x64. If Setup cannot be used, obtain the
exact matching Windows ZIP from the RC1 prerelease. Complete RC driver
installation in Beta Testers first and use the matching invitation in the RC1 fallback
ZIP instructions. For older packages use the matching release guide.
Verify the ZIP checksum,
extract it and open Windows PowerShell as Administrator in its directory:

```powershell
$hubIPv4 = '192.168.1.20' # Replace with your hub's IPv4
.\scripts\Verify-Package.ps1
.\scripts\Install-WindowsAgent.ps1 -WhatIf -HubIPv4 $hubIPv4
.\scripts\Install-WindowsAgent.ps1 -HubIPv4 $hubIPv4
Get-Service ComputerHostAgent
Invoke-RestMethod http://127.0.0.1:8765/v2/health
```

On fresh installation use the actual hub IPv4, or explicitly select
`-LocalSubnet` instead (Private networks only). On upgrade, omit scope
and power flags to retain valid previous settings; if scope is missing or
ambiguous, explicitly select a valid replacement. To change power use
`-EnablePower` or `-DisablePower`. Do not combine opposing choices.
Use the actual configured HTTP port if different. Do not disable platform
security controls. If a script is blocked, consult the administrator and
the trusted package's documented verification procedure.

After installation, follow [SmartThings setup](smartthings.md). If power
was enabled, retrieve the existing key privately from an elevated prompt:
`Get-Content "$env:ProgramData\ComputerHostAgent\control-token"`.
For script-based removal use `.\scripts\Uninstall-WindowsAgent.ps1`
(without `-PurgeState`). See [maintenance](upgrade.md) for recovery or a
deliberate fresh start.

To change a hub-scoped firewall address without reinstalling, run the
installed maintenance script from elevated PowerShell, replacing the IP:

```powershell
& "$env:ProgramFiles\Computer Host Agent\Installer\Set-WindowsHubAddress.ps1" -HubIPv4 192.168.1.20
```

See [firewall troubleshooting](troubleshooting.md#firewall-and-avahi).


### Static host address using a custom DNS name (v1.1)

Agents with Host validation accept IP literals, localhost, the
computer's own hostname, locally known FQDN and short-name.local.
Local names are determined at startup; restart the agent after renaming
the computer or changing its DNS domain.
If your SmartThings Static host address uses a different DNS alias,
use the IP address instead or authorize the exact trusted name before
upgrading. As an administrator, add the following property inside the
existing `HostAgent` object in the installed
`appsettings.json` (preserve other settings):

```json
"AllowedHostAliases": "media.lan,backup-pc.lan"
```

Restart the ComputerHostAgent service after editing. Setup/ZIP upgrades
preserve existing appsettings values; keep a copy for uninstall or
historical restore. Only exact DNS names you control are allowed, up to
16 comma-separated names, no wildcards, URLs or ports. Invalid alias
configuration prevents startup. Firewall and HMAC requirements remain
unchanged.

### Known Sleep limitation

On Windows Modern Standby (S0 low-power idle) PCs, Sleep may be offered
but may not work. v1.1 retains the existing Windows power behavior;
hardware-specific Windows suspend enforcement remains deferred (#125).
