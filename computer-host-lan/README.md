# Computer Host LAN — SmartThings for Linux and Windows

Bring your computers into SmartThings alongside your other smart home devices. Computer Host LAN is free and open source. It consists of a SmartThings Edge driver and a lightweight background service on each computer. The hub and computer communicate directly over your trusted local network. No additional automation server, MQTT broker, Home Assistant installation or third-party cloud account is required; SmartThings itself uses its platform services.

## What you can do

- Monitor CPU utilization, RAM and disk usage, available capacity, uptime and operating status.
- On Linux, also view system load and CPU temperature when suitable sensors are available.
- Use computer status and measurements in SmartThings routines.
- Optionally shut down, restart, suspend or wake your computer, where the hardware and operating system support the requested action.
- With v1.1, see the installed agent version and notifications for eligible published updates. Agent installation and updates are always manual.

Monitoring is the default. Remote shutdown, restart and sleep require explicit opt-in on the computer, enabling those commands in its SmartThings device settings, and entering the matching private key. Wake-on-LAN is separate: it uses the computer's supported network hardware and configuration, not the agent's power control key. Wake and sleep support depend on hardware, firmware, network configuration and power state.

## Get started

**Current published release: v1.1.0.** These guides describe stable Computer Host LAN v1.1.0 for Windows x64 and Linux x86-64. Download the matching release from the [v1.1.0 release](https://github.com/ldeora/SmartThingsEdgeDrivers/releases/tag/computer-host-lan-v1.1.0) or use [Latest stable release](https://github.com/ldeora/SmartThingsEdgeDrivers/releases/latest). GitHub publication and SmartThings driver assignment are separate: proceed only when both the v1.1.0 assets and driver 0.5.0 are available. For earlier releases use their version-matched documentation.

1. Enroll your SmartThings hub using the [stable invitation](https://bestow-regional.api.smartthings.com/invite/1J2Qy7ZkxL20) and install **Computer Host LAN** under Available Drivers. Verify driver 0.5.0 before installing or upgrading the agent.
2. Download the matching release package and verify its SHA-256 checksum. The packages are unsigned; use only trusted release assets.
3. Follow the [Windows installation](docs/install-windows.md) or [Linux installation](docs/install-linux.md) guide.
4. For a new computer, choose **Add device → Scan nearby** in SmartThings. For an existing installation, refresh the existing device instead. Check status and monitoring first, then configure optional power management if desired.

**Upgrading?** Install and verify the matching driver first, then run the new agent installer over the existing installation. Keep your existing device, identity, key, settings and routines. Refresh instead of pairing again; do not uninstall first. See [upgrade and maintenance](docs/upgrade.md).

Use only the matching published installer, not ordinary CI artifacts. Raspberry Pi OS Lite ARM64 remains a maintainer-coordinated pilot; contact the maintainer for version-matched installation and upgrade instructions.

## Platforms and requirements

A SmartThings hub supporting Edge and a trusted private LAN are required. Agent HTTP defaults to TCP 8765; discovery uses UDP 5353/mDNS. Do not forward the agent port to the Internet.

| Platform | Requirements and support |
| --- | --- |
| Windows x64 | Windows 11; self-contained agent runtime. Graphical Setup is recommended; a PowerShell ZIP is available as a fallback. |
| Linux x86-64 | systemd, Python 3.10+ and Avahi for discovery. Standalone terminal installer. Protected writable, executable storage under `/usr/libexec` is required; ordinary noexec mount protections on `/run` and temporary storage can remain in place. |
| Raspberry Pi OS Lite 64-bit | ARM64 pilot only, coordinated directly with the maintainer. Monitoring and optional restart/shutdown have been tested on a Raspberry Pi 4; Wake-on-LAN and suspend are not supported. The [historical beta.1 pilot guide](docs/raspberry-pi-pilot.md) documents the original pilot; contact the maintainer for current upgrade instructions. |
| Windows ARM64 | Not a supported installer target; cross-build only. |

Linux persistent Wake-on-LAN configuration supports wired Ethernet only; Windows adapter and firmware settings are configured manually.

## Documentation

| Guide | What it covers |
| --- | --- |
| [Install on Windows](docs/install-windows.md) | Graphical Setup, PowerShell fallback and uninstall |
| [Install on Linux](docs/install-linux.md) | Terminal installer, configuration and maintenance |
| [SmartThings setup and usage](docs/smartthings.md) | Discovery, device controls, metrics, settings, routines and version information |
| [Upgrade and maintenance](docs/upgrade.md) | Upgrades, repairs, recovery and reinstall |
| [Troubleshooting](docs/troubleshooting.md) | Network, power, metrics, diagnostics and support |
| [Security and privacy](SECURITY.md) | Local network trust, private credentials and security reporting |
| [Release notes](docs/release-notes/v1.1.0.md) · [Release history](CHANGELOG.md) | Changes, limitations and release history |
| [Volunteer testing](docs/testing.md) | Optional checklist for reporting feedback |

For questions and feedback, use the [SmartThings Community discussion](https://community.smartthings.com/t/st-edge-computer-host-lan-bring-windows-and-linux-computers-into-smartthings-public-beta/312605) or [GitHub issues](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/new/choose). Keep control keys and private installation information out of public reports.

## Technical information

Versions in this source tree: integration 1.1.0; Linux agent and Edge driver 0.5.0; Windows agent 0.3.0; protocol v2. The source ZIP is not an installer. Do not mix protocol-v1 Linux Host LAN agents/drivers with Computer Host LAN.

[Protocol v2](docs/reference/protocol.md) · [Architecture](docs/reference/architecture.md) · [Developer guide](docs/development.md) · [Linux installer engineering](docs/reference/linux-installer.md) · [v1.1 qualification tracker](https://github.com/ldeora/SmartThingsEdgeDrivers/blob/297fa943860c156ccec8f271c104fcb8659473de/computer-host-lan/docs/design/v1.1-tracker.md) · [Third-party notices](docs/THIRD-PARTY-NOTICES.md) · [Apache-2.0 licence](LICENSE).
