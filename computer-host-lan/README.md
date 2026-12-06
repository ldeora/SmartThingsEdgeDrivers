# Computer Host LAN — SmartThings for Linux and Windows

Monitor and optionally control your computer through SmartThings using a
local Edge driver and lightweight host agent. No additional broker, cloud
account or Home Assistant installation is required; SmartThings itself
uses its platform services.

**Stable promotion candidate: [v1.0.0](https://github.com/ldeora/SmartThingsEdgeDrivers/releases/tag/computer-host-lan-v1.0.0).**
This is a version-only promotion of the published rc.5 implementation.
GitHub release publication and SmartThings driver assignment remain
separate, explicit release steps. The latest published packages remain
rc.5 until those steps are completed. See the [release history](CHANGELOG.md).

## Get started

| Guide | What it covers |
| --- | --- |
| [Install on Windows](docs/install-windows.md) | Graphical Setup, PowerShell fallback, installed components and uninstall |
| [Install on Linux](docs/install-linux.md) | Standalone terminal installer, configuration and maintenance |
| [SmartThings setup](docs/smartthings.md) | [Driver invitation](https://bestow-regional.api.smartthings.com/invite/1J2Qy7ZkxL20), device tile, metrics, power, preferences and routines |
| [Upgrade and maintenance](docs/upgrade.md) | Upgrade, repair, restore, recovery, reinstall and fresh start |
| [Troubleshooting](docs/troubleshooting.md) | Network, power, metrics, diagnostics and support |
| [Volunteer testing](docs/testing.md) | Practical acceptance checklist |
| [Security and privacy](SECURITY.md) | Trust model, credentials, limitations, security reporting |
| [Release notes](docs/release-notes/v1.0.0.md) | Current changes and limitations |

**Upgrading?** Run the new installer over the existing installation. Keep
identity, key, settings, routines and the same SmartThings device; refresh
rather than re-pair. Do not uninstall first. Power control is opt-in.

## Platforms and requirements

A trusted private LAN and SmartThings hub running Edge are required.
Agent HTTP defaults to TCP 8765; discovery uses UDP 5353/mDNS. Do not forward
the port to the Internet. See [security](SECURITY.md).

| Platform | Requirements and qualification |
| --- | --- |
| Linux | x86-64, systemd, Python 3.10+, Avahi for discovery. The v1.0.0 installer (the same implementation as rc.5) passed physical Gentoo upgrade, monitoring, power, five suspend/wake cycles, repair, historical restore and retained-state reinstall with a real hub. Native Ubuntu CI verifies non-executable /run and temporary storage and historical rc.3/rc.4 upgrade and restore; protected /usr/libexec staging must be writable and executable. Physical Gentoo used executable /run and /tmp; physical Debian/Ubuntu noexec coverage remains unperformed and is waived for this release. |
| Windows | Windows 11 x64 target; self-contained .NET runtime. Automated Windows Server CI includes installer, service, protocol and published rc.3 and rc.4 upgrade/rollback checks. Dedicated physical Windows acceptance remains unperformed. Positive Windows field reports and rc.4-to-rc.5 version-only code continuity are accepted as substitute release evidence; see the qualification record. |
| Windows ARM64 | Cross-build only, no qualified ARM64 graphical installer. |

WOL depends on Ethernet adapter, firmware, network and OS power state;
Linux automated persistent WOL supports wired Ethernet only. Neither CI nor
publication establishes every computer's power-state compatibility.

## Release and source

Integration 1.0.0; Linux agent/Edge 0.4.9; Windows agent 0.2.10;
protocol v2. See [release history](CHANGELOG.md) and the [release qualification record](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/217) and [historical stable gates](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/119).
The packages are unsigned: verify SHA-256 against the trusted versioned
release; checksums do not authenticate the publisher. The source ZIP is
source only, not a Linux installer. Do not mix protocol-v1 Linux Host LAN
agents/drivers with Computer Host LAN.

[Protocol v2](docs/reference/protocol.md) · [Architecture](docs/reference/architecture.md) · [Developer guide](docs/development.md) · [Linux installer engineering](docs/reference/linux-installer.md) ·
[Source and component documentation](https://github.com/ldeora/SmartThingsEdgeDrivers/tree/main/computer-host-lan) ·
[Third-party notices](docs/THIRD-PARTY-NOTICES.md) · [Apache-2.0 licence](LICENSE).
