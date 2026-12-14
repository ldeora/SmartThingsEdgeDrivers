# Computer Host LAN — release history

## v1.1.0 — stable

- Stable promotion of v1.1.0-rc.1: integration 1.1.0, Linux agent and Edge driver 0.5.0, Windows agent 0.3.0; protocol v2 unchanged. No functional runtime changes from RC1.
- Hardware-aware Linux profiles and power controls, manual agent update notifications, improved installation and maintenance, and stricter host-address validation.
- Raspberry Pi OS Lite 64-bit support remains a coordinated ARM64 pilot, with monitoring and supported restart/shutdown; no Wake-on-LAN or suspend.
- Installers route to the stable channel. Updates remain manual; the frozen inventory is empty until a separately verified advertising package is staged from the published release. See the [v1.1.0 release notes](https://github.com/ldeora/SmartThingsEdgeDrivers/blob/computer-host-lan-v1.1.0/computer-host-lan/docs/release-notes/v1.1.0.md).

## v1.1.0-rc.1 — release candidate

- Align integration 1.1.0-rc.1, Linux agent and Edge driver 0.5.0-rc.1, Windows agent 0.3.0-rc.1 and the exact migration version pin. Protocol v2 remains unchanged.
- RC manual update notifications are supported for eligible older prerelease agents through a separately verified, complete advertising package after publication; the frozen source contains an empty inventory.
- Add native published beta.4/beta.5 upgrade qualification for Linux AMD64, Linux ARM64 and Windows AMD64; retain existing historical coverage.
- Refine user documentation, installation guidance and authentic beta.5 Windows Setup illustrations. See the [RC1 release notes](https://github.com/ldeora/SmartThingsEdgeDrivers/blob/computer-host-lan-v1.1.0-rc.1/computer-host-lan/docs/release-notes/v1.1.0-rc.1.md).

## v1.1.0-beta.5 — published opt-in beta (2026-12-09 UTC)

[Published prerelease](https://github.com/ldeora/SmartThingsEdgeDrivers/releases/tag/computer-host-lan-v1.1.0-beta.5). Use the matching beta driver and published assets, not ordinary CI artifacts.

- Linux installer permission diagnostics and existing-install hub-selection
  bypass are implemented in #298. The original pre-privilege validation is
  retained; verified downloads require `chmod 700`, and upgrades/repairs no
  longer prompt for hub discovery or IP entry.
- #301 derives Linux, Windows Setup, installed HTML and Windows fallback
  invitations from the explicit `installer_channel` in release.json. Beta.5
  selects the separate beta invitation; no runtime lookup or channel
  reassignment occurs.
- Versions: integration 1.1.0-beta.5; Linux agent and Edge driver
  0.5.0-beta.5; Windows agent 0.3.0-beta.5. Protocol v2 is unchanged, the
  migration gate is pinned to the exact beta.5 driver, power remains opt-in,
  and the update inventory remains empty.
- Private beta.5 hydra upgrade and existing no-wake stand-in acceptance passed
  on 2026-12-09; native Windows GUI clipboard coverage passed.
  A first-time Windows tester completed fresh Setup, discovery, monitoring
  and optional power successfully. The physical beta.4 Pi pilot completed
  monitoring, Restart and Shutdown; a beta.5 update was not requested or installed.
  The separately verified beta.5 advertising package is assigned to Beta Testers.
  See the [acceptance record](https://github.com/ldeora/SmartThingsEdgeDrivers/blob/297fa943860c156ccec8f271c104fcb8659473de/computer-host-lan/docs/design/v1.1-beta5-advertising-acceptance.md).

## v1.1.0-beta.4 — opt-in beta published 2026-12-08 UTC

[Published prerelease](https://github.com/ldeora/SmartThingsEdgeDrivers/releases/tag/computer-host-lan-v1.1.0-beta.4) · [Publication record](https://github.com/ldeora/SmartThingsEdgeDrivers/blob/v1.1/development/computer-host-lan/docs/design/v1.1-beta4-publication-checklist.md)

- Manual Refresh and cached-negative HTTP power commands obtain one
  verified metadata read when needed; recheck authorization before the
  single power POST. No automatic POST retry or added periodic reads (#193).
- Linux and Windows agents validate HTTP Host authorities before processing
  requests; the Edge driver explains HTTP 421. Explicit custom hostname
  aliases are supported (#41).
- Linux and Edge are 0.5.0-beta.4; Windows agent is 0.3.0-beta.4.
  The Linux no-wake profile is selected only by verified explicit WOL and
  suspend denial. The exact migration gate is pinned to the beta.4 driver
  without resetting existing journals; Windows migration remains held.
- The beta.4 private candidate was upgraded and physically accepted on
  hydra for identity/preferences continuity, #193 B1/B2 and the
  maintainer-accepted #41 positive-path/recovery checks. The unauthorized
  mDNS name was not resolved by the hub; no live HTTP 421 was observed.
  See [PR #290](https://github.com/ldeora/SmartThingsEdgeDrivers/pull/290)
  and the [acceptance record](https://github.com/ldeora/SmartThingsEdgeDrivers/blob/e1a2d74f6f514f63dfa8c946429e388aeed05d49/computer-host-lan/docs/design/v1.1-beta4-hydra-physical-acceptance.md).
- The update inventory remains empty; no real update offer or automatic
  agent installation is enabled. The separate beta channel and invitation
  have passed the maintainer's smoke test. All 13 public assets were
  verified; the post-publication channel readback matched the approved packages. The public stable channel remains 0.4.9.
  The immutable beta.1 Pi pilot is unchanged. The coordinated physical
  beta.4 Raspberry Pi 4 Model B Rev 1.5 monitoring-only upgrade and visible
  no-wake migration passed (#297); direct cloud profile/journal evidence,
  ordinary reboot and optional power were not captured. Exact physical
  Windows regression remains open. Windows suspend behavior is unchanged;
  Modern Standby enforcement and German Setup are deferred (#287).

## v1.1.0-beta.2 / beta.3 — historical private qualification

- Edge power commands now require an exact advertised action from verified
  agent metadata. Missing or malformed `power_actions` grants no HTTP
  power actions. Existing rc.5 cached advertisements remain usable; the
  first successful health poll refreshes metadata. Verified offline
  Wake-on-LAN remains independent of HTTP endpoint confirmation.
- Distinct beta.2 host versions for private qualification; preserve the immutable beta.1 Pi pilot. Published stable Linux/Windows upgrades are covered by checksum-pinned CI lanes.
- Beta.3 enables the exact-version Linux migration gate for private real-hub qualification; host agent code and versions remain beta.2. Update advertising remains inactive. Distinguish disabled, ineligible and source-profile deferral diagnostics.

## v1.1.0-beta.1 — Raspberry Pi-only pilot published 2026-12-03 UTC

- Native Linux ARM64 installer builds, architecture-specific notices and build metadata, and exact assembled lifecycle/noexec and fresh monitoring-only qualification. AMD64/Windows release coverage remains in place.
- Stage A: Raspberry Pi OS Lite 64-bit monitoring-only, explicit WOL Keep, public rc.5 Edge driver at pilot publication (now stable 0.4.9); physical qualification remains separate. See [pilot guide](docs/raspberry-pi-pilot.md) and the matching v1.1.0-beta.1 candidate notes included in the documentation and Windows archives.
- Version identifiers only in the original pilot agent/driver/Windows runtime. The published prerelease contains only the ARM64 pilot ZIP; no beta Edge assignment or general PC release. Preserve existing pilot installations for migration.

## v1.0.0 — published 2026-12-06 UTC

[Published release notes](https://github.com/ldeora/SmartThingsEdgeDrivers/releases/tag/computer-host-lan-v1.0.0) · [Qualification record](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/217)

- Stable version-only promotion of the rc.5 implementation: integration 1.0.0, Linux agent and Edge driver 0.4.9, Windows agent 0.2.10; protocol v2 is unchanged.
- Includes the rc.5 Linux installer protected executable handoff, noexec temporary-storage support and managed-parent safety checks. No functional Windows agent or Edge driver changes were introduced after rc.4; their rc.5 changes were version identifiers only.
- Qualification: the public rc.5 soak was ended early by explicit maintainer decision on 2026-12-06. Positive Windows field reports were accepted in place of dedicated physical Windows acceptance; physical Debian/Ubuntu noexec coverage was waived. Exact evidence and residual limitations are recorded in [issue #217](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/217).
- Publication: exact-main CI, both rc.5-to-stable upgrade lanes, reproducibility, all nine release assets and the private V4 smoke were accepted. GitHub Latest and public Edge assignment are complete; see the [publication record](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/217#issuecomment-7458467387).

## v1.0.0-rc.5 — published 2026-12-03 UTC

[Published release notes](https://github.com/ldeora/SmartThingsEdgeDrivers/releases/tag/computer-host-lan-v1.0.0-rc.5) · [Qualification record](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/229)

- Linux installer: protected executable handoff uses a dedicated root-private directory under /usr/libexec; bundled read-only inspection and planning support noexec temporary storage. Keep /run and temporary mount protections in place (#229).
- Linux installer: consistent managed parent-directory validation before helper promotion and managed mutation, including historical restore and applied rollback; precise refusal without automatic permission changes (#227).
- Linux installer: distinguish definite pre-bootstrap staging failure from uncertain outcomes; retain interrupted executable copies privately without reuse or automatic reclamation. Protocol v2, agent behavior, SmartThings capabilities and Windows installer behavior remain unchanged apart from version identifiers.

- Qualification: exact versioned native CI and physical Gentoo lifecycle passed; remaining physical Debian/Ubuntu and Windows coverage is explicitly documented and accepted for this prerelease. Public Edge assignment and renewed seven-day soak began 2026-12-03 UTC; see the [release qualification record](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/217).

## v1.0.0-rc.4 — published 2026-12-02 UTC

[Published release notes](https://github.com/ldeora/SmartThingsEdgeDrivers/releases/tag/computer-host-lan-v1.0.0-rc.4) · [Qualification record](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/217)


- Linux: migrate recognized legacy power drop-ins to one authoritative service command and an explicit environment-based opt-in; preserve the selected interpreter, bind address, port and power preference. Refuse ambiguous administrator overrides before mutation (#218).
- Windows: validate retained state, canonical unicast IPv4 and explicit ports before mutation; preserve valid custom scope/port. Improve ZIP upgrade rollback and fresh failure cleanup, reporting incomplete recovery rather than claiming success (#219–#220).
- Linux installer: clarify real CLI, read-only inspection and inert demo
  wording. Research modules and fixtures remain in the Git repository,
  separately tested and excluded from release archives. No change to
  installation or recovery commands.

- Protocol v2: use authoritative agent response and Windows DNS-SD
  constants; retain the existing wire format. Momentary Wake refreshes a
  recently reachable host instead of reporting Starting; advertised power
  actions require exact tokens. Uncertain POST outcomes are not retried.

- Linux and Windows: CPU utilization now uses a request-independent
  rolling ten-second window, with a two-second collection cadence and
  unavailable values during warm-up, sampling interruptions or stale
  readings. Linux no longer double-counts guest CPU time. Existing CPU
  automation thresholds may need review; protocol and units unchanged.

- Windows: intentional compatibility change — Setup and the ZIP installer
  now reject retained state owned by individual administrators rather than
  automatically accepting and canonicalizing it. Some older or manually
  modified installations may require a deliberate, verified ownership
  correction before upgrading. Preserve identity and credentials; see
  [Windows state troubleshooting](docs/troubleshooting.md#windows-state-or-configuration-refusal).
  This does not broaden the agent's trust policy.

## v1.0.0-rc.3 — published 2026-11-27 UTC

[Published release notes](https://github.com/ldeora/SmartThingsEdgeDrivers/releases/tag/computer-host-lan-v1.0.0-rc.3) · [Qualification record](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/119)

- Linux: standalone protected x64 installer, full-screen and accessible
  wizard, CLI, explicit retained-state reuse, local historical restore,
  journaled recovery/uninstall and persistent wired WOL with owned removal.
- Windows: preserve validated power preference and firewall scope on upgrade,
  improved private-state checks, DNS-SD retries, service description and Setup UX.
- Edge: faster command acknowledgements without optimistic completion,
  conservative shutdown grace, persistent inferred Stopped/Suspended,
  bounded HTTP deadlines, safer endpoint selection and per-source limits.
- SmartThings: Host Status tile with switch action and retained capabilities
  and routines. Account-level presentation updates remain separate.
- Linux reproducible builds, exact build metadata and third-party notices;
  unsigned distribution. Protocol v2 unchanged.

Known limitations and exact published package names are in the release notes.
Use the published versioned assets; documentation improvements on main
do not modify those assets.

## v1.0.0-rc.2 — 2026-11-21

HTTP timeout enforcement and Linux header deadline; Windows protected
ProgramData ACL/ownership and graceful power acceptance; failed discovery
and Wake handling; Private-network warnings and recovery improvements.
[Tagged documentation](https://github.com/ldeora/SmartThingsEdgeDrivers/tree/computer-host-lan-v1.0.0-rc.2/computer-host-lan).

## v1.0.0-rc.1 — 2026-11-20

Release candidate installation/upgrade readiness and cross-platform
packaging. Later security fixes are not in rc.1: see
[v1.0.0-rc.1 security notice](SECURITY.md#known-issues-in-the-published-v100-rc1).
[Tagged documentation](https://github.com/ldeora/SmartThingsEdgeDrivers/tree/computer-host-lan-v1.0.0-rc.1/computer-host-lan).

## v0.5.x betas

- v0.5.6: upgrade recovery, discovery, credentials and power-state hardening.
- v0.5.5: Windows GUI and service stabilization, preserved settings,
  firewall scope maintenance and upgrade recovery.
- v0.5.4: native graphical Windows installer.
- v0.5.3: four RAM/filesystem readings (percentage, total, used, available).
- v0.5.2: root/system filesystem capacity.
- v0.5.1: first public cross-platform beta with Windows service and
  authenticated optional power, Linux agent and SmartThings Edge driver.

## Earlier releases

Protocol v2 replaced the Linux-only v1 contract; these identities are
separate. Full historical change log and documents are retained in
[the pre-cleanup Git snapshot](https://github.com/ldeora/SmartThingsEdgeDrivers/blob/ae6a53d870df67a1e3756a06ed9857731d8ba8a5/computer-host-lan/CHANGELOG.md),
[release tags](https://github.com/ldeora/SmartThingsEdgeDrivers/releases)
and [the earlier Linux-only history](https://github.com/ldeora/SmartThingsEdgeDrivers/blob/ae6a53d870df67a1e3756a06ed9857731d8ba8a5/computer-host-lan/docs/history/v0.3.1-beta.1/CHANGELOG.md).
