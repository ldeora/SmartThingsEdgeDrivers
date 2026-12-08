# Computer Host LAN — SmartThings for Linux and Windows

Monitor and optionally control your computer through SmartThings using a
local Edge driver and lightweight host agent. No additional broker, cloud
account or Home Assistant installation is required; SmartThings itself
uses its platform services.

**Stable: v1.0.0. Latest published opt-in beta: v1.1.0-beta.4.** A v1.1.0-beta.5
candidate is being prepared; it is unpublished and not open for general tester
enrollment. For everyday PC use, choose [stable v1.0.0 release and matching
guide](https://github.com/ldeora/SmartThingsEdgeDrivers/blob/computer-host-lan-v1.0.0/computer-host-lan/README.md).
For beta information, use the [GitHub Releases page](https://github.com/ldeora/SmartThingsEdgeDrivers/releases);
do not enroll or install beta.5 until its matching prerelease is listed.
Windows 11 x64 and Linux x86-64 remain the PC targets. Exact physical Windows
beta regression is open. Raspberry Pi OS Lite ARM64 remains a separate,
maintainer-coordinated pilot.

**Join the beta driver first:** accept the [beta tester invitation](https://bestow-regional.api.smartthings.com/invite/KajaobWDLW23),
enroll the intended hub, install Computer Host LAN from **Available Drivers**
and verify the exact beta driver version and existing device operation before
upgrading the agent. On a fresh installation, install the beta driver first,
then the agent, then scan nearby. The published beta.4 installers retain the
embedded stable invitation; beta.5 candidate sources generate the beta
invitation from release metadata across Linux, Windows Setup, installed HTML
and fallback instructions. See the [channel instructions](docs/smartthings.md#driver-channels-and-qualification-builds).
Do not use the stable channel for beta testing or substitute CI artifacts.
The beta.1 Raspberry Pi pilot guide remains immutable. One coordinated
physical beta.4 upgrade on a Pi 4 passed monitoring-only operation and visible
no-wake migration (#297); this does not authorize beta.5 Pi upgrades, remote
power tests or general ARM64 deployment. Existing Pi installations remain
maintainer-coordinated; follow the [pilot guide](docs/raspberry-pi-pilot.md)
and await explicit instructions. The stable channel remains Edge 0.4.9. GitHub
release publication and SmartThings driver assignment are separate actions.

## Get started

| Guide | What it covers |
| --- | --- |
| [Install on Windows](docs/install-windows.md) | Graphical Setup, PowerShell fallback, installed components and uninstall |
| [Install on Linux](docs/install-linux.md) | Standalone terminal installer, configuration and maintenance |
| [SmartThings setup](docs/smartthings.md) | [Stable invitation](https://bestow-regional.api.smartthings.com/invite/1J2Qy7ZkxL20), [beta tester invitation](https://bestow-regional.api.smartthings.com/invite/KajaobWDLW23), device tile, metrics, power, preferences and routines |
| [Upgrade and maintenance](docs/upgrade.md) | Upgrade, repair, restore, recovery, reinstall and fresh start |
| [Troubleshooting](docs/troubleshooting.md) | Network, power, metrics, diagnostics and support |
| [Volunteer testing](docs/testing.md) | Practical acceptance checklist |
| [Security and privacy](SECURITY.md) | Trust model, credentials, limitations, security reporting |
| [Release notes](docs/release-notes/v1.1.0-beta.5.md) | Current candidate scope and qualification limits |
| [Raspberry Pi pilot](docs/raspberry-pi-pilot.md) | Controlled 64-bit ARM monitoring-only test |

**Upgrading?** For beta testing, complete the driver-first check above. Run the new installer over the existing installation. Keep
identity, key, settings, routines and the same SmartThings device; refresh
rather than re-pair. Do not uninstall first. Power control is opt-in.

## Platforms and requirements

A trusted private LAN and SmartThings hub running Edge are required.
Agent HTTP defaults to TCP 8765; discovery uses UDP 5353/mDNS. Do not forward
the port to the Internet. See [security](SECURITY.md).

| Platform | Requirements and qualification |
| --- | --- |
| Linux | x86-64, systemd, Python 3.10+, Avahi for discovery. Stable v1.0.0 includes the rc.5 protected-handoff/noexec installer baseline. Gentoo physical acceptance covers the published stable baseline and its lifecycle. The exact beta.4 candidate was privately upgraded on hydra; #193 B1/B2 and the maintainer-accepted #41 host-validation checks passed. The attempted unauthorized mDNS name was not resolved by the hub, so no live HTTP 421 was observed. Physical Gentoo used executable /run and /tmp; naturally occurring noexec Debian/Ubuntu hardware coverage remains outstanding. The protected /usr/libexec staging location must be writable and executable. See the [beta.4 acceptance record](https://github.com/ldeora/SmartThingsEdgeDrivers/blob/e1a2d74f6f514f63dfa8c946429e388aeed05d49/computer-host-lan/docs/design/v1.1-beta4-hydra-physical-acceptance.md). |
| Linux ARM64 | Controlled Raspberry Pi OS Lite 64-bit pilot only. The physical beta.4 Raspberry Pi 4 Model B Rev 1.5 monitoring-only upgrade and visible no-wake migration passed (#297), with identity/control-token continuity and monitoring observed. Direct cloud profile/journal evidence, ordinary reboot and optional power were not captured. This does not establish general ARM64 support or authorize a beta.5 Pi upgrade. Keep the immutable [beta.1 pilot guide](docs/raspberry-pi-pilot.md) and await explicit maintainer coordination. |
| Windows | Windows 11 x64 target; self-contained .NET runtime. Automated Windows CI covers installer, service, protocol and published rc.3, rc.4, rc.5 and stable v1.0.0 upgrade/rollback paths. Earlier volunteer field reports are positive. Exact beta.4 physical Windows regression, including the new Host-authority validation, remains open; Windows suspend behavior is unchanged from v1.0.0. |
| Windows ARM64 | Cross-build only, no qualified ARM64 graphical installer. |

WOL depends on Ethernet adapter, firmware, network and OS power state;
Linux automated persistent WOL supports wired Ethernet only. Neither CI nor
publication establishes every computer's power-state compatibility.

## Release and source

Candidate versions: integration 1.1.0-beta.5; Linux agent and Edge driver 0.5.0-beta.5; Windows agent 0.3.0-beta.5; protocol v2. The latest published beta remains beta.4 until beta.5 is approved and published. See [release history](CHANGELOG.md) and the [release qualification record](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/217) and [historical stable gates](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/119).
The packages are unsigned. Verify SHA-256 against the versioned release
manifest for the exact download. Checksums do not authenticate the publisher. The source ZIP is
source only, not a Linux installer. Do not mix protocol-v1 Linux Host LAN
agents/drivers with Computer Host LAN.

[Protocol v2](docs/reference/protocol.md) · [Architecture](docs/reference/architecture.md) · [Developer guide](docs/development.md) · [Linux installer engineering](docs/reference/linux-installer.md) ·
[Source and component documentation](https://github.com/ldeora/SmartThingsEdgeDrivers/tree/main/computer-host-lan) ·
[Third-party notices](docs/THIRD-PARTY-NOTICES.md) · [Apache-2.0 licence](LICENSE).
