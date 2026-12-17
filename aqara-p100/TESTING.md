# Aqara P100 — testing and evidence

## WP1a baseline and current test suites

Current specification: v0.1.32 (field-test corrections of 2026-12-17: Time-cluster reply, wake on any unsolicited sensor frame, automatic reset-prevention reply, key diagnostics in History; see "Field-test corrections (0.1.32)" below. Earlier: Steps A–E and pre-handover corrections #343/#344 are merged into `main`; merge commits `6314a1f` and `91d630f` both passed main-branch Lua fixture, pinned APIv22 SDK integration and documentation-link workflows. The earlier candidate `20c0ab2` is superseded; the replacement package from main `91d630f` has not yet been built. Persisted `doConfigure` commissioning cycles, distinct Bind sequences, send-now H34/mode read and first-occurrence unhandled-frame Diagnostics publication are included. P100 hardware behavior remains unqualified. H34 remains default-off, H23 live calibration blocked, and H35 supervised). Original v0.1.2
baseline merged in PR #324 (commit `e40d9664c7d13b6f298cd31373111bb563e789f1`);
WP1a foundation merged in #325. The source tree contains the comprehensive
driver/profile implementation. All six account-level custom capabilities and
presentations were registered and verified by the maintainer; the consolidated
read-only verifier passed at `f9a6a80`. Candidate `20c0ab2` was packaged,
assigned and installed as the earlier platform-validation build. It predates
#343/#344 and is superseded. Both PRs are now merged into `main` at
`91d630f`, and main-branch CI passed on both merge commits. The replacement
candidate still requires a fresh read-only capability verification, package
upload, private assignment and installation on the maintainer's hub before
mode-change qualification. No capability registration/update is needed.
The private alpha includes the complete write path; physical response
qualification is performed in the supervised H35 session, not as a pre-build
gate.

From the repository root:

```bash
bash aqara-p100/test/check.sh
```

Requires Bash, Lua 5.3, Python 3 and PyYAML (CI targets Lua 5.3.6 on Ubuntu 24.04).
The CI patch-version check is intentional; if the runner packages change,
review and update the pin rather than silently accepting a new runtime.
On Gentoo or other Linux distributions, use the installed Lua 5.3 executable
name, e.g. `LUA_BIN=lua bash aqara-p100/test/check.sh` if it is Lua 5.3.
The script rejects another Lua language version, prints the runtime version,
syntax-checks all Lua sources without executing them, validates the profile and
custom-capability contracts, and runs the fixture, protocol, engine,
explicit-preference, bounded-sender, diagnostics-redaction and
capability-projection and one-shot pairing-reporting suites.
No external Lua modules or hub are required. The GitHub workflow is scoped
to this project and its own workflow file, plus manual dispatch.

## Fixture contract

`test/fixtures/zigbee.lua` stores ordered records with a unique ID, evidence
classification, endpoint, cluster, hex bytes and byte count:

- **external**: published device-derived bytes with source URL, exact source
  location and retrieval date. The 37-byte `00F7` example comes from the
  original [Z2M issue #31503](https://github.com/Koenkk/zigbee2mqtt/issues/31503)
  body (Database entry, endpoint 1, manuSpecificLumi attribute 247), rechecked
  on 2026-12-12. It is the attribute value alone; no outer ZCL metadata is
  invented. The embedded bytes are preserved even if the issue is edited.
- **synthetic**: illustrative constructed frames from the specification;
  not captures, not SDK serialization evidence and not assertions of
  device support. Full ZCL header and command body are included, with
  endpoint/cluster outside the frame (APS metadata). Manufacturer metadata
  is explicitly false or a UInt16; reserved frame-control bits 5–7 are zero.
  The two synthetic Default Responses use disabled default responses;
  success to Write Attributes is intentionally unexpected, and the error
  example illustrates MALFORMED_COMMAND (0x80). Neither is evidence of a
  P100 response or a confirmed write.
- Future **hardware** fixtures must carry sanitized capture provenance:
  timestamp, firmware, hub/runtime, driver commit, experiment and known
  topology. Preserve original evidence separately where permitted. Do
  not publish device IDs, addresses, keys or other identifying metadata.
  If SDK exposes parsed values but not original bytes, label that clearly;
  do not reconstruct a frame and call it a capture. Extend the schema and
  validation explicitly when such fixtures arrive.

The fixture tests check hex validity, lengths, declared header metadata,
and selected exact byte invariants; they are not a protocol decoder.
The external tags 0D and 65 are hypotheses only. Tests of synthetic reset
frames do not authorize a response. No SmartThings driver functionality,
network operation or timing has been tested by these checks.

## SDK/runtime plan and limitations

The SONOFF Hydro precedent, `sonoff-hydro/scripts/test_alpha29_runtime.lua`
(blob `0b6ebc0f10634a501a4e353a489a6b4f14c1f2cd`), captures a driver
template using package.preload mocks and a fake device, then exercises
handlers and side effects. Its dependency-free approach is useful;
its permissive dynamically generated capability/utility stubs are
not suitable as evidence of actual SDK APIs. No Hydro code is imported.

Step C prioritizes the official [SmartThings Lua library releases](https://github.com/SmartThingsCommunity/SmartThingsEdgeDrivers/releases)
and [integration-test framework](https://developer.smartthings.com/docs/edge-device-drivers/integration_tests.html)
for real dispatch and encoding, with mock devices supplied by that framework.
Pin the exact library release and record the artifact digest. Narrow local mocks
may supplement coverage for unsupported operations and the passive no-send
invariant; they do not prove SDK behavior.
Record the exact SDK source/version, test command, library availability and
hub firmware/runtime before claiming SDK dispatch or serialization results.
The SDK is not vendored. Step C pins the official APIv22 0.63.x release in
SDK_PROVENANCE.md (tag commit 018bbf96e95a9a0e62159770b38564b98c1191c7;
asset SHA-256 ee99e8a0dbad5589860683b87bdd0a53ba46d70468d8d601d9e1a02fba6ff27d).
The scoped CI job downloads the asset, verifies the digest and executes the
SDK integration tests. A successful CI run is required before claiming SDK
qualification; the pure Lua suites remain distinct from SDK or hub qualification.

WP1a is intentionally small. Real handler/fixture tests follow in WP1,
production protocol tests in WP2. Implementation-relevant O12 provenance is
mandatory before external alpha distribution and closed with #337;
see [SOURCE_PROVENANCE.md](SOURCE_PROVENANCE.md). The 48-hour feasibility gate
is mandatory before public release, not before offline implementation (see
[DEVELOPMENT_PLAN.md](DEVELOPMENT_PLAN.md)). The SDK/diagnostic test-path portion
of O13 is exercised by green CI; neither this nor O12 closure qualifies hardware.


## Step C — real SDK adapter and passive lifecycle

The SDK test file is aqara-p100/src/test/test_p100_sdk.lua. It uses the official
integration_test framework and MockDevice, not a local replacement for
SmartThings SDK modules. The scoped GitHub workflow downloads the pinned
APIv22 library artifact, verifies its published SHA-256, sets LUA_PATH and
runs the test file from aqara-p100/src. The release is not copied into the repo.

Coverage includes:

- Real global handler dispatch for On/Off, Door Lock, Analog Input endpoint 2,
  Basic (including FFF0), and Lumi (including 00FC and 00F7).
- Handler registration for Report Attributes (0x0A), Read Attributes Response
  (0x01), Write Attributes Response (0x04) and Default Response (0x0B) on all
  five capture clusters, plus the SDK fallback for otherwise-unhandled ZCL
  cluster/command pairs.
- SDK parsing of ReportAttribute, ReadAttributeResponse,
  WriteAttributeResponse success-only global status and per-attribute error
  records, plus DefaultResponse.
- Response-sequence diagnostics retain the received sequence and request
  builder hint separately, including whether the two happen to match. This is
  diagnostic evidence only; the Step B engine does not use sequence equality
  for transaction matching. The remaining >130-second late-response ambiguity
  and required hardware duplicate-suppression check are documented below.
- Actual SDK Float32 decoding to a plain Lua number and OctetString telemetry
  delivery to the P100 TLV decoder.
- Manufacturer-specific read/write construction through the official
  cluster_base helpers, endpoint 1, manufacturer code 0x115F, ZCL command IDs,
  wire types/values, message field/length/pretty-print checks and the official
  test-only device:send path. Later steps connect only explicitly requested
  setting/diagnostic operations and the approved provisioning-cycle reporting setup.
- Implemented lifecycle contract: every delivered `doConfigure` checks the
  persisted commissioning record and attempts only the four operations not
  yet reserved. No fresh-add marker is used; rejoin can continue setup without
  another `added` event. Each operation is persisted before send and attempted
  at most once per cycle. Restart marks an in-flight reservation uncertain;
  only unattempted operations may continue on a later `doConfigure`. Once all
  four operations have been attempted and the 130-second response window has
  settled, a later `doConfigure` may begin a new cycle. The SDK test verifies
  rejoin without `added`, passive `driverSwitched`, persist-before-send,
  distinct Bind sequences and matched responses, interrupted-reservation
  handling, and the H34 guard. No setting writes are automatic. The real
  framework-delivered `driverSwitched` event preserves device identity and
  uses the metadata/profile path without radio traffic.
- Basic application/stack/hardware version, manufacturer/model, date code
  and software build ID capture.

The driver template registers global handlers for Basic, On/Off, Analog Input,
Door Lock and Lumi. Its lifecycle restores only durable snapshots and drops
ephemeral outstanding/wake state on restart. The alpha fingerprints are exact
Aqara and LUMI manufacturer aliases for lumi.vibration.agl002; the LUMI alias
is not evidence that such a unit exists. PR #344 adds the
SDK unhandled-message fallback for otherwise-unhandled cluster/command pairs;
it persists metadata-only counts and emits no sensor capability event or response; Diagnostics is republished only for the first occurrence of each distinct pair. Since 0.1.32 an unsolicited unhandled frame opens a wake for one queued setting.
On the first occurrence of each distinct cluster/command pair, the driver
publishes Diagnostics immediately so the pair and count appear in **Last
report**. Repeated frames update the persisted counter without repeated UI
publication for that pair. Raw SDK logcat remains the evidence for the received
frame itself. PR #330 adds the comprehensive profile and
read-only event projection. Step D2 adds nine explicit preference controls,
the Configuration status/retry command and the complete bounded sender for
the private alpha. Writes are controlled by non-writing preference sentinels
and explicit changes, not a master switch. H35 is the supervised first
physical write in the tester session, not a pre-build gate. The diagnostic FCC0/0116 read is an explicit send-now liveness probe with
a 10-second response window and 130-second guard; it does not wait for an
unsolicited application frame or consume a wake opportunity.

## Step D1 — comprehensive profile and read-only capability projection

PR #330 adds `profiles/aqara-p100-comprehensive.yml`, six custom capability
definitions and presentations, and the account-level registration guide.
The static validator parses the profile and fingerprint YAML, checks all
profile capability references, validates the JSON definitions/presentations,
enforces SDK-supported detail-view `list` layouts, requires the opt-in
native acceleration capability with a default-off preference, and rejects
motion, threeAxis, switch or lock capabilities. It also checks that
contactSensor is first in the profile so the generated device card prioritizes
the contact state.

The dependency-free `test/test_events_adapter.lua` suite supplies callable
capability constructors and a profile-aware mock device. It verifies:

- Battery percentage, millivolt-to-volt conversion and contact state mapping.
- Triple tap as both an exact-action custom event and a standard Button event,
  with `state_change = true` preserved for repeated momentary actions.
- Orientation, posture and provisional advanced measurement projections.
- Mode/evidence and diagnostic summary publication without fabricated sensor
  defaults.

The official APIv22 SDK integration test loads all six package capability
definitions with `test.add_package_capability`, seeds their actual schemas in
`integration_test.mock_capability_channel`, and validates emitted custom
events through the SDK's real capability channel. It exercises the real
framework `driverSwitched` and `infoChanged` lifecycle dispatch, exactly one
profile-migration request, post-migration Button/mode/diagnostic publication,
and the actual `confirmOperatingMode` command dispatcher. It also checks
same-value confirmation state changes, rejection recovery, bounded migration
retry and the absence of Zigbee sends. Account-level registration/readback
and private driver installation require maintainer verification (G4a).
Actual SmartThings app presentation requires the tester's physical P100 (G4b).

D1 itself was read-only. Step D2 adds dependency-free tests for preference
normalization, missing-old-value safety, corrected report-interval recovery,
visible rejection status, preserve cancellation, retryPending, stale timeout
callbacks, persist-before-send ordering, timer/send/persistence failures,
timeout and later-wake retry behavior, response diagnostics and
explicit-intent-only sending without a master write switch. The official
APIv22 SDK integration test also exercises the real retryPending dispatcher.
These tests do not establish app preference rendering, account-level
capability registration, or physical hardware behavior.

Immediately after pairing, the tester should open Configuration and use
`Confirm existing operating mode (local only)` to declare the sensor's
actual current mode. This is local commissioning evidence; it sends no
Zigbee write. Without a declaration, the driver may infer mode from live
reports, but a contrary frame can latch a conflict and suppress
mode-dependent events. Orientation may not appear until declaration or the
first qualifying action report.

Door/window type and the five detection settings remain waiting until that
local declaration exists. After any hardware mode-change request has settled
(acknowledged, failed or cancelled after a possible send), mode-dependent
events remain suppressed. The app must show `transition` and a Configuration
status instruction: physically recalibrate in the new mode, then use
`Confirm existing operating mode (local only)` for the actual current mode.
If a mode write never receives a response, set `Change device operating mode`
back to `Preserve (no write)`, then confirm the actual current mode. Do not
blindly assume that an acknowledgment proves the active mode. Confirmation
does not send another Zigbee write.

The main contact tile intentionally remains empty in object mode. Battery
percentage and voltage appear only after the first valid 00F7 telemetry
report, so they may initially be blank. After a hub restart, a mode known
only by live inference resets to `unknown` until the next qualifying report;
this is expected and may appear in History.

### Provisioning-cycle reporting setup (AD-05)

Every delivered `doConfigure` checks the persisted commissioning record and
attempts only operations not yet reserved. A fresh pairing therefore sends
four operations: Bind and change-only Configure Reporting for endpoint-1
On/Off `0006/0000` (Contact) and Door Lock `0101/0055` (Action), minimum 0 /
maximum 0. The two Bind requests use distinct explicit ZDO sequences. These
are reporting configuration requests, not sensor-setting writes.

Repeated `doConfigure` during the active cycle does not replay a reserved
operation. Startup, restart, driver update and `driverSwitched` alone do not
send. After all four operations have been attempted and the 130-second
response window has settled, a later `doConfigure` may start a new cycle,
which supports a factory-reset sensor retaining its SmartThings device card.
Record Bind and Configure Reporting responses separately; Bind is shown as
matched only when the returned ZDO sequence matches. Silence or an unmatched
response is inconclusive. The H34 guard starts at commissioning and prevents
a delayed response from being mistaken for an explicit H34 response.

Before attributing a missing report to the driver, isolate the Zigbee route.
Simply moving a sleeping end device closer usually does not change its parent
router. First, with the original driver, delete the sensor from SmartThings
and pair it again directly beside the hub. Run the same physical checks. If
reports now arrive, the previous route is the leading explanation; record
that result and do not proceed to the automatic configuration test without
maintainer agreement. If reports still do not arrive, install the integrated private alpha
candidate built from main `91d630f`, delete the sensor again, and pair it
beside the hub with logcat already running. A driver update on an already-paired device does not execute
`doConfigure`, so it does not exercise AD-05.

After fresh pairing with the new build, confirm the actual mode locally.
Record any event that appears before physical stimulus (an initial report can
arrive immediately after Configure Reporting). H07 requires exactly one
event for one physical stimulus and two events for two identical consecutive
actions; check both duplicates and lost repeats.

### Explicit H34 reporting experiment

H34 remains default-off. Use Configuration to send the contact or action
reporting experiment only when that target still lacks native reports. Tap
the command and press the sensor button within 2–3 seconds so the sleeping
device has an opportunity to receive the indirect frame. H34 sends Bind and
Configure Reporting immediately and does not consume an unsolicited wake
budget. Record the Bind Response (ZDO-sequence correlation), Configure
Reporting Response (endpoint/cluster correlation) and subsequent physical
reports. A response proves delivery; silence is inconclusive. Because the
operations are idempotent, an explicit repeat is allowed after the
130-second guard, including after a previous acknowledged or ZCL-failed
result. No automatic retry or replay occurs.

The diagnostic FCC0/0116 mode read is also send-now. Tap the command and
press the button within 2–3 seconds. A matching response, including a ZCL
error, proves the request reached the sensor; silence is inconclusive because
read support is unqualified. A valid 3/5 read is direct evidence of the
configured mode, not proof of active physical mode. If it contradicts the
declared or inferred mode, Configuration shows a conflict and mode-dependent
settings remain blocked until the actual physical mode is confirmed locally.
Do not blindly confirm the returned value. The read is diagnostic only and
does not emit an application event.

The optional verboseDiagnostics preference adds our own bounded classification;
it is not needed for raw logcat. The SDK independently logs received Zigbee
frames with full pretty-printed payload and LQI/RSSI. Use
`smartthings edge:drivers:logcat <driver-id>` or `--all`. Raw captures
can contain payloads and short network addresses; share them privately and
sanitize before publication. The Diagnostics fallback counts unhandled
cluster/command pairs and emits no event or response; since 0.1.32 an
unsolicited one opens a wake for one queued setting.
No Diagnostics entry does not prove no frame arrived.

For H09, enable Experimental acceleration state only after the passive and
supervised configuration phases, in object mode (declared or inferred from
live object-mode reports). Explicit declaration is not required for
acceleration monitoring: a first accepted movement can establish the mode
inference and activate acceleration. Exercise movement followed by genuine
static true. The native acceleration state should become active
then inactive, without changing exact action events. Repeat the movement
while active and static while inactive, exercise vibration, orientation,
fall and triple tap separately, and record static false without treating it
as movement. Check the Diagnostics pairing status and active-since UTC
timestamp; repeated movement must not reset that timestamp. Genuine static
true or pair invalidation clears it. If static true never arrives, do not
synthesize clearing: record the failure and timestamp, disable the
experiment and use exact actions instead. On restart, explicit mode
confirmation, disablement or mode changes, the previous binary state may
remain cached in the app; the diagnostic status warns when it is stale and
a fresh pair is required. No extra radio send is expected. Test Routines
for H25 only while fresh pairing is qualified; turn the experiment off if
unreliable. Run H33 as the final idle soak in the tester's intended normal
configuration. Keep acceleration enabled if H09/H25 passed and it is
intended for use in the kept object mode; otherwise leave it disabled.
Record its preference and starting native/diagnostic state. If enabled,
zero unstimulated native acceleration transitions are required in addition
to the existing zero action/Button requirement. Record any such transition
as H33 FAIL; no stimulus or setting changes during the soak.

For H05/H18, use the Configuration view's read-only physical calibration
guidance. Confirm the intended operating mode and finish any mode-changing
write before calibration. With the sensor stationary, close the door/window
fully in door/window mode, or choose the intended stable vertical/horizontal
object reference (face-up on a level surface for the bench test). Quickly
press the top button three times. The manufacturer's manual describes nine
rapid blue flashes followed by two seconds lit; record the actual indicator
and exercise the device to verify its reports. Do not confuse the calibration
button presses with an object triple-tap action. Recalibrate after mode
changes or remounting as necessary.

Remote calibration is not available in the alpha. H23 live transmission is
BLOCKED, not a missing tester task: the SDK candidate frame is verified
offline but the downstream delivery lifetime is unqualified. Do not try to
send 0270 through another utility during this session. The guide and
capability presentation must not suggest remote calibration, an automatic
calibration, or a successful calibration state from a write acknowledgment.
The app guidance is an instruction only. Check it after initial pairing,
profile update and restart; it must not generate Zigbee sends. No preference,
command or Routine action may initiate remote calibration.

For H32 since 0.1.32, the driver answers each exact live FFF0 request
automatically (one reply per 130-second guard). Record **Reset-prevention**
status from History: count, times, "(automatic reply)", acknowledgment/error/
timeout, and whether the sensor stays joined over the following days. The
supervised procedure below still applies for a deliberate maintainer-armed
reply. Do not press the arm command during the passive baseline or H35. If Diagnostics reports a matching Basic FFF0 request, record its
count, last two distinct arrival timestamps (UTC), observed interval,
firmware and sanitized metadata. Observe the request cadence passively; a
single interval is not evidence of a fixed schedule. Do not induce a reset
or leave to create a request. Only if the maintainer approves an actual
intervention, while no other transactions/settings/H34 are pending, press
**H32: arm one reset-prevention reply (supervised)** shortly before the next
expected request if repeated passive observations establish a cadence. No
radio send occurs at the button press. The next fresh matching request
within 120 seconds may receive exactly one fixed reply, using the shared
wake slot. If the arm expires without transmission, it can be explicitly
re-armed immediately; no late-response guard applies to an unsent expiry.
If the cadence is unpredictable, record that limitation rather than provoke
a request or repeatedly arm indefinitely. Cancel the unsent arm if needed;
a possible transmission cannot be cancelled. Record acknowledgment/error/
timeout, successful Default Response (generic evidence only, not a write
acknowledgment), unmatched responses and observed behavior. If only a
successful Default Response arrives, the original 10-second deadline
still applies and timeout is recorded with that evidence. ACK alone does
not demonstrate reset prevention. Do not re-arm automatically, do not test
network leave while armed, and leave the experiment disarmed for H33. If
no exact passive request occurs, mark the intervention NOT APPLICABLE.
There is no FCC0/00FC intervention.


## Field-test corrections (0.1.32)

Automated coverage (both suites green on 2026-12-17: `test/check.sh`, pinned
APIv22 SDK integration 6 of 6):

- `test/test_time_server.lua`: Time values (UTCTime since 2000, zero
  offsets, LocalTime), unsupported status for other attributes, no reply for
  an unset clock, empty or oversized request; the unsolicited-frame rule.
- `test/test_sender.lua`: Time read answered with the request's sequence and
  followed by one queued setting on the same wake; manufacturer-specific
  Time read goes to the fallback; unsolicited unhandled frame and an
  unrecognized report each release one queued setting; a Default Response
  never does; automatic reset reply, its 130-second guard, withdrawal when
  the slot is busy, and the unchanged supervised path.
- `test/test_join_reporting.lua`, `test/test_reporting_experiment.lua`:
  Configure Reporting responses with manufacturer code `0x115F` match; a
  foreign code does not.
- `test/test_events_adapter.lua`: key diagnostics visible in History, the
  rest hidden; **Last report** picks the newest of report, Time request and
  unhandled message.
- `src/test/test_p100_sdk.lua`: byte-exact Time reply through the real SDK
  dispatcher (`18 <seq> 01`, records in request order, `0x86` for
  unsupported); automatic FFF0 reply on a real SDK report.

Hardware checks for the next tester session (results go in the test log):

1. After pairing, History shows **Last report: "Time request from sensor:
   answered …"**. If it never appears, the sensor did not send a Time read
   to the driver on this hub.
2. Door/window: open and close normally three times; then tap the door and
   open it. Record which events arrive.
3. Change one setting (for example door/window type), then press the sensor
   button once. History should show **Last write status** with
   `acknowledged`. That proves the hub can reach the sensor.
4. Next day: is the device still online, and did new Time requests arrive?

## G4 — account contracts and real-device app acceptance

**G4a (maintainer): COMPLETE for candidate `20c0ab2` on 2026-12-13.**
The six version-1 definitions and six presentations were read back and
matched the checked-in contracts; the consolidated read-only verifier passed
at `f9a6a80`. Driver `8441c143-f9be-4fd8-aaff-a78d9ab801b6` was uploaded,
assigned to `ARoedl SmartThings Edge Drivers` and installed on hub
`bccf8932-54cb-41f3-b047-813733182069`. PRs #343/#344 change driver source but not the six capability schemas or
presentations. The old `20c0ab2` candidate is superseded; rerun the read-only
verifier on current main and package/install the replacement candidate before
mode-change qualification. No capability registration needs to be repeated.
No P100, app screenshot or virtual device is required for G4a.

**G4b (tester, first session after pairing):** inspect the real device's
custom detail views and eleven preferences; check preserve/default-off
values and lack of fabricated readings. Confirm the actual existing operating
mode locally and check the selector settles; inspect available Action and
Configuration Routine conditions (no Configuration Routine actions).
Check the contact card after a native contact event and other attributes
when their real reports arrive. Capture useful screenshots of available
states or rendering problems. Check the configuration command controls as
part of their respective functional cases; do not arm H32, request H34,
queue writes or enable experiments solely to test rendering. Keep H35 as
the first supervised setting write. Missing hardware evidence is pending,
not PASS. Continue unaffected checks if a presentation fails; stop any
operation whose safety depends on a missing or ambiguous control. Diagnose
presentation caching/version behavior separately if needed. No virtual device
or simulated screenshot; G4b cannot block initial private distribution.

## G6 — Tester handover

The German commissioning guide is [TESTER_GUIDE_DE.md](TESTER_GUIDE_DE.md);
it has been reconciled with the merged #343/#344 commissioning-cycle behavior.
The single H01–H35 acceptance matrix (including H33 and the supervised H35
first write) is in §13 of [TECHNICAL_DOCUMENTATION.md](TECHNICAL_DOCUMENTATION.md);
this document contains the detailed execution guidance. G6 handover is not
complete until the corrected guide and checklist are sent with the replacement
candidate's exact driver version/channel and installation instructions. Do
not ask the tester to change hardware preferences or run H32/H34/experimental
controls solely to check presentation; arrange H35 as a supervised session.

All six custom capability definitions and presentations are already
registered and verified. The historical registration script is now
read-only; it never creates, updates or deletes account resources.

The pinned APIv22 runtime's cluster_base builder returns a sendable ZCL
message object exposing get_fields, get_length and pretty_print. Although the
public message documentation describes serialize as a common interface, the
returned runtime object does not expose a :serialize() method. The integration
test therefore verifies the official device:send path and message fields/
length, not a local serializer or a byte-for-byte serialization round trip.
The CI wrapper parses the integration_test runner's final Passed N of N
tests summary and fails closed; the SDK Lua runner can otherwise exit zero
while reporting failed cases. The pinned SDK CI run 49034224387 passed both
lua-fixtures and sdk-integration on commit f9405f0, so the SDK test results
are verified against the recorded artifact. It does not exercise a physical hub or P100.

## Hardware qualification

The authoritative acceptance matrix and gates are in
[TECHNICAL_DOCUMENTATION.md](TECHNICAL_DOCUMENTATION.md), sections 10–14.
No H01–H32 result is recorded as passed here. Record PASS, FAIL, BLOCKED
or NOT APPLICABLE with supporting evidence, not assumed results.

## External alpha step A — pure protocol checks

The same runner now executes `test/test_protocol.lua`: complete published TLV,
malformed/unsupported/truncated payloads, null and conflicting duplicate tags,
exact battery fields, integer and Boolean configuration types, all nine wire
attribute contracts and mode applicability. Parser resource cap is 512 bytes;
wide integers, floats and additional fixed-width ZCL time/ID/address/key types
are retained as raw bytes unless explicitly decoded. Invalid Boolean values
with intact framing are flagged without discarding independent valid battery
fields; truncated or ambiguous frames still cannot update battery. Never log
raw address or key values. Numeric inputs are normalized to integer subtypes.
The suite contains 21 protocol cases in addition to the 19 fixture cases.
No SDK serialization, capability emission or physical behavior is tested here.

## External alpha step B — pure behavior and transactions

`test/test_engine.lua` adds 40 cases to the existing 19 fixture and 21
protocol cases. The pure modules consume explicitly decoded records, not
SDK data structures, and emit semantic descriptors, not SmartThings events.
The record adapter must supply endpoint, cluster, command, direction,
manufacturer (false when absent), attribute/type/value, and successful
read status. The Step B engine no longer treats the builder's ZCL sequence
value as response identity. It correlates the single outstanding write by
endpoint, cluster, response command (Write Attributes Response) or Default
Response original command (`0x02`), manufacturer code (or the explicit
manufacturer-flag-absent case), and response timeout window. A per-attribute
error must identify the exact written attribute; a success-only response is
unambiguous because only one write can be outstanding. Missing manufacturer
metadata and a different manufacturer code cannot correlate.

The durable response-signature guard is keyed by endpoint/cluster/manufacturer,
so it holds back all setting writes for this device, not only the setting that
timed out. It is installed at reservation for 130 seconds and is cleared early
by a valid correlated response. It survives timeout, uncertain local send,
restart and clock rollback. Attempt numbers prevent stale local send-failure
callbacks from settling a newer attempt. The builder sequence hint and
received response sequence are retained separately as diagnostic evidence;
neither is used for transaction matching.

The remaining ambiguity is a response delivered more than 130 seconds after
its original write, after the guard has expired, while a later write with the
same signature is outstanding. Without a verified on-air sequence or another
lower-layer token, that response cannot be distinguished from the newer
write's response. Zigbee APS duplicate suppression is expected to discard
duplicate frames, but this must be checked on a physical hub/P100.
The complete bounded sender ships in the private alpha; H35 is the supervised
first physical write, not a pre-build gate. If H35 observes duplicate or
ambiguous delivery, stop further configuration changes and preserve the
evidence until correlation behavior has been reviewed. This is not hardware
qualification or public-distribution approval.
Only global report/read-response records are passed to this classifier. The
SDK's actual Float32 and octet-string representations are exercised by the
Step C SDK integration test; its final PR-head CI passed in run 49034938219
on commit 5471da7.

- Native contact polarity, all action codes, report-only momentary events,
  repeated state_change, static true/false, orientation and posture.
- All six provisional external-converter measurements, finite angles,
  valid durations and units; no XYZ or derived angles.
- Separate direct mode observation, provisional inference, declaration,
  conflict latch and mode-change transition. For this conservative initial
  alpha, a contrary live report invalidates inference but is diagnostic-only
  for declared mode, preserving compatible events; a contrary direct mode
  observation still invalidates the declaration. An unsent request leaves
  monitoring intact; once a mode write is reserved, explicitly recommission
  after it settles or is cancelled. Stale reports or acknowledgment are not
  active-mode proof. Declaration is local only, not a hardware write.
  Mode-dependent settings require explicit declaration; report-based inference
  alone permits relevant events, not writes or profile migration.
- Per-device intent, supersession, preserve, bounded retry, metadata-based
  response matching and late-response signature guard, unexpected Default
  Response success, independent trusted
  readback, local send errors, stale transaction, restart and clock guards.

`engine.lua` is the integration boundary. Start with `engine.new(saved)`
where saved is a trusted snapshot from this driver, not external input.
Persist `engine.snapshot` after intent, reservation, response, timeout,
observation or commissioning changes. No live outstanding transaction or
wake opportunity is restored. The adapter supplies a durable clock in
seconds. Small backward jumps (up to 10 s) defer sends; larger rollbacks
discard live correlation and the wake window, preserve attempt counts,
rebase retained response-signature guards to now + 130 s and record a diagnostic.
Wait for a distinct wake before resuming; persist the rebased snapshot.
The implemented response-signature guard is keyed by endpoint/cluster/
manufacturer and holds back every setting write for the device. It lasts
130 seconds from reservation, clears early after a valid correlated response,
and is retained across timeout, uncertain send, restart and clock rollback.
The remaining hardware check is APS duplicate suppression and very-late
response delivery after the guard expires.
The provisional defaults are a 3 s inter-frame gap, 2 s opportunity window,
10 s response timeout, 120 s additional late-response guard and four
possible transmissions per explicit idempotent request. These are bounded
engineering defaults, not measured P100 timings.

When Step D/E connects the delivery path: the third return of `engine.ingest` is wake eligibility. Aggregate
across records and call wake once per eligible unsolicited application frame,
not on write responses, read responses or individual attributes. Malformed
telemetry and unrecognized records are excluded. `engine.status` returns the
transaction status plus the waiting reason for pending settings, including
missing/mismatched mode declaration. Obtain the next candidate, build the SDK
frame, retain its header sequence only as diagnostic evidence, reserve using
the corrected metadata-based response policy, then persist successfully
**before** sending exactly once. If persistence fails, do not send. Schedule a bounded timeout callback in the
adapter; a timeout does not trigger an immediate resend. A later distinct
eligible wake after the 130-second response-signature guard, or an explicit
retry, is required. Local send failure is uncertain,
counts against budget, and must refer to the exact sent reservation.
No automatic startup writes, burst chaining, batching or calibration in
this pure engine. The official SDK integration tests cover response parsing;
physical hub/P100 qualification must check APS duplicate suppression and
very-late response delivery. ZCL sequence values remain diagnostic evidence,
not transaction identity. Explicitly absent manufacturer flag (false) can
correlate with otherwise exact metadata; record the unflagged response.
Unavailable metadata (nil) or wrong manufacturer cannot correlate.
Malformed command (0x80) and unsupported manufacturer-specific global
command (0x84) are terminal; retries cannot correct them. Step C's official SDK integration test verifies the success-only
Write Attributes Response representation; physical response timing and
duplicate suppression remain hardware qualification items.
Only explicitly correlated fresh observations may be marked trusted by the
adapter; a matching passive observation preserves existing verification,
but cannot establish it. Basic firmware identification (application, stack and hardware version,
date code and software build ID) is implemented in Step C diagnostics only
for Basic attributes the sensor sends on its own; the driver never reads the
Basic cluster. If these fields remain empty, record the sensor firmware from
another source, for example Aqara Home before switching the sensor to Zigbee.
No real device or hub timing has been exercised in this Step C offline evidence.
Subsequent account registration/readback and package installation are recorded
separately in this document and CAPABILITIES.md.

The Step C diagnostic formatter redacts opaque TLV IEEE address and key
records by **type** (0xF0/0xF1), not tag, and does not export raw enclosing
payloads or unparsed tails. test/test_diagnostics.lua verifies that neither
the raw bytes nor their hexadecimal representation appears in formatted output.
The classifier remains detection-only. The separately reviewed H32
experiment can answer an exact fresh request only while explicitly armed.
Its control is a one-shot command, not a persistent preference.
