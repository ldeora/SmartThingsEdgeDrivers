# Computer Host LAN — beta tester channel operations

**Status: preparation only. This document does not create a channel, assign a
driver, issue an invitation, authorize a tester, or authorize a beta upgrade.**

This is a maintainer runbook for preparing a separate SmartThings Edge Driver
channel for a small, explicitly approved v1.1 pilot. It is not a tester
installation guide or a release announcement.

## 1. Keep the three channel roles separate

The intended arrangement is:

| Channel | Purpose | Rule |
| --- | --- | --- |
| Existing public channel | Public stable v1.0.0 / Edge driver 0.4.9 | Leave its assignment and invitation unchanged. Never assign a v1.1 candidate here. |
| Existing private development channel | Maintainer's hydra and internal stand-in qualification | Keep internal. Do not share its invitation or use it for external testers. |
| **Computer Host LAN - Beta Testers** | A new, separate invitation-controlled channel for approved external testers | Create only after the prerequisites below are satisfied. Keep it limited to this integration. |

A channel has an active driver package version. Once a newer package is
uploaded and made available in that channel, SmartThings Cloud automatically
distributes the update to hubs that are already enrolled in the channel and
have that driver installed. No manual reinstall is normally required for
subsequent versions; allow the cloud rollout time to complete (up to 24 hours
for this project's operational guidance).

A hub joining this separate beta channel for the first time is different: its
owner must accept the invitation, enroll the hub, and install Computer Host
LAN once from **Available Drivers**. After that initial installation, later
versions assigned to the channel are delivered automatically. See the official
[SmartThings Driver Channels documentation](https://developer.smartthings.com/docs/devices/hub-connected/driver-channels/).

Do not put channel IDs, invitation URLs, hub/device IDs, installation IDs,
control keys, MAC/IP addresses or unredacted logs in this repository. Keep
channel and invitation details in the maintainer's private records.

## 2. Preconditions before inviting anyone

All of the following are required before an external tester is enrolled:

- The exact candidate package, source commit, package version and asset
  digests have been independently checked and explicitly approved for that
  tester's scope.
- The tester has local recovery access and has agreed to the specific,
  platform-specific test scope. Do not use a critical production host.
- **Raspberry Pi scope:** before any beta.4 agent upgrade, the read-only
  preflight must pass on the actual target Pi, including the exact model,
  OS/kernel, 64-bit userspace, installer digest and the required positive
  **Raspberry Pi** hardware classification. This is a Pi-upgrade gate, not a
  prerequisite for enrolling a Windows tester.
- **Windows scope:** the tester must use a supported physical Windows system
  with local recovery access. The beta.4 Windows physical regression and
  driver-first compatibility checks must be explicitly included in the test
  plan; do not treat Linux or stand-in results as Windows hardware evidence.
- The existing beta.1 Stage A pilot remains unchanged until the maintainer
  gives explicit, version-matched instructions. Its monitoring-only limits
  continue to apply: power stays disabled, WOL is kept unchanged, and no
  On/Off/Wake/Restart/Sleep command or power routine is used.
- A tested return procedure is written and approved.

**The return-procedure gate is currently open.** The real-hub beta.3
round-trip in [PR #284](https://github.com/ldeora/SmartThingsEdgeDrivers/pull/284)
showed that all three devices retained their profiles and migration journal
when the driver was moved to public stable 0.4.9 and back. However, the
devices' app presentation, telemetry, Switch behavior and routines while
running on 0.4.9 were not captured. That behavior remains required before
rc.1. Do not invite a tester or describe rollback as qualified until this
gap is closed and the exact return steps are recorded.

The beta.4 candidate is private and unpublished. Its successful hydra
qualification in [PR #290](https://github.com/ldeora/SmartThingsEdgeDrivers/pull/290)
does not qualify physical Raspberry Pi hardware or authorize a Pi upgrade.
The beta.4 preflight and coordinated-upgrade procedure is tracked in
[PR #280](https://github.com/ldeora/SmartThingsEdgeDrivers/pull/280).
Follow its explicit stop conditions; this channel runbook does not override
them.

## 3. Create the separate tester channel

Use the SmartThings CLI while authenticated as the channel owner. First
confirm the selected account and existing channel list. Do not select or
modify the public stable channel or the private development channel.

A minimal channel definition is:

```json
{
  "name": "Computer Host LAN - Beta Testers",
  "description": "Invitation-controlled qualification channel for explicitly approved Computer Host LAN v1.1 beta testers.",
  "type": "DRIVER"
}
```

Create the channel from that file:

```sh
smartthings edge:channels:create -i computer-host-lan-beta-testers-channel.json
```

The SmartThings CLI may prompt for a terms-of-service URL. Do not point that
field at an unrelated page. If the CLI requires a URL and no appropriate
tester terms page has been approved, stop and settle that separately before
creating the channel.

Record the returned channel ID in the maintainer's private records, not in
this repository. Verify the channel name and type before proceeding. Creating
the channel alone does not authorize assignment or invitation.

## 4. Assign only the approved package

Only after the exact package has been approved for the tester pilot, assign
that exact driver package version:

```sh
smartthings edge:channels:assign <DRIVER_ID> <EXACT_PACKAGE_VERSION> -C <TESTER_CHANNEL_ID>
```

Do not omit the version: the CLI otherwise selects the latest published
version. Do not package a new driver as part of this step, and do not use
`--install` against the maintainer's hub as a substitute for assigning the
approved package to the tester channel.

Read back the channel assignment and verify all of the following:

- The channel is **Computer Host LAN - Beta Testers**.
- The driver ID is the Computer Host LAN driver.
- The active package version is exactly the approved version.
- No unrelated driver is present in the tester channel.
- The public stable and private development channel assignments are
  unchanged.

SmartThings Cloud distributes the newly available version automatically to
hubs that are already enrolled in this channel and have Computer Host LAN
installed. Allow up to 24 hours for the rollout. The tester's first install
from this new channel is the one manual installation described in §6; do not
turn each later package assignment into a manual reinstall campaign.

## 5. Create and distribute an invitation

Create the invitation interactively:

```sh
smartthings edge:channels:invites:create
smartthings edge:channels:invites
```

Inspect the prompts and generated sharing configuration. Select the narrowest
scope available for the intended pilot. If the available options would create
a broadly reusable invitation when only one tester is approved, do not
distribute it until the maintainer has explicitly accepted that exposure.

Treat the resulting invitation URL as private access information. Do not
commit it, put it in release metadata, post it in the SmartThings Community
or Reddit, or include it in public issue comments. Send it directly only to
the approved tester, together with the version-matched instructions.

## 6. Tester enrollment and installation

Once the maintainer has authorized the exact tester and package, the tester
uses the invitation as follows:

1. Open the invitation URL in a browser and sign in to the intended Samsung
   account.
2. Accept the invitation.
3. Select the intended SmartThings Hub and enroll that hub in the shared
   channel.
4. Open **Available Drivers** for that hub, select **Computer Host LAN**, and
   install the driver from the beta tester channel once. This initial
   installation is required because the hub is newly joining this channel.
5. Install or upgrade the host agent only when the maintainer's separate,
   version-matched host procedure authorizes it. For the Pi beta.4 pilot,
   the planned order is agent first, then the coordinated driver transition.
6. Verify the actual installed driver version, agent version, existing device
   identity, profile and monitoring before any further test. For later driver
   versions assigned to this channel, SmartThings Cloud normally updates the
   already-enrolled hub automatically; allow up to 24 hours rather than
   asking the tester to reinstall manually.

The official
[shared-channel enrollment instructions](https://developer.smartthings.com/docs/devices/hub-connected/enroll-in-a-shared-channel)
describe the invitation acceptance, hub enrollment and Available Drivers
steps.

Do not delete or re-pair an existing device to make the new driver appear.
Do not reset identity or migration state, enable power, configure WOL, create
power routines or issue power commands unless a separate qualification plan
explicitly authorizes that exact test.

## 7. Updates, stop conditions and return

For every subsequent tester build, record the source commit, driver package
version and digest. Make the exact approved version available in the tester
channel. SmartThings Cloud automatically distributes that update to hubs
already enrolled in the channel with Computer Host LAN installed; the tester
does not normally need to perform another installation. Allow up to 24 hours,
then verify the installed version on the hub before proceeding. If the hub
has not updated after that window, stop and investigate its channel
enrollment and driver state rather than improvising a reinstall.

Stop and preserve the current state if the package/version does not match,
the device duplicates or changes identity, the expected profile is absent,
monitoring does not recover, or the migration state is uncertain. Do not
improvise an agent downgrade, driver rollback, device deletion, re-pairing or
migration-journal reset.

The tester return procedure must be added here only after its exact sequence
has been exercised and accepted. It must state the tested driver and agent
versions, expected profile and routine behavior, how monitoring is verified,
and what the tester should do if any step fails. Until then, this section is
a release blocker, not a rollback instruction.

## 8. Current disposition

- Public stable channel: unchanged.
- Private development channel: unchanged and internal.
- Separate beta tester channel: not yet created.
- Beta.4 assignment to a tester channel: not authorized.
- Invitation creation or distribution: not authorized.
- External beta.4 enrollment or Pi upgrade: not authorized.
- Return/rollback procedure: open pending the 0.4.9 behavior qualification.

This runbook prepares the channel workflow only. It does not publish a
release, change a SmartThings account, enroll a hub or authorize physical
testing.
