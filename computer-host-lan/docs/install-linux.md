# Install on Linux

Use the instructions matching the exact package you downloaded. Use only a
trusted, version-matched release installer, not a development source archive
or ordinary CI artifact.

For ordinary PC installations, use [stable v1.0.0 and its matching guide](https://github.com/ldeora/SmartThingsEdgeDrivers/blob/computer-host-lan-v1.0.0/computer-host-lan/README.md).
For opt-in v1.1.0-beta.5 testing, use the matching prerelease on the
[GitHub Releases page](https://github.com/ldeora/SmartThingsEdgeDrivers/releases)
only after beta.5 is listed. Until then beta.4 remains the latest published
beta; beta.5 is an unpublished private candidate and is not open for general
tester enrollment. Keep local recovery access and never substitute ordinary
CI artifacts.
The separately published beta.1 Raspberry Pi pilot remains unchanged; follow
the [immutable pilot guide](raspberry-pi-pilot.md), not general PC
power-control instructions. The coordinated physical beta.4 Pi monitoring-only
upgrade and visible no-wake migration passed (#297); ordinary reboot and
optional power were not captured. Raspberry Pi remains a maintainer-coordinated
pilot, and this candidate does not authorize a beta.5 Pi upgrade.

The published rc.3 and rc.4 installers require executable `/run` for the
privileged handoff. Stable v1.0.0 and the beta.4 and beta.5 installer baselines support `noexec`
on `/run` and temporary storage; the protected staging location under
`/usr/libexec` must still be writable and executable. See
[filesystem troubleshooting](troubleshooting.md#linux-installer-filesystem-refusal).

## 1. Prepare your computer

Use a Linux x86_64 (amd64) computer with systemd, Python 3.10+ and Avahi for
automatic discovery. Keep your SmartThings hub and computer on a trusted
private network. TCP 8765 (or your configured agent port) must be reachable
from the hub, and local multicast DNS (UDP 5353) must be available. Do not
forward the agent port to the Internet. See
[Avahi and firewall troubleshooting](troubleshooting.md#firewall-and-avahi)
for distribution-specific instructions. See the [support table](../README.md#platforms-and-requirements).

Stable v1.0.0 and the beta.4 and beta.5 installer baselines support normal `noexec` mounts on
`/run` and temporary storage (e.g. `/tmp`). Keep those mount policies in
place. The privileged installer instead needs protected, writable,
executable storage under `/usr/libexec`, including for status and recovery. Managed agent paths must have real root-owned parent
directories without group or other write permission. If the installer
refuses an unsafe layout, have an administrator investigate the affected
path and local policy rather than weakening permissions or changing mount
flags to bypass the check.

## 2. Download and verify the installer

For beta.5 testing after publication and channel assignment, install the
driver from the separate [beta tester invitation](https://bestow-regional.api.smartthings.com/invite/KajaobWDLW23)
first, verify the exact installed driver version and existing device operation
(if upgrading), and only then upgrade the agent. For a fresh installation,
install the beta driver before the agent. The beta.5 Linux installer prints
the release-matched beta invitation at completion; the beta.4 installer
historically retains its embedded stable invitation.
If you accidentally return the hub to stable 0.4.9, reinstall Computer Host LAN
from the beta channel, verify the installed beta.5 driver and check existing
device monitoring. Do not delete devices or downgrade the agent.
For beta.5 testing, download the exact
`computer-host-lan-v1.1.0-beta.5-linux-x64-unsigned-installer` and
`SHA256SUMS.txt` from the matching prerelease on the
[GitHub Releases page](https://github.com/ldeora/SmartThingsEdgeDrivers/releases).
Do not substitute ordinary CI artifacts or an older installer.
Place the qualified x64 files into a private download directory. From that directory run:

```sh
sha256sum --check --ignore-missing SHA256SUMS.txt
```

Continue only if the exact installer filename reports **OK** and the command
succeeds. Checksums detect changed or corrupted downloads but do not prove
who published the file. The installer is unsigned; use a release you trust.
Rename the verified installer locally to `computer-host-linux-installer`
for the commands below.

## 3. Run Setup

As your ordinary user (do not prefix the executable with sudo), after verifying the download. Use mode 700 rather than only adding execute permission: group- or other-writable installer files are deliberately refused before administrator authorization. If your download is on a USB stick or network share that cannot enforce Unix file modes, copy it into a private directory on an executable local Linux filesystem (for example under your home directory) and verify its checksum there before setting mode 700.

```sh
chmod 700 ./computer-host-linux-installer
./computer-host-linux-installer
```

The full-screen terminal interface keeps setup, review and literal consent together; the actual administrator prompt appears on the ordinary terminal. On completion, review the structured result before exiting. A clean host opens setup directly. On an existing installation choose
**1 — Upgrade**; for retained data choose **1 — Install / reinstall**. Fresh setup offers hub discovery, manual IPv4 entry or choosing later. An existing installation skips hub selection: no hub IP is needed for an upgrade or repair. The installer does not store a hub address or change the existing SmartThings association. Leave remote power at its default for
initial monitoring; an existing power preference is retained unless changed.
Review the plan and type **INSTALL** (or **REUSE** for eligible retained rc.2 state) only if you agree to the changes. The
wizard then requests administrator authorization. You can cancel before
consent. The installer does not change firewall rules, start Avahi or pair
a SmartThings device. On a new installation with a suggested wired adapter and positive
non-Pi hardware classification, Configure Wake-on-LAN is selected by
default. Raspberry Pi classification suppresses new WOL configuration;
existing settings remain unchanged and the installer reports WOL as
unsupported. Existing installations default to Keep. Hardware support
is checked after authorization; if the adapter does not support magic
packets or the check is unavailable (for example ethtool is missing),
the agent installs without configuring WOL and shows a warning. If the optional network policy cannot be reviewed on a fresh setup,
the review offers installation with WOL left unchanged. Install ethtool
if missing and run setup again to enable WOL.

For plain-text prompts, run `./computer-host-linux-installer -accessible`.
For a real read-only plan, use `./computer-host-linux-installer -live -preview`.
For an inert simulated wizard, use `-demo` (or `-demo -accessible` for
plain-text prompts). Use `-preview` alone for a simulated plan. These modes
perform no real inspection, discovery, installation, WOL configuration or
runtime verification. The real read-only plan and simulated modes never
elevate; the accessible installation wizard still requires explicit
consent and administrator authorization.

## 4. Connect to SmartThings

Follow [SmartThings setup](smartthings.md#add-a-computer), then check CPU, memory, disk, uptime and Host Status. Use the installer's completion instructions to retrieve the private key if power is enabled. Never publish the key. If discovery fails, follow [troubleshooting](troubleshooting.md).

## Maintenance menu

Run `./computer-host-linux-installer` again as your normal user. The menu
uses fixed keys. In the full-screen menu, use Up/Down or a number to highlight a task, then Enter to select it. Esc or Q exits the menu without changes. Unavailable tasks may be shown disabled; read the reason before proceeding.
In accessible mode, type the number and press Enter; 0 or Enter alone exits.

| Key | Action |
| --- | --- |
| 1 | Upgrade / install bundled version, or install / reinstall if absent |
| 2 | Configure power or WOL through setup, or separately check/remove installer-owned WOL |
| 3 | Repair using the bundled version (existing agent) |
| 4 | Restore an earlier eligible backup |
| 5 | Recover an interrupted operation |
| 6 | Inspect installation status, read-only |
| 7 | Uninstall agent (existing agent); keep private state and backups |
| 0 | Highlight Exit; press Enter to leave without changes |

Selecting a task is not authorization. Follow its separate confirmation.
Inspect does not verify the protected journal; use `./computer-host-linux-installer cli status` for that.
All existing flags remain available. See [all maintenance journeys](upgrade.md).

## What's installed and what stays on uninstall

The downloaded installer itself is not a resident service; the installer also provisions protected recovery components.
The agent uses the selected system Python (no additional PyPI runtime
packages). The following are the managed locations; optional files may
not be present on every computer.

| Location or component | Purpose | Normal uninstall |
| --- | --- | --- |
| `/opt/linux-host-agent/linux_host_agent.py`, `power_helper.py` | Agent and restricted power helper | Managed files removed |
| `/etc/systemd/system/linux-host-agent.service`, `linux-host-agent-power.service`, `linux-host-agent-power.socket` | Agent and opt-in helper units | Managed units removed |
| `/etc/systemd/system/linux-host-agent.service.d/enable-power.conf`, `90-wol-interface.conf` | Optional power and interface settings | Managed drop-ins removed |
| `/etc/avahi/services/linux-host-agent.service` | Discovery advertisement, if supported | Managed file removed |
| `linuxhost` service account | Restricted agent identity | Retained |
| `/var/lib/linux-host-agent` | Private persistent host identity and key | Retained |
| `/var/lib/linux-host-agent-installer/protocol` | Installer ownership/protocol marker | Retained |
| `/var/backups/linux-host-agent` | Private snapshots and recovery material | Retained |
| `/usr/libexec/computer-host-lan`, `/var/lib/computer-host-installer` | Trusted recovery helper, transaction and payload staging material | Retained as required for safe recovery |
| `/usr/libexec/computer-host-lan-handoff` (v1.0.0 and later) | Root-private executable handoff directory (0700), separate from recovery data | Directory retained, normally empty; interrupted copies may remain on disk |
| NetworkManager profile or per-MAC systemd .link rule | Persistent wired WOL, if configured | Retained unless separately authorized for removal |

The installer does not install firewall software, change firewall rules or start
Avahi. It does not pair devices. Administrator network policy not owned by
the installer is not removed.

## Enable power or Wake-on-LAN later

Choose **2 — Configure → 1 — Change power or WOL settings**, review
Enable/Disable/Keep and the interface choice, and explicitly consent with
INSTALL. This uses the bundled agent version, not a configuration-only
edit. Remote power is separate from Wake-on-LAN. When enabled on the host,
also configure the matching key and opt-in in [SmartThings](smartthings.md#optional-power-control).
A fresh installation suggests persistent wired WOL; upgrades keep the
existing settings. To change WOL, choose Configure in the WOL step.
To check or remove an installer-owned WOL configuration, choose the
separate Configure maintenance operation; removal requires REMOVE.
See [Wake-on-LAN troubleshooting](troubleshooting.md#sleep-or-wake-on-lan-not-working).

## Remove or reinstall

Choose **7 — Uninstall** and review the plan; type UNINSTALL only if you
intend to remove the agent. Normal removal keeps the identity, key and
backups for reinstall. For upgrade, repair, historical restore, interrupted
recovery and intentional fresh identity, see [maintenance](upgrade.md).
There is no supported automatic Linux purge of all recovery components.
Do not manually delete protected journals, transaction staging files, helpers
or backups to bypass refusal. In rc.5, interrupted handoff copies may survive
uninstall and reboot; they are not reused or automatically reclaimed. See
[administrator inspection of abandoned handoffs](troubleshooting.md#abandoned-linux-installer-handoffs)
for the separate, limited cleanup procedure. Seek support if you require
complete removal beyond the supported uninstall and private-state retirement procedure.

## Noninteractive CLI

Use the verified, version-matched installer, as an ordinary user. The CLI
requires an already-authorized noninteractive sudo/doas/run0 context;
it does not prompt for passwords or fall back to another provider after
failure. For interactive authorization including terminal su, use the wizard.

```sh
./computer-host-linux-installer cli --help
./computer-host-linux-installer cli plan --action upgrade --power preserve
./computer-host-linux-installer cli upgrade --confirm UPGRADE --power preserve
./computer-host-linux-installer cli status
```

Choose the action matching the detected installation. Plan is read-only,
not authorization. Install/upgrade/repair use INSTALL/UPGRADE/REPAIR
respectively (REUSE for validated retained legacy v2 state); recovery,
uninstall and historical restore require RECOVER, UNINSTALL and RESTORE.
The default power choice is preserve. Use --power enable or disable
explicitly. A bare --wol-interface pins the agent's interface only.
For persistent WOL, review `cli plan --action upgrade --wol configure --wol-interface IFNAME`,
then use the corresponding upgrade action with --wol configure,
--wol-interface and the reviewed --wol-plan-digest. Substitute actual
values from the plan; do not guess a digest or use an unrelated interface.
Keep/leave do not write network policy. Use separate wol-check/wol-remove
for inspection and explicit REMOVE of installer-owned WOL.
See [maintenance](upgrade.md) for backup and reuse choices.

The CLI reports one redacted JSON result (except help). Exit 0 means
completed, 1 failure or unknown outcome, 2 invalid invocation, 3
outstanding transaction or cleanup. Status may initialize coordination
locks and (rc.5) the private executable handoff directory but does not install. A plan's privileged state is unknown;
it does not establish hub reachability or runtime health. Do not recover
an active transaction simply because status returns 3. Lost or uncertain
results require status inspection before deciding on recovery, not
blindly retrying a modifying operation.


### Static host address using a custom DNS name (v1.1)

Agents with Host validation (#41) accept IP literals, localhost, the
configured Linux hostname (including a full name if the hostname itself
is set to that name), its short form and short-name.local. There is no
DNS lookup to expand the hostname at startup. For any other full DNS
name or alias, including a router-provided DNS suffix, configure an
explicit alias or use the IP address. Restart the agent after renaming
the computer or changing its configured aliases.
If your SmartThings Static host address uses another DNS name,
use the IP address instead or explicitly authorize that exact trusted
name on the computer before upgrading. For a managed Linux service,
create a separate administrator-owned drop-in using
`systemctl edit --drop-in=91-host-aliases.conf linux-host-agent.service`
(or create the file directly under
`/etc/systemd/system/linux-host-agent.service.d/`):

```ini
[Service]
Environment="LINUX_HOST_ALLOWED_HOST_ALIASES=media.lan,backup-pc.lan"
```

Reload systemd configuration and restart the agent. Do not change
the installer-managed power or WOL drop-ins. The separate alias file
is not part of the managed configuration; retain a copy if uninstalling
or restoring. Specify only DNS names you control; no wildcards, URLs,
ports or more than 16 comma-separated names. Invalid alias configuration
prevents startup rather than allowing all names. The firewall and power
authentication requirements remain unchanged.
