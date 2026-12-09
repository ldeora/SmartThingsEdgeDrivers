# Computer Host LAN — beta tester channel operations

**Status: beta.5 advertising package assigned and read back in Beta Testers (2026-12-09). External Pi beta.4 enrollment was recorded on December 8; current external rollout remains unverified.**

This is a maintainer runbook for preparing a separate SmartThings Edge Driver
channel for the publicly shareable v1.1 beta. It is not a tester installation
guide or a release announcement. The beta invitation is intended to be
shareable with the SmartThings community; this is not a confidential tester
programme.

## 1. Keep the three channel roles separate

The intended arrangement is:

| Channel | Purpose | Rule |
| --- | --- | --- |
| Existing public channel | Public stable v1.0.0 / Edge driver 0.4.9 | Leave its assignment and invitation unchanged. Never assign a v1.1 candidate here. |
| Existing private development channel | Maintainer's hydra and internal stand-in qualification | Keep internal. Do not share its invitation or use it for external testers. |
| **Computer Host LAN - Beta Testers** | A separate, publicly shareable invitation-based channel for the v1.1 beta | Created and qualified with Computer Host LAN only; keep it limited to this integration. |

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

Keep hub/device IDs, installation IDs, control keys, MAC/IP addresses and
unredacted logs out of this repository and public reports. The beta invitation
URL is deliberately shareable: once the channel is ready, publish it with the
beta announcement so interested SmartThings users can join. Anyone who can
open the link and sign in to a Samsung account can accept the invitation and
enroll an eligible hub, subject to the invitation's sharing options.

## 2. Preconditions before inviting anyone

All of the following are required before an external tester is enrolled:

- The exact candidate package, source commit, package version and asset
  digests have been independently checked and explicitly approved for public
  beta distribution.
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

**The scoped stable-driver return test is maintainer-reported PASS.**
The planned beta.4 → public stable 0.4.9 → beta.4 round trip completed
successfully on the maintainer's hub, covering baseline, stable operation
and return to beta.4. See the [acceptance record](../design/v1.1-beta4-stable-driver-return-acceptance.md)
for scope and evidence limits. The procedure in §7 was reviewed and merged in [#293](https://github.com/ldeora/SmartThingsEdgeDrivers/pull/293).
The actual beta-channel selection/readback and all six smoke checks have
since passed on the maintainer's hub; see the
[channel acceptance record](../design/v1.1-beta4-tester-channel-acceptance.md).
Verified installer publication is complete; invitation distribution and
external enrollment remain separate.

The [beta.4 prerelease](https://github.com/ldeora/SmartThingsEdgeDrivers/releases/tag/computer-host-lan-v1.1.0-beta.4) is published for opt-in PC testing. Its successful hydra
qualification in [PR #290](https://github.com/ldeora/SmartThingsEdgeDrivers/pull/290)
does not qualify physical Raspberry Pi hardware or authorize a Pi upgrade.
The beta.4 preflight and coordinated-upgrade procedure is documented in the
[Pi beta.4 qualification guide](PI-BETA4-QUALIFICATION.md), merged with
[PR #291](https://github.com/ldeora/SmartThingsEdgeDrivers/pull/291).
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
  "description": "Public invitation-based beta channel for Computer Host LAN v1.1; users may enroll their SmartThings hubs by accepting the shared-channel invitation.",
  "type": "DRIVER",
  "termsOfServiceUrl": "https://example.org/replace-with-your-terms"
}
```

Replace the example URL with the intended nonempty URL before using the
file. Create the channel from that file, or use the tested interactive
command `smartthings edge:channels:create`:

```sh
smartthings edge:channels:create -i computer-host-lan-beta-testers-channel.json
```

Because this command uses an input file, the CLI submits the supplied JSON
rather than prompting for missing fields. On 2026-12-08, the API rejected
omission of `termsOfServiceUrl` with HTTP 400: `Channel terms of service must
not be empty`. Interactive creation succeeded with a nonempty URL. The JSON
example includes the field to avoid the observed error; the corrected JSON
form has not itself been rerun. Use the actual intended URL, not the example.
A URL accepted by the API does not establish that its contents are legal terms.

Record the returned channel ID in the maintainer's private records, not in
this repository. Verify the channel name and type before proceeding. Creating
the channel alone does not authorize assignment or invitation.

## 4. Assign only the approved package

Only after the exact package has been approved for public beta distribution,
assign that exact driver package version:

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

Inspect the prompts and generated sharing configuration. Choose the options
that match the intended public beta audience and the Computer Host LAN driver.

The resulting invitation URL is the channel's shareable enrollment link.
The 2026-12-08 CLI readback confirms the
[Computer Host LAN - Beta Testers invitation](https://bestow-regional.api.smartthings.com/invite/KajaobWDLW23)
is associated with the separate beta channel; no expiration date was listed.
The original stable invitation remains unchanged. For
this public beta, it may be published in the SmartThings Community, Reddit,
the project README or release announcement. Anyone holding the link can
accept it with a Samsung account and enroll an eligible hub, subject to the
sharing options selected when the invitation is created. The link should be
accompanied by the beta version, supported-platform scope and
qualification status. It is not a credential for accessing a tester's hub or
host.

If public enrollment is later closed, the maintainer may revoke the invitation
using its ID:

```sh
smartthings edge:channels:invites
smartthings edge:channels:invites:delete <INVITATION_ID> -C <TESTER_CHANNEL_ID>
```

Revocation is optional channel housekeeping, not a prerequisite for running
the beta.

## 6. Tester enrollment and installation

Once the public beta channel is open, a participant who chooses to join uses
the invitation as follows:

1. Open the invitation URL in a browser and sign in to the intended Samsung
   account.
2. Accept the invitation.
3. Select the intended SmartThings Hub and enroll that hub in the shared
   channel.
4. Open **Available Drivers** for that hub, select **Computer Host LAN**, and
   install the driver from the beta tester channel once. This initial
   installation is required because the hub is newly joining this channel.
   Keep the existing host agent unchanged for this driver-first compatibility
   check. The qualified beta.4 installers and Windows fallback instructions
   still contain the original stable invitation. Beta testers must use the
   separate beta invitation above, not the embedded installer invitation.
5. Verify the existing device identity, monitoring and expected profile with
   the existing agent. The legacy agent must not trigger an unintended
   hardware-profile migration.
6. Only after the driver-first check, install or upgrade the host agent when
   the maintainer's separate, version-matched procedure authorizes it. For
   the Pi beta.4 sequence, install the driver first, then upgrade the beta.1
   agent to beta.4 and observe the expected no-wake migration. The detailed
   sequence is in the [Pi beta.4 qualification guide](PI-BETA4-QUALIFICATION.md).
7. Verify the actual installed driver version, agent version, existing device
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

### Return to the public stable driver

The maintainer reported a successful driver-only return from private Edge
0.5.0-beta.4 to public stable 0.4.9 and back, using hydra and the two
no-wake stand-ins. See the [acceptance record](../design/v1.1-beta4-stable-driver-return-acceptance.md).
The following procedure is for that limited scope. Review and merge of #293
and the actual beta-channel selection smoke are complete. A full return
round trip was performed from the private development channel, not repeated
from the new beta channel. This is not an agent downgrade or reverse profile
migration procedure.

1. Record the current installed driver version, device pages, preferences
   and routine references. Keep the existing agent and device identity.
   Do not issue power commands or run power routines during the transition.
   For a no-wake host, proceed only with remote power disabled and no
   active power routines; otherwise contact the maintainer before returning.
2. Keep the hub enrolled in the public stable channel (or enroll it using
   the existing stable invitation). Select the intended hub in that
   channel's **Available Drivers**, then select/install Computer Host LAN.
   Do not delete the installed devices or uninstall the driver first.
3. Confirm that the actual installed driver is stable 0.4.9; record the
   time and actual platform package version where available. Enrollment
   alone does not establish which version is running. Stop if an automatic
   update or other channel assignment changes the installed version.
4. Verify the original devices, expected profiles, monitoring, preferences
   and routine references without firing host power actions. The older
   driver lacks the v1.1 wake rejection and firmwareUpdate behavior:
   Switch On on a no-wake device may transmit WOL and display Starting,
   and the version tile may be stale or absent. These are legacy-code
   expectations, not specific observations from the return test.
5. To resume beta testing, select/install the approved Computer Host LAN
   package from the beta channel's **Available Drivers** on the same hub.
   Confirm the actual installed beta version, device and profile identity,
   monitoring, preferences, routine references and version reporting.

If anything differs unexpectedly, stop and contact the maintainer with
the installed version and a redacted description. Do not re-pair, reset
migration state, downgrade the agent, or attempt reverse migration.
Returning to stable is not a way to retain v1.1 hardware-policy or power
behavior on an older driver.

## 8. Current disposition

- Public stable channel: correct pre-assignment readback reported; not targeted by the beta assignment. Separate post-assignment readback remains to be recorded.
- Private development channel: internal; exact beta.5 advertising package `2026-12-09T13:40:29.453035917` installed on the maintainer's hub before tester distribution. Separate post-assignment channel readback remains to be recorded.
- Separate beta tester channel: exact beta.5 advertising package `2026-12-09T13:40:29.453035917` assigned and read back on 2026-12-09 after scoped review. [Reconciliation, acceptance and distribution](../design/v1.1-beta5-advertising-acceptance.md).
- Maintainer hub (beta.4, 2026-12-08): enrolled; exact installed version and
  channel verified; all six smoke checks PASS. Beta.5 installed version/channel confirmed from Development during private acceptance; no subsequent installed-version readback supplied.
- Invitation: created and verified in the CLI listing; [beta invitation](https://bestow-regional.api.smartthings.com/invite/KajaobWDLW23). No expiration date was listed. Distribute with matching published assets and tester instructions.
- External Pi beta.4 enrollment recorded in [#297](https://github.com/ldeora/SmartThingsEdgeDrivers/pull/297); current enrollment, notification and installed beta.5 package not established. Pi upgrade retains its separate gate.
- Scoped stable-driver return: maintainer-reported PASS; procedure reviewed
  and merged in #293, actual beta-channel smoke PASS. Reverse migration and
  physical Windows/Pi qualification remain separate.

This runbook prepares the channel workflow only. It does not publish a
release, change a SmartThings account, enroll a hub or authorize physical
testing.

### 2026-12-09 beta.5 follow-up

The earlier package provenance and installed-channel discrepancy were reconciled; private advertising acceptance and the scoped beta decision were reviewed in [#306](https://github.com/ldeora/SmartThingsEdgeDrivers/pull/306). The same advertising package is now assigned to Beta Testers. See [beta.5 advertising acceptance and distribution](../design/v1.1-beta5-advertising-acceptance.md) for the evidence and remaining follow-up. The native update action does not install software; users manually run the matching published installer. Beta.5 installers contain the beta invitation; the historical beta.4 invitation caveat above remains applicable to beta.4.
