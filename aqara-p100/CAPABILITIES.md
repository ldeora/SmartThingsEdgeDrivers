# Aqara P100 capability registration

The comprehensive profile uses six account-level custom capabilities in the
existing `oceancircle09600` namespace. Their definitions and presentations
must be registered in the SmartThings developer organization before the Edge
driver is packaged or installed.

## G4a — one-time account registration and readback

The final Step E capability definitions and presentations are the registration
inputs, including the read-only physical calibration guidance and all seven
Configuration commands. Do not register an intermediate D1/D2 schema or
modify an existing account resource automatically. The six IDs and version 1
remain unchanged. Use the reviewed commit from this PR after merge.

On the maintainer's Linux host, from the repository root:

```sh
smartthings --version
smartthings capabilities:namespaces
./aqara-p100/scripts/register_capabilities.sh
./aqara-p100/scripts/register_capabilities.sh --verify-only
```

The script uses the maintainer's SmartThings CLI 1.10.2 syntax,
`--capability-version 1` for definition/presentation reads and presentation
creation, Python 3 and the fixed namespace `oceancircle09600`. On 2026-12-13,
the maintainer confirmed the syntax via CLI help, observed HTTP 403 on a
direct GET of the unregistered P100 Action capability, and successfully
listed 52 existing capabilities using `smartthings capabilities --namespace
oceancircle09600 -j`; no P100 ID was listed at that initial preflight.
After #339 merged (1c9573a), registration created and strictly verified
Action and AdvancedMeasurements, then created Configuration and stopped
on a command readback difference: SmartThings added `sensitive: false`
to each of its seven commands. No further creates were attempted. The
existing three definitions must be reused on the next run.

Before each definition, the script reads and validates the namespace
inventory JSON array. Only an absent ID in a successful inventory allows a
create; an existing ID without version 1 is an error. A failed/malformed
inventory, duplicate entries or wrong namespace stop registration. An
existing definition must be read back successfully; no GET failure permits
definition creation. The presentation inventory is not exposed by this
definition list, so presentation creation still requires an explicit HTTP
404 from its own GET, recognizing both CLI diagnostic formats. A 403 never
authorizes presentation creation. All creates are followed by strict
readback; a failure stops further creates. Verify-only never creates and
stops at the first absent resource. Run registration first on a fresh
account. Existing resources are never overwritten, deleted or silently
accepted when their contracts differ.

Readback compares the complete attributes and commands (including argument
schemas), name, ID, version and all authored presentation sections. Object
key order is irrelevant; array order and nested values are preserved.
Definition-level service metadata `status` may be present; `namespace`
may be present only with the exact owning namespace. `ephemeral`
may be absent or the literal JSON Boolean `false`, matching the checked-in
package definitions. True, numeric zero, null and other values are rejected.
The observed command-level `sensitive: false` service default is accepted
only for a reviewed definition command that does not specify sensitivity.
An explicit reviewed sensitivity must match exactly; true, numeric zero,
null, strings and other values are not normalized. Unknown commands,
other command fields, arguments and all presentation fields remain
strictly compared. No metadata exceptions apply to presentations. If the service normalizes
a contract in an unanticipated way, stop and inspect the bounded unified
diff (reviewed versus readback JSON, up to 80 diff lines per differing field)
rather than weakening the check or updating the resource blindly. Unknown
top-level keys are reported by name. A partial create can be resumed
using the same reviewed inputs; already matching resources are left alone.
Record the successful readback and the reviewed commit. Do not share CLI
tokens or raw authentication diagnostics.

### If the first registration run stops

- **Presentation lookup returns HTTP 403:** stop and retain the sanitized
  terminal output (no tokens or raw authentication diagnostics). All six
  definitions will already have been compared successfully if the script
  reaches the presentation phase. A partially registered account is safe
  to leave in that state; decide how to proceed with the maintainer and
  reviewer before any manual create. Never interpret 403 as absence.
- **Readback fails immediately after a successful create:** the service may
  need a short time to make the new resource visible. Wait briefly, then
  rerun the same reviewed registration command. Once a newly created
  definition appears in the namespace inventory, the script reads back and
  compares it without creating it again. A visible presentation is likewise
  read back and compared. If visibility is still uncertain, stop and inspect
  the account rather than repeatedly attempting creation. Do not delete or
  overwrite a resource to recover.
- **Contract comparison fails:** retain the printed diff for review before
  changing any comparison rule or registered resource.

The definition absence check assumes the CLI returns the complete namespace
inventory. The observed list contained 52 entries, with none of the six
P100 IDs. If a future list omits an existing ID, the create-only API request
should fail on the existing ID and the script stops; it does not fall back
to updating or deleting anything. Do not run registration concurrently
against the same IDs.

After successful comparison, package the exact reviewed candidate, assign
it only to the intended private P100 channel and install on the maintainer's
hub. This is part of G5 candidate assembly and completes G4a; no sensor is
needed. Packaging success alone does not establish exact schema equality
or app behavior. Do not assign to a public channel.

```sh
smartthings edge:drivers:package aqara-p100
```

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
unqualified.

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

Step E adds the default-off H34 reporting contingency. The separate contact
and action commands are eligible only if that target's native reports are
missing. An acknowledged or ZCL-failed result is final for that target, not
the other target. An interrupted or timed-out operation (including uncertain
local send after timeout) can be requested explicitly again, subject to the
130-second guard and another eligible wake; there is no automatic replay.
Each operation binds only the affected endpoint-1 cluster and configures
change-only reporting (minimum 0, maximum 0x0000). H34 consumes the same wake
budget as setting writes. Configuration shows both target outcomes; Diagnostics
retains Configure Reporting and Bind Response status, with unmatched Bind
Responses identified as such. It never runs automatically at pairing, restart
or driverSwitched.
Account-level registration and readback (G4a) must precede packaging;
real-device app presentation (G4b) is verified by the tester after pairing.

### Explicit diagnostic mode read and verbose diagnostics

Configuration's **Read device mode setting (diagnostic)** queues exactly one
manufacturer-specific read of endpoint 1 `FCC0/0116`. The request expires
after 60 seconds if no eligible wake is available. It shares the single
transaction and wake budget with ordinary writes and H34. A sent request
has a 10-second response window and a durable 130-second cooldown; no
automatic retry, polling or restart replay. A valid 3/5 read is a direct
observation of the device's configured mode, not proof of active physical
mode or verification of a write. As with spontaneous 0116 reports, a value
contrary to the declared or inferred mode latches a mode conflict and blocks
mode-dependent writes until the user confirms the actual mode again; matching
readback does not establish a new declaration. The Diagnostics view reports
the read outcome, including any conflict at the time of the read, unsupported
read status, timeout and interruption. Configuration shows the current mode
and conflict state. Request a read when no setting or H34 operation is pending,
since those operations take precedence.

The separate Boolean preference **Verbose protocol diagnostics** defaults
off. It only adds bounded protocol metadata to logcat, including attribute
IDs, types/statuses and TLV tag/type pairs; it neither changes a hardware
setting nor exposes payload values. It cannot authorize any send.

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
