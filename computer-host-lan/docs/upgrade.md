# Upgrade and maintenance

**Upgrading? Run the new installer over your existing installation. Normal upgrades are designed to retain your device, settings, routines and key. Refresh the existing device rather than pairing again.**

Use the
[Linux installation guide](install-linux.md) or
[Windows installation guide](install-windows.md) to verify the matching package.
Do not elevate a development source archive or ordinary CI artifact.
Never delete a working device or private state to repair an upgrade.
Do not run an older installer over a newer installation. On Linux, use the
supported local Restore operation to return to an eligible previous version;
on Windows, follow the documented recovery procedure or seek support.

## Fresh installation on a new computer

Follow the [Linux installation guide](install-linux.md) or
[Windows installation guide](install-windows.md). Each computer has its own identity and
key; do not copy private state to another computer. Monitoring is the default.
On Linux, a positively classified non-Pi host with a suggested wired NIC
defaults to Configure WOL; a confirmed Raspberry Pi is not configured for
WOL, and existing settings are kept. Power management is a separate opt-in.
If the optional WOL check is unavailable the agent can still install, with
WOL left unchanged. Confirm the plan with INSTALL.
In SmartThings scan nearby once for each new computer. Check monitoring first.

## Add another computer

See [adding a computer](smartthings.md#add-a-computer). Keep each host's private state separate.

## Upgrade in place

Linux: run the verified, version-matched standalone installer as your normal
user and choose **1 — Upgrade** (highlight, then Enter in the full-screen
menu). Current v1.0.0 installations upgrade in place; do not uninstall or
delete retained state first. Keep power and WOL unless intentionally
changing them. Python 3.10+ is selected automatically; no elevated
interpreter override. The special retained-state migration for an rc.2
v2 installation is described separately below.
Review and type INSTALL. Windows: run the newer Setup over the existing
Setup/ZIP installation. Keep valid current scope and power settings; select
Change settings if needed. Do not uninstall first. On both platforms preserve
custom configuration/port, UUID and key; refresh the existing device, test
metrics and a familiar routine, and check optional power. Verify actual
configured port and service health; do not assume 8765 on a customized host.

## Repair or recover a failed operation

On Linux choose **3 — Repair** for a normal reinstall of the bundled agent
version with the existing identity and key, review and type INSTALL. This is
not interrupted-transaction recovery. If a transaction is pending, choose
**5 — Recover** (or `-recover`), review and type RECOVER. Recovery rolls back
interrupted work or finishes terminal cleanup; it does not resume a historical
operation. If the protected helper/journal cannot be verified, stop and retain
all evidence; never delete journal, transaction staging or backup files to force progress.
For v1.0.0 protected-handoff or managed-parent refusal, or abandoned executable handoff copies,
see [Linux filesystem troubleshooting](troubleshooting.md#linux-installer-filesystem-refusal).
An abandoned handoff is not a pending transaction; it must not be used to
resume an operation. Do not retry a modifying action until the previous
outcome is understood.
Windows: Setup and ZIP upgrades share the pre-copy recovery snapshot.
If the new agent fails to start or pass local health, version and identity
verification, the installer attempts to restore the previous application
files, supported firewall configuration and service state. A previously
running service must pass a local health check before the snapshot is
removed. A previously stopped service stays stopped on rollback.
Private state is retained; the snapshot is not a backup of private state
or arbitrary additional application files. A failed fresh install has no
previous service to restore: the installer attempts to remove only its
confirmed newly created service and firewall rule. Application files,
Setup's installed-apps entry and private state may remain. Do not purge
state to retry. Check the reported cleanup/recovery outcome. If recovery
is incomplete, preserve the snapshot and state and seek assistance.
Use Setup's recovery offer or the matching ZIP's
`Restore-WindowsAgentUpgrade.ps1 -Mode Restore` as documented in the
[installation guide](install-windows.md). Restart Setup after recovery.

## Reinstall after an rc.2 uninstall

rc.2 removed the managed agent files, including its power and WOL interface
drop-ins, but retained the private state directory and backup. The persistent
NIC WOL policy is separate. On Linux run the current version-matched installer, choose
**1 — Install / reinstall**, review and type **REUSE** only if this is your own
previous Computer Host LAN v2 installation. The controller checks the state
layout, UUID/key, account, stopped services and private v2 backup evidence.
The backup is protocol evidence, not proof linking a particular key to it.
Enable remote power again during setup if you used it before; otherwise an
existing device with power enabled can show a generic refusal. Keep WOL by
default. Refresh the original device; no new key or re-pairing is needed if
continuity is verified. For the CLI: review `./computer-host-linux-installer cli plan --action install` and
run `./computer-host-linux-installer cli install --confirm REUSE` (add `--power enable` if intended).
If reuse is refused, preserve state and backups and seek support. Reinstall
with REUSE before trying historical restoration on this layout.

## Restore an earlier Linux backup

Choose **4 — Restore** or run `-restore` as ordinary user. Authorize listing
local private backups, select the saved version and review its service and
power state. Latest backup is the state captured before the newest eligible
operation; it may be the same version as the current one. The installed file
version is not runtime verification. Type RESTORE only for the chosen backup.
The installer backs up the current state first, restores recorded managed
files and services, keeps unrecorded optional files, and verifies continuity
of both credentials. Persistent NIC WOL remains unchanged; a saved agent
interface pin may be restored. An older version can have known defects.
Refresh the existing device and test; upgrade again when ready. An interrupted
restore is undone with Recover, not by choosing the historical backup again.

CLI: `./computer-host-linux-installer cli backups`, then
`./computer-host-linux-installer cli restore --backup NAME --backup-digest DIGEST --confirm RESTORE`.
Use the name and digest from the reviewed list, not an arbitrary path. Local
backup digests bind the selection, not release authenticity.

## Normal uninstall and reinstall

Choose Linux **7 — Uninstall** or `-uninstall`, then type UNINSTALL. This
removes managed agent files/services but retains the identity, key, account,
ownership marker, backups and recovery helper. Existing NIC WOL normally
stays; only a separate REMOVE confirmation restores an installer-owned
setting. Later choose option 1 and INSTALL; a valid v2 marker avoids the
legacy REUSE step. Enable remote power again if desired. Windows Installed
apps likewise retains ProgramData state; run Setup again without purging.
Keep the SmartThings device if returning to the same installation. Verify
that the device resumes reporting rather than creating a duplicate.

## Start completely fresh

**Only if you deliberately want a new identity**, or recovery is impossible
and you accept losing device continuity. This is not a workaround for an
unsafe-state refusal. Record your routines, device settings and dependencies
first; disable power commands and save work. A new identity will create a
different SmartThings device, so routines and settings must be rebuilt.
Never share the old key or move state between computers.

Linux: complete the supported uninstall first (rc.2 users use their matching
published rc.2 uninstaller; rc.3 users use option 7 / UNINSTALL). If already
uninstalled, verify there is no active service or pending transaction before
proceeding. An administrator may then archive the intact
`/var/lib/linux-host-agent` directory to a new administrator-only location,
outside that path, **only after verifying it is the real local state directory
and not a symlink, mount or ambiguous/untrusted layout**. Keep the original
permissions and prevent access by the running service account through the
private archive's parent. Do not remove the owner marker, helper, journal,
backups, account or network settings. If quiescence or a safe archive cannot
be established, stop and seek support; there is no automated Linux purge
command. Do not move files while any installer or agent is running.

Windows: complete normal uninstall and retain an administrator-private backup
of the state if needed. The matching ZIP's documented uninstall script has an
explicit `-PurgeState` option for deliberate removal of ProgramData state;
use only after confirming the old service is stopped/removed and the
state path is legitimate. Never purge for normal upgrades.

Run the new verified installer normally. Confirm the new monitoring
installation works, then deliberately remove the old SmartThings device
and scan nearby to create the new device; rebuild its routines/settings.
If enabling power, configure the new private key. Do not restore an old
credential into the new installation. Historical backups do not establish
identity ownership; keep them private and do not use them to recover a
different installation. Treat any unexpected reuse prompt as a stop condition.

### Retire a computer permanently

For permanent retirement rather than reinstall, stop after supported uninstall and safe private-state handling; remove the corresponding SmartThings device only when its routines and dependencies are no longer needed. Linux retains the protected installer components by design; complete removal of every such component is not an automated supported operation. Never delete or purge another computer's state.

## Change power or Wake-on-LAN settings

Follow the [Linux configuration instructions](install-linux.md#enable-power-or-wake-on-lan-later) or [Windows Setup instructions](install-windows.md#2-run-setup). Keep working credentials and network scope. A Linux interface pin selects the agent's reported WOL interface, not persistent NIC wake by itself. Disable power in SmartThings too when disabling it on the host.

## v1.1.0-beta.5 and the Raspberry Pi pilot

Stable v1.0.0 and public Edge driver 0.4.9 remain the ordinary-use baseline.
For opt-in beta.5 testing, wait until
the matching beta.5 prerelease is listed on the
[GitHub Releases page](https://github.com/ldeora/SmartThingsEdgeDrivers/releases).
For PCs, use the [beta driver-first instructions](smartthings.md#driver-channels-and-qualification-builds)
before any beta.5 agent upgrade. Publication and beta-channel assignment
are separate; verify the exact 0.5.0-beta.5 driver in Available Drivers
before upgrading an agent.

The published beta.1 Raspberry Pi Stage A guide remains immutable. A
coordinated physical beta.4 Raspberry Pi 4 Model B Rev 1.5 monitoring-only
upgrade and visible no-wake migration passed (#297), with identity and
control-token continuity plus monitoring observed. Identical preference
sets were intentional. Direct cloud profile/journal evidence, ordinary
reboot and optional power were not captured. This evidence does not
authorize a beta.5 Pi upgrade or general ARM64 distribution. Raspberry Pi
OS Lite remains a maintainer-coordinated pilot; preserve existing
installations and wait for explicit, version-matched maintainer
authorization before any beta.5 Pi change.

When a future Pi upgrade is explicitly authorized, use the special
**driver-first** sequence: install the exact migration-capable beta.5 Edge
package while the existing agent is still running, verify the existing
device remains online with the expected no-wake profile and monitoring,
and only then upgrade the host agent in place using the approved beta.5
installer. The beta.4 physical result is recorded in
[PR #297](https://github.com/ldeora/SmartThingsEdgeDrivers/pull/297);
it does not establish beta.5 Pi qualification. Do not use a private
development-channel invitation, and do not install an older agent or
driver manually as an improvised rollback. See [Going back to stable v1.0.0](#going-back-to-stable-v100)
for the supported channel-based driver return and Linux Restore path. Preserve
the existing device and state and contact the maintainer if anything is uncertain.

## Going back to stable v1.0.0

The supported v1.1 rollback is a **driver-only return** to the public stable Computer Host LAN Edge driver 0.4.9. For a beta tester, switch the hub back to the Stable channel and install the stable driver; see [driver channels](smartthings.md#driver-channels-and-qualification-builds). Leave the host agent installed. On a full-profile device, the existing SmartThings device, identity, preferences and routines are retained; monitoring continues and power behavior returns to the stable driver's behavior.

If a Linux agent must also return to an earlier version, use **4 — Restore** or the documented [Restore operation](#restore-an-earlier-linux-backup) to restore an eligible local backup. Do not run an older Linux installer over a newer installation. Windows agents are not downgraded; the Windows installer's automatic restore applies only when recovering from a failed upgrade.

**Migrated no-wake devices (including the Raspberry Pi pilot):** stable 0.4.9 retains the migrated profile and monitoring but does not enforce v1.1's no-wake rejection. Switch On can send a Wake-on-LAN packet and show Starting until it times out. This rollback is accepted only with remote power disabled in SmartThings and no active power routines. Disable remote power and any such routines before changing channels; do not rely on Switch On to wake a Pi. The `firmwareUpdate` tile may remain visible but is not handled by 0.4.9.

Unsupported paths are reverse migration from no-wake to full Linux; deleting/re-pairing a device or resetting its migration journal as rollback; assigning a package without the no-wake profile (including the beta.1 Pi pilot or pre-1.0 packages) to a migrated no-wake device; running an older Linux installer over a newer installation; and downgrading the Windows agent. Preserve the existing device, identity and journal. If the required conditions for a migrated no-wake device cannot be met, stop and contact the maintainer.

## Driver updates

Agent and Edge releases are separate. Follow the versioned release notes
for the exact package order and compatibility requirements; ordinary
protocol-v2 coexistence does not imply that every agent/driver combination
supports profile migration. A driver update should preserve the existing
device, preferences and routines. Refresh each existing device and check
monitoring and any previously enabled power controls. Protocol-v2 agents
are intended to coexist; simultaneous upgrades are not generally required.

See [troubleshooting](troubleshooting.md) for refusals and connectivity.
Report exact versions and redacted symptoms. Never publish identity, key,
MAC, private IP or authentication material.
