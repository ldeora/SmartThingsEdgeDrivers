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
It deliberately does not expose a motion/acceleration capability because the
P100's static-false pairing and reliable clearing behavior are not qualified.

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
