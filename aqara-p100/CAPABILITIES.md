# Aqara P100 capability registration

The comprehensive profile uses six account-level custom capabilities in the
existing `oceancircle09600` namespace. Their definitions and presentations
must be registered in the SmartThings developer organization before the Edge
driver is packaged or installed.

Confirm that the existing namespace is visible to the intended SmartThings
CLI account:

```sh
smartthings capabilities:namespaces
smartthings capabilities
./aqara-p100/scripts/register_capabilities.sh
```

The script explicitly creates under `--namespace oceancircle09600`; it does
not rely on whichever namespace the CLI would select by default. It creates
only missing capabilities and presentations. Existing definitions and
presentations are left unchanged; inspect their schemas, presentations and
consumers manually before any deliberate update.

These are account-level SmartThings resources, not files imported by an Edge
driver package. **Do not run the registration script against the D1 definitions
yet.** Step D2 extends `aqaraP100Configuration` with `configurationStatus`
and `retryPending`; the script deliberately does not overwrite existing
resources. Register once after the D2 schema is accepted, then package the
driver using the existing `aqara-p100/config.yml` project.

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
Account-level registration and SmartThings app presentation must be verified
before packaging; do not run the create-only registration script until the
final Step E capability schema is accepted.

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
