# Aqara P100 capability registration

> **Firmware candidate (2026-12-19)** The maintainer updated the Configuration and Diagnostics v1 presentations and verified all six definitions and presentations for PR #351. The firmware candidate reuses those custom contracts. The standard `firmwareUpdate` capability needs no custom registration. Run `scripts/register_capabilities.sh --verify-only` before packaging. See [FIELD_INVESTIGATION.md](FIELD_INVESTIGATION.md) for the current test.

The comprehensive profile uses six account-level custom capabilities in the
existing `oceancircle09600` namespace. Their definitions and presentations
must be registered in the SmartThings developer organization before the Edge
driver is packaged or installed.

## G4a — one-time account registration and readback

The final Step E capability definitions and presentations are the registration
inputs, including the read-only physical calibration guidance and all seven
Configuration commands. Do not register an intermediate D1/D2 schema or
modify an existing account resource automatically. The six IDs and version 1
remain unchanged. PRs #343/#344 change no capability schema or presentation;
use integrated main commit `91d630f` for the replacement candidate after the
fresh read-only verification below.

### Live account acceptance — 2026-12-13

All six version-1 definitions and all six presentations in
`oceancircle09600` were created and independently read back by the maintainer
using SmartThings CLI 1.10.2 on hydra. The reviewed contracts at main
`e5de53b` were unchanged throughout. No account update or delete was used.

| Capability suffix (aqaraP100…) | Definition | Presentation |
| --- | --- | --- |
| Action | PASS | PASS |
| AdvancedMeasurements | PASS | PASS |
| Configuration | PASS | PASS |
| Diagnostics | PASS | PASS |
| Orientation | PASS | PASS |
| Posture | PASS | PASS |

The account-registration/readback phase of G4a is complete based on the
maintainer's terminal evidence. The consolidated verifier passed on
`f9a6a80`; the earlier `20c0ab2` package was subsequently uploaded, assigned
to `ARoedl SmartThings Edge Drivers` and installed on hub
`bccf8932-54cb-41f3-b047-813733182069` (driver ID
`8441c143-f9be-4fd8-aaff-a78d9ab801b6`). That package predates #343/#344 and
is superseded. The six account resources do not need to be recreated or
updated. Before packaging the replacement candidate from main `91d630f`,
rerun the read-only verifier on that exact checkout; then upload, privately
assign and install the new package on the maintainer's hub. G4b and all
physical hardware cases remain pending. No P100 was used for account work.

Observed behavior (not a general API guarantee):

- The version flag is `--capability-version 1`, not a positional argument.
- A successful namespace inventory initially contained 52 existing IDs.
  After #340, it omitted the already created and verified AdvancedMeasurements
  ID. An unnecessary duplicate create was rejected with HTTP 422,
  ConstraintViolationError / ConflictError; direct GET then verified the
  existing resource. Namespace inventory absence is not evidence of absence.
- Missing definition GETs returned HTTP 403 with an empty body. Orientation
  and Posture also returned that response immediately after successful creation;
  subsequent read-only retries succeeded (Posture on the second attempt of a
  five-attempt, 15-second-spaced readback loop). A failed GET never establishes
  that an ID is absent.
- Missing presentation GETs returned HTTP 403 with application code
  `4040000` and the explicit missing-presentation message naming the exact
  ID and version 1. This was observed for each presentation before creation.
  A bare HTTP 403 is not equivalent to this response.
- #339/#340 enabled definition readback; remaining resources were completed
  individually with the maintainer's controlled create/readback commands.
  Each accepted create was treated as durable evidence; no blind retries.

### Repeatable read-only verification

From the repository root on the maintainer's Linux host:

```sh
smartthings --version
./aqara-p100/scripts/register_capabilities.sh --verify-only
```

The historical script name and no-argument invocation are retained, but
both invocations are now **always read-only**. Automatic creation has been
retired because all twelve resources exist and namespace/read errors are
not reliable evidence of absence. The script preflights the reviewed files,
checks namespace access and reads every exact ID/version directly. It
does not query the namespace inventory or contain any create, update or
delete path. A lookup failure or contract difference stops verification.
Rerunning is safe: it can only read. Do not use an older revision of the
registration script against this account.

Readback preserves ID, version, name, attributes, command arguments, array
order and every authored presentation value. Definition metadata `status`
may be present, `namespace` must match the owning namespace if present,
and `ephemeral` must be absent or literal Boolean false. For reviewed
commands omitting sensitivity, the observed literal `sensitive: false`
default is accepted; explicitly authored sensitivity remains strict.

All six live presentations matched after accounting for these three
service normalizations:

- Empty dashboard `basicPlus: []` returned as `panelItems: []` (all six).
  Nonempty arrays and simultaneous presence of both keys are not normalized.
- Omitted `multiSelectable` returned as literal false on automation
  condition lists (Action, Configuration, Orientation, Posture).
- Omitted alternative `type` returned as "active" on the two reviewed
  Configuration detail-view `confirmOperatingMode` command alternatives
  (doorWindow, object), not on state alternatives or arbitrary commands.

These exceptions are path- and value-specific, apply only to omitted
defaults (or the empty-array rename), preserve explicit authored values
and do not modify either input. All other differences, including additional
commands or alternatives, changed labels and argument schemas, remain
errors with a bounded JSON diff (up to 80 diff lines per differing field).
If verification fails, retain sanitized output and resolve the discrepancy
before packaging. Do not share CLI tokens or raw authentication diagnostics.

Any exceptional future registration or account recovery requires an
explicit maintainer decision and separate review of the individual ID,
ownership, prior create evidence and reviewed contract. Never infer absence
from a failed lookup or incomplete list. No automatic recreation, update
or deletion; after an accepted create, retry only readback. Do not run
concurrent registrations. The existing twelve resources need no creation.

After successful comparison, package the exact reviewed candidate, assign
it only to the intended private P100 channel and install on the maintainer's
hub. This is part of G5 candidate assembly and completes G4a; no sensor is
needed. Packaging success alone does not establish exact schema equality
or app behavior. Do not assign to a public channel.

```sh
smartthings edge:drivers:package aqara-p100
```

The consolidated read-only verification passed on hydra at main
`f9a6a80` on 2026-12-13 (all twelve account contracts). The first package
upload was rejected with HTTP 422 SizeError at `definition.options.value`
(maximum 36 characters); the eight 38-character Preserve labels were shortened
to `Preserve (no write)` (19 characters), and the corrected package was
subsequently uploaded and installed as candidate `20c0ab2`. The internal
option keys, defaults, capability contracts and runtime remained unchanged.
That historical candidate's driver ID is recorded above. The replacement
candidate from main `91d630f` has not yet been uploaded or installed. First
run `./aqara-p100/scripts/register_capabilities.sh --verify-only` from the
exact current-main checkout; it is strictly read-only. If all twelve account
contracts match, run `smartthings edge:drivers:package aqara-p100`, record
the returned driver ID and package version, and privately assign/install that
exact package on the maintainer's hub. Do not recreate or update capabilities,
and do not assign to a public channel.

Use the returned driver ID/version for the private channel assignment and
hub install, recording the result. The tester guide and maintainer sign-off
remain prerequisites to distributing the invitation.

## G4b — app verification on the real P100

The maintainer does not have a P100. No virtual device, artificial device
state or maintainer screenshots are required. The tester checks the real
device after pairing as described in [TESTING.md](TESTING.md): actual detail
view, preferences, mode confirmation, contact card and Routine conditions.
Report-dependent values and supervised commands are checked during their
normal functional cases. Capture useful real-device screenshots and note
any presentation issue. Continue unaffected tests; do not invoke unsafe
or ambiguous controls. Presentation correction/cache behavior can be
investigated if necessary; no automatic schema or presentation update.
G4b is not a blocker for initial private alpha distribution.

## D1 scope

The initial comprehensive profile exposes standard battery, voltage, contact
and button capabilities, plus exact action, orientation, diagnostic posture,
provisional advanced measurements, mode evidence and read-only diagnostics.
The standard accelerationSensor is included for the independently opt-in
experimental movement/static pairing described below. No motionSensor is
included; static-false behavior and reliable physical clearing remain
unqualified. Since 2026-12-18 the profile also lists the standard
`firmwareUpdate` capability for the firmware version on the device's Information
page. Since 0.1.33 the driver sends `currentVersion` with the Basic software
build ID (`0x4000`) it has read. It handles no update commands. The capability
is not in the driver's supported-capability list and does not affect profile
migration.

**Last telemetry report time** also shows, for example, `no open/close or action
for 9 h; paired 33 h ago`. Both ages refer to that check-in; "paired" is the
last `doConfigure`. The note is absent if a report arrived after the check-in or
less than an hour before it. It is not a fault by itself: the door may not have
moved. **Last valid application report** cannot show this, because check-ins
advance it too.

`Confirm existing operating mode` is a local commissioning assertion only.
It does not write `FCC0/0116`, change a hardware preference, or claim that the
mode has been independently verified.

No sensor state is initialized to a fabricated value. The `unknown` mode and
mode-evidence values describe the driver's actual lack of evidence; contact,
battery, orientation, posture, action and advanced measurement states appear
only after corresponding valid device reports.


## D2 scope — explicit hardware preferences and bounded sender

The comprehensive profile now defines all nine hardware settings. Initial
values are non-writing sentinels: `preserve` for mode, window type, sensitivity
and the five detection selectors; report interval uses integer `0` to mean
preserve, with valid requests from 5 through 300 seconds. A missing previous
preference value never creates intent. Selecting Preserve cancels unsent intent
but cannot undo a write already delivered.

The Configuration capability adds a read-only status summary and the explicit
`retryPending` command. It retries only failed, still-managed settings. The
bounded sender is connected only to eligible unsolicited application frames,
persists its reservation before sending, allows one outstanding transaction
and does not trigger an immediate timer-driven resend on timeout. The
request remains pending and may be sent again on a later distinct eligible
wake opportunity only after the 130-second response-signature guard expires,
within the four-attempt budget. Failed requests can also be retried explicitly
with `retryPending`. There is no master write switch: the preserve defaults
and explicit preference-change detection are the control.

The Diagnostics capability exposes the last setting-write outcome and the
last response outcome, including the number of matching responses and later
unmatched responses with the same response signature. This lets the tester
verify exactly one matching response during H35.

### Provisioning-cycle reporting setup (AD-05)

Every delivered `doConfigure` checks the durable commissioning record and
attempts only operations not yet reserved. No fresh-add marker is used, so
SmartThings can continue the setup on a rejoin even when `added` is not
repeated. The four operations are:

- Contact: Bind On/Off `0x0006` to the hub and Configure Reporting for
  attribute `0x0000`, minimum interval 0, maximum interval 0.
- Action: Bind Door Lock `0x0101` to the hub and Configure Reporting for
  attribute `0x0055`, UInt16 reportable change 0, minimum interval 0,
  maximum interval 0.

The requests configure change-only reporting; they do not write operating
mode, sensitivity or any other sensor setting. Each operation is persisted
before transmission and attempted at most once in the active cycle. The two
Bind requests use distinct explicit ZDO sequences; Configure Reporting
responses are matched by endpoint/cluster within the bounded response window.
Ambiguous, duplicate or late responses remain unmatched.

Repeated `doConfigure`, startup, restart, driver update and
`driverSwitched` do not replay an attempted operation in the active cycle.
Once all four operations have been attempted and the 130-second response
window has expired, a later `doConfigure` may start a new cycle. This supports
a factory-reset sensor that rejoins while retaining its SmartThings device
card. A driver update, `init`, restart or `driverSwitched` alone does not start a new cycle; only a later `doConfigure` after settlement does.

The H34 late-response guard starts with commissioning and is refreshed by its
last send. This prevents a delayed commissioning response from being mistaken
for a later explicit H34 response during the 130-second guard.

### Explicit H34 reporting experiment

H34 remains default-off. The separate contact and action commands are
eligible only if that target's native reports are missing. Each command sends
Bind and Configure Reporting immediately; tap the command and press the
sensor button within 2–3 seconds so the sleeping device has an opportunity
to receive the indirect frame. H34 does not consume an unsolicited wake
budget. It shares the single outstanding transaction slot with setting writes,
mode reads and reset replies. A 10-second response timeout and durable
130-second guard prevent immediate replay; no automatic retry or restart
replay occurs. Because Bind and Configure Reporting are idempotent, an
explicit repeat is permitted after the guard, including after an acknowledged
or ZCL-failed result. Configuration shows both target outcomes; Diagnostics
retains Configure Reporting and Bind Response status, including whether the
response was matched to pairing setup or H34.

### Explicit diagnostic mode read and verbose diagnostics

Configuration's **Read device mode setting (diagnostic)** sends exactly one
manufacturer-specific read of endpoint 1 `FCC0/0116` immediately. Tap the
command and press the sensor button within 2–3 seconds. It shares the single
outstanding transaction slot with ordinary writes, H34 and reset replies,
but does not consume an unsolicited wake budget. A sent request has a
10-second response window and a durable 130-second cooldown; no automatic
retry, polling or restart replay. A valid 3/5 read is a direct observation
of the device's configured mode, not proof of active physical mode or
verification of a write. As with spontaneous 0116 reports, a value contrary
to the declared or inferred mode latches a mode conflict and blocks
mode-dependent writes until the user confirms the actual mode again; matching
readback does not establish a new declaration. The Diagnostics view reports
the read outcome, including any conflict at the time of the read, unsupported
read status, timeout and interruption. Configuration shows the current mode
and conflict state.

The separate Boolean preference **Verbose protocol diagnostics** defaults
off. It only adds bounded protocol metadata to logcat, including attribute
IDs, types/statuses and TLV tag/type pairs; it neither changes a hardware
setting nor exposes payload values. It cannot authorize any send. The SDK
fallback also counts otherwise-unhandled cluster/command pairs (for example
Time, OTA or cluster-specific traffic) in persisted metadata. On the first
occurrence of each distinct pair, it publishes Diagnostics so the pair and
count appear in **Last report**; repeated frames update the persisted counter
without repeated UI publication. It emits no sensor capability event, opens
no wake opportunity and sends no response. Raw SDK logcat remains the evidence
for the received frame itself.

Account-level registration and readback (G4a) precede packaging; real-device
app presentation (G4b) and AD-05 hardware behavior are verified by the tester
on the physical P100. No virtual device is required.

### Experimental native acceleration state

The `experimentalAcceleration` Boolean preference defaults off. When
enabled, the standard accelerationSensor publishes active only on a valid
unsolicited movement action (endpoint 1, Door Lock 0055, UInt16 value 1)
accepted in object mode, either explicitly declared or inferred from a live
object-mode report. The first valid movement report may establish that
inference and activate acceleration without prior declaration. A subsequent
genuine static-true Boolean report (Lumi 01F3), accepted in the same object-mode
pair, clears it to inactive. This does not relax the mode authorization
requirements for hardware setting writes. Static false, unrelated actions, read
responses and repeated same-state reports do not generate native transitions.
Exact custom actions, including repeated movement and static actions, remain
independent and continue to be emitted normally. No extra Zigbee traffic or
hardware intent is generated by the preference.

The pairing is session-local and resets on disablement, mode loss/conflict,
a mode transition, explicit recommissioning, restart or driverSwitched. No
synthetic inactive event is emitted. SmartThings can retain a last-reported
binary value after invalidation, so Diagnostics exposes the experimental
pairing status, including the UTC time at which the active state began, and
identifies potentially stale values. Repeated movement does not reset that
timestamp. It is cleared when the pair completes or is invalidated, not by
a timer. If never enabled,
the diagnostic status and native state are not initialized. To establish a
fresh pair, exercise movement and then allow the sensor to become static in
object mode. Do not rely on the cached binary state or production Routines
until H09/H25 verify reliable physical clearing. Disable the experiment if
a required static report is missing; the exact action path remains available.
For H33, retain the experiment's qualified setting in the tester's intended
normal configuration, record whether it is enabled, and require no
unstimulated native acceleration transitions if enabled.

### Supervised reset-prevention experiment (H32)

Configuration exposes **H32: arm one reset-prevention reply (supervised)**
and **Cancel unsent reset-prevention reply**. The experiment is disarmed by
default, requires prior exact passive request evidence and actual maintainer
approval for the hardware test, and is not exposed as a Routine action.
Arming itself sends nothing and expires after 120 seconds. Only a subsequent
matching unsolicited Basic FFF0 report can trigger the fixed manufacturer-
specific reply, at most once per arm, subject to the shared transaction and
wake budget. A 10-second response window and durable 130-second guard
prevent immediate replay; restart interrupts active experiments. No
automatic reply, retry, polling or prevent-leave write.

Diagnostics shows the matching-request count, the last two distinct
arrival times (UTC), their observed interval if available, arm/response
outcome and late/unmatched response count. The interval is evidence, not
a predicted schedule. Observe the passive cadence before arming shortly
before an expected request; an unsent expired arm can be explicitly
re-armed immediately. A successful Default Response is displayed separately
and does not settle the write or extend its deadline. Only a matching
Write Attributes Response success is labeled acknowledged; even that does
not prove prevention. Cancel an unsent arm when no longer needed; leave disarmed
for intentional network leave/recommissioning and the H33 idle soak.
Physical behavior is unqualified until H32.

### Calibration (physical button only)

Configuration displays read-only calibration guidance. Keep the sensor
stationary at its intended reference posture, fully close the door/window
in that mode, or use the intended stable vertical/horizontal object
reference. Press the top button three times, check the device's indicator
and verify real sensor reports. This guidance is not a measured calibration
state, a command, or an automation action; it sends no Zigbee traffic.

The remote calibration candidate is only tested as an offline SDK frame.
No live remote command or preference is exposed because the driver cannot
establish that a sleepy sensor will not execute it late after the reference
position changes. See §7 and H23 of [TECHNICAL_DOCUMENTATION.md](TECHNICAL_DOCUMENTATION.md).
