# Aqara Multi-State Sensor P100 — Edge Driver Technical Specification

**Version:** 0.1.32 | **Date:** 2026-12-17 | **Status:** Steps A–E and pre-handover corrections #343/#344 are merged into `main` (merge commits `6314a1f` and `91d630f`). Version 0.1.32 adds the field-test corrections in §4.4 (Time-cluster reply, wake on any unsolicited sensor frame, automatic reset-prevention reply, key diagnostics in History); they are not yet hardware-tested. Main-branch Lua fixture, pinned APIv22 SDK integration and documentation-link workflows passed for both merges. The earlier `20c0ab2` package is superseded; replacement candidate packaging from `91d630f` is pending. AD-05 uses persisted `doConfigure` commissioning cycles, unique Bind sequences, send-now H34/mode read and first-occurrence unhandled-traffic Diagnostics publication. P100 hardware qualification remains pending. H34 stays default-off and H35 remains supervised.

**Target:** SmartThings Zigbee Edge (Lua); `lumi.vibration.agl002`

**Scope:** Protocol, architecture, reuse, diagnostic driver, implementation and qualification. Step D1 provides the comprehensive profile and read-only event projection. Step D2 adds nine non-writing-by-default hardware preferences, explicit retry/status controls, visible write-response diagnostics and a bounded wake-aware sender. All six custom capability definitions and presentations are registered and read-back verified; the earlier candidate `20c0ab2` was packaged, assigned to the private alpha channel and installed on a hub, but it predates #343/#344 and is superseded. Both PRs are now merged to `main`; the replacement candidate from `91d630f` still needs fresh read-only account verification, packaging and maintainer-hub installation. PR #344 implements the approved persisted `doConfigure` commissioning-cycle Bind and change-only reporting policy for On/Off and Door Lock, unique Bind sequences, send-now diagnostic operations and first-occurrence unhandled-frame Diagnostics updates. It changes no capability schema or setting-write protocol. The implementation is not P100 hardware qualification. H34 remains default-off; H35 supervises the first physical setting write.

## 1. Purpose and approved decisions

Create a dedicated, local SmartThings integration for the Aqara P100, supporting both native monitoring modes and the largest useful, verified feature set. Use the sensor's own algorithms, not reconstructed contact or orientation estimates. No external service, Aqara bridge, MQTT broker or child device is required for the proposed Zigbee integration.

The maintainer agreed to these four architectural principles on 2026-12-12 and AD-05 on 2026-12-13:

- **AD-01:** Dedicated Edge driver with an exact model fingerprint.
- **AD-02:** Standard SmartThings capabilities first; custom capabilities only when standard semantics do not match.
- **AD-03:** Two mode-specific production profiles, subject to migration and Routine continuity qualification. A comprehensive initial profile is also the stable fallback if migration is unsuitable; a separate neutral profile is unnecessary. This refinement preserves the two preferred mode-specific production profiles.
- **AD-04 (revised sequencing):** Hardware and network characterization before public release or stable support claims. The maintainer has no local P100 and requests a feature-complete best-effort initial external alpha. Reviewed, tested offline implementation may precede hardware characterization. [DEVELOPMENT_PLAN.md](DEVELOPMENT_PLAN.md) defines the alpha gates, provisional feature policy and integrated diagnostic strategy.
- **AD-05 (approved 2026-12-13; implementation policy confirmed 2026-12-14):** Every `doConfigure` checks the durable commissioning record and attempts only operations not yet reserved: Bind and change-only Configure Reporting for endpoint-1 On/Off (`0x0006`) and Door Lock (`0x0101`). No fresh-add marker is used, so a provisioning callback on rejoin can continue setup even without a new `added` event. Each operation is persisted before send and attempted at most once in the active cycle. The two Bind requests receive distinct explicit ZDO sequences. After all four operations have been attempted and the 130-second response window has settled, a later `doConfigure` may start a new cycle, supporting a factory-reset sensor that retains its SmartThings device identity. `init`, restart, driver update and `driverSwitched` alone remain radio-passive. This is not a setting write; H34 remains explicit and send-now.

This revision additionally proposes non-destructive initialization, strict separation of configuration intent from confirmed hardware state, event/read-response separation and no synthetic XYZ values. Advanced firmware features are in initial investigation scope, not automatically deferred to another release.

### 1.1 Evidence terminology

| Marker | Meaning |
|---|---|
| U | Supported by upstream converter source or its documented public interface. |
| H | Observed by external hardware testers or in published device captures. |
| X | External converter/quirk or exploratory finding; not equivalent to upstream or SmartThings qualification. |
| R | Directly inspected previous driver source from supplied archives. |
| P | Proposed design or acceptance policy, not an observed device fact. |
| ST | Verified on SmartThings hardware by a named/traceable maintainer or external tester, with recorded build, sensor firmware, hub and evidence. No such results yet in this revision. |

A source can qualify several markers. No feature is considered SmartThings-qualified merely because it works in another Zigbee stack. Source links are in §14. S3/S11 and S4 now have checked commit pins. Before implementing a protocol fact, record its applicable immutable source or preserved observation. The implementation-relevant O12 source, SDK and provenance audit is recorded in [SOURCE_PROVENANCE.md](SOURCE_PROVENANCE.md) and accepted for closure by PR #337 on merge. Remaining research leads cannot be treated as established facts. No moving branch is a normative immutable reference.

## 2. Device and commissioning

| Property | Research baseline |
|---|---|
| Product | Aqara Multi-State Sensor P100 |
| Retail identifiers | DWZTCGQ11LM (Z2M); VB-S03E standalone / VB-S03D kit (regional packaging) |
| Manufacturer string | `Aqara` in the S2 interview; the alpha also matches an exact `LUMI` alias pending H01 hardware evidence |
| Zigbee model | `lumi.vibration.agl002` |
| Manufacturer ID | `0x115F` (4447) |
| Power | CR2450 battery; sleepy end device |
| Form factor | Approximately 45 × 31 × 13 mm |
| Protocol | Zigbee or Matter over Thread; Bluetooth used for setup |
| Sensing | Accelerometer, gyroscope, geomagnetic sensing; firmware-derived states |

Evidence: [S1], [S2], [S3], [S8]. The S2 interview reports `Aqara`. Alpha exception (0.1.27): the package also matches `LUMI/lumi.vibration.agl002` with the same exact model and profile, so a unit reporting `LUMI` can still select the private alpha. This defensive alias is not evidence that such units exist. Record the actual manufacturer string in H01 and remove the alias before public distribution if no `LUMI` unit is observed.

Commissioning (U/H, S1): Switch to Zigbee in Aqara Home via Bluetooth if necessary; no Aqara hub is required for the protocol switch according to Z2M. Open SmartThings pairing and hold the physical sensor button for approximately five seconds until the LED blinks. Verify actual pairing instructions and LED behavior on our sample.

Modes are mutually exclusive. Door/window mode detects rotational opening relative to a calibrated baseline; pure sliding motion without rotation is outside the reliable contact use case. Object mode reports events and orientation. For physical calibration: keep the sensor stationary at the intended reference posture, with the door/window completely closed in door/window mode; in object mode use a stable vertical or horizontal reference appropriate to the intended use (face-up on a level surface for a repeatable bench test). Press the top physical button three times and verify the indicator and actual reports. Recalibrate after remounting or mode changes as necessary. The official P100 user manual [S8a] describes stationary vertical/horizontal calibration and a closed door/window reference. Do not equate this button gesture with the object triple-tap event.

## 3. Zigbee fingerprint and topology

Published interview [S2] (H): endpoint profile `0x0104`, device ID `0x0402` on both endpoints; application version 21, stack version 27, hardware version 1, date code `20260206`. The device identifies as an end device. Receiver-on-when-idle and descriptor details must be captured on SmartThings.

| Endpoint | Server/input clusters | Client/output clusters |
|---|---|---|
| 1 | `0000` Basic, `0003` Identify, `0006` On/Off, `000C` Analog Input, `0101` Door Lock, `FCC0` Lumi | `000A` Time, `0019` OTA |
| 2 | `000C` Analog Input | None in observed interview |

Hexadecimal cluster IDs. No IAS Zone, Power Configuration or Poll Control cluster was advertised in this interview. Device ID alone does not establish IAS support. Endpoint 2 is diagnostic-only until evidence justifies another use.

Proposed alpha/production fingerprint (P; use the same dedicated package identity through alpha and later promotion, with private distribution until qualified):

```yaml
zigbeeManufacturer:
  - id: Aqara/lumi.vibration.agl002
    deviceLabel: Aqara Multi-State Sensor P100
    manufacturer: Aqara
    model: lumi.vibration.agl002
    deviceProfileName: aqara-p100-comprehensive
  - id: LUMI/lumi.vibration.agl002  # alpha-only defensive alias (§2)
    deviceLabel: Aqara Multi-State Sensor P100
    manufacturer: LUMI
    model: lumi.vibration.agl002
    deviceProfileName: aqara-p100-comprehensive
```

The comprehensive profile serves both initial discovery and permanent fallback. It is not a third hardware mode. It exposes the qualified union of capabilities without inventing state, with explicit mode relevance and commissioning guidance. Mode-specific migration is optional when mode evidence and platform qualification justify it (§8). Exact profile identifiers and package key are subject to review. Do not add generic fingerprints, lock or switch controls. Register explicit handlers rather than default handlers that could produce unwanted events or configuration traffic.

## 4. Configuration protocol

All rows use endpoint 1, cluster `0xFCC0`, manufacturer-specific global Write Attributes with manufacturer code `0x115F`. Wire types below are normative for the proposed encoder, based on [S3], corroborated by [S5]. Use typed values, not strings or guessed Enum types. Validate input, do not silently clamp or replace invalid values.

| Preference (working ID) | Attribute | Wire type | Permitted values | Applicability |
|---|---|---|---|---|
| `deviceMode` | `0x0116` | UInt8 `0x20` | 3 door/window; 5 object | Both |
| `doorWindowType` | `0x01EB` | UInt8 `0x20` | 1 casement; 2 hopper; 3 composite; 4 hinged door | Door/window |
| `sensitivity` | `0x010C` | UInt8 `0x20` | 1–10 inclusive | Confirm both modes |
| `reportInterval` | `0x01EC` | UInt32 `0x23` | 5–300 seconds, integer | Confirm both modes; affects polling |
| `orientationDetection` | `0x01F0` | Boolean `0x10` | false/true (0/1) | Object |
| `movementDetection` | `0x01ED` | Boolean `0x10` | false/true (0/1) | Object |
| `fallDetection` | `0x01D8` | Boolean `0x10` | false/true (0/1) | Object |
| `vibrationDetection` | `0x0107` | Boolean `0x10` | false/true (0/1) | Object |
| `tripleTapDetection` | `0x01EF` | Boolean `0x10` | false/true (0/1) | Object |

All nine are upstream STATE_SET, not STATE_GET_SET. Some captured interviews include values, whereas the external quirk describes write-only behavior for certain settings. Treat read support as unknown per attribute and firmware; never require readback for all writes. The upstream detection toggles explicitly call out a physical button press. Determine whether it is needed for delivery, application or both.

Example logical ZCL write for object mode (illustrative wire layout): `04 5F 11 nn 02 16 01 20 05`. Here `04` is global manufacturer-specific client-to-server frame control with default responses enabled; `02` is Write Attributes. `nn` is a placeholder for the on-air ZCL sequence byte; the SDK builder's `seqno` field is not proven to be that value. Use SDK builders, not hand-assembled production frames. The current engine uses the sequence only as diagnostic evidence; using a driver-managed sequence for stricter correlation would require hub/P100 captures proving it is preserved on air and echoed in responses. Do not confuse manufacturer-specific ZCL headers with the Zigbee coordinator manufacturer identity.

### 4.1 Minimal configuration engine (P)

Maintain a sparse per-device settings record: desired value (explicit intent only), last acknowledged value if available, independently observed/verified value and evidence source, outstanding/failed status, attempts and last error. Pending is derived from desired intent and outcome; no separate seven-phase workflow. One transient outstanding write per device contains setting, sent value, request identity, endpoint/cluster, manufacturer context, response deadline and an optional SDK sequence hint retained only for diagnostics. A simple request revision/token distinguishes replacement intent from the sent snapshot; no general-purpose generation framework or multi-transaction scheduler. Persist intent and outcomes, not live timer handles or stale sequence numbers.

| Status | Meaning |
|---|---|
| Unmanaged | No explicit intent; retain hardware configuration. |
| Desired / pending | Explicit requested value not yet acknowledged; an attempt may be outstanding. |
| Acknowledged | Matching successful Write Attributes Response for the exact sent value. |
| Verified | Trustworthy read/report or specifically attributable physical evidence confirms the desired value. |
| Failed / unconfirmed | Terminal error or bounded delivery exhausted; retain reason and offer explicit retry. |

- Expect global Write Attributes Response (`0x04`) for ordinary Write Attributes (`0x02`); account for success-only response and per-attribute failure records. Default Response (`0x0B`) is not the normal success response for this operation. A matching error can be useful; success alone does not establish application-level write success without device-specific evidence. Local send/APS acknowledgment is not hardware confirmation. Capture SDK response visibility first.
- Correlate to the sole outstanding transaction using endpoint, cluster,
  response command (or Default Response original command), manufacturer code
  or the explicit manufacturer-flag-absent case, and the response timeout
  window. A per-attribute error record must identify the exact target
  attribute; success-only responses are unambiguous only because there is one
  outstanding write. Missing SDK metadata or a different manufacturer code
  never qualifies. Record the received ZCL sequence as diagnostic evidence,
  not transaction identity, until real hub/P100 captures prove that a
  driver-managed sequence is echoed. A newly requested value never becomes
  acknowledged merely because an earlier request succeeded. On timeout,
  uncertain local send or restart, retain a bounded response-signature guard
  so a delayed old response cannot acknowledge a retry; clear it after a
  valid correlated response. Clear live state on restart and reconcile
  ambiguous idempotent writes only within the durable retry budget. A response
  delivered more than 130 seconds after its original reservation, after the
  guard has expired and while a later transaction with the same
  endpoint/cluster/manufacturer/command signature is outstanding, cannot be
  distinguished from the later response without a verified on-air sequence
  or lower-layer token. Zigbee APS duplicate suppression is expected to limit
  this risk, but it remains unqualified on physical hub/P100 hardware.
  The complete bounded sender ships in the private alpha; H35 is the supervised
  first physical write, not a pre-build gate. If H35 observes a duplicate or
  ambiguous response, stop further configuration changes and preserve the
  evidence until the correlation behavior has been reviewed. The Step B
  implementation in PR #329 uses metadata-based matching and a durable
  130-second response-signature guard. Public distribution still requires
  a clean H35 result.
- Apply mode first; hold mode-dependent settings until adequate mode evidence exists. Retain the explicit intent for applicable settings only; do not silently apply profile defaults. Recheck whether changing mode resets settings. Acknowledgment is not calibration or proof of operational behavior.
- Readback only where supported, bounded, and preferably at a later qualified communication opportunity. Cache unsupported-read evidence per firmware; invalidate on firmware change. No periodic polling or sticky-event reads. Explicit refresh reads only qualified state attributes; it is not an implicit apply command.

### 4.2 Explicit user intent and apply/retry UX (P)

Use non-writing initial preference sentinels consistently across all profiles. The D2 comprehensive profile defines `preserve` (Keep device setting; no write) for hardware mode, door/window type, sensitivity and all five detection selectors. Sensitivity offers every value 1–10. Report interval is an integer preference: 0 means preserve, and every valid write value from 5 through 300 seconds remains available; 1–4 and values above 300 are rejected. This avoids an impractical 297-choice selector without narrowing the protocol range. Sentinels are never serialized to Zigbee; false/disabled is an explicit choice, not a missing value. Validate all encoded values independently of UI. The UI must explain sentinel meanings and that preference values are requests, not readback. App rendering still requires maintainer-side verification.

Selecting a valid non-sentinel value explicitly creates desired intent and queues the setting, even if it equals a documented device default. A missing prior value during initialization or metadata update is not explicit intent. The adapter compares the previous stored preference with the current value and ignores missing prior values. Choosing preserve cancels unsent intent and future retries for that setting without undoing any already delivered write; an outstanding response is recorded only against the sent snapshot. No automatic rollback. The `Change device operating mode` preference is distinct from the local-only `Confirm existing operating mode` command (§8.1).

The Configuration custom capability now exposes a read-only `configurationStatus` summary and an explicit `retryPending` command. It retries only failed, still-managed explicit settings; it does not apply displayed defaults, retry healthy/pending settings, or include calibration. The command queues a fresh bounded budget but does not itself send; delivery waits for a later eligible application frame. The Diagnostics capability also exposes the last write status and last response outcome, including the count of matching responses and later unmatched same-signature responses, so the tester can confirm exactly one matching response in H35. Capability registration and actual SmartThings app rendering remain maintainer-side checks. Test sentinel rendering and same-value retry, including fresh install, migration and restart.

### 4.3 Sleepy-device delivery (P)

Explicit intent is persisted. The complete bounded sender ships in the private alpha without a separate master write switch: only a previously stored preference change creates a setting intent, and every setting defaults to the non-writing preserve sentinel. The sender may transmit one queued setting from a newly received valid unsolicited application frame when there is no outstanding transaction and retry budget remains. It does not send immediately from a preference change, startup, a read response or a write response. Log receive/send/response timestamps to measure delivery. A receive callback indicates a possible wake opportunity, not a guaranteed remaining receive window; the parent may hold an indirect frame only briefly and hub/parent queue behavior must be measured, not assumed.

The implemented wake policy groups bursts using a 3-second inter-frame gap and a 2-second opportunity window. It permits up to four possible transmissions per explicit idempotent request and at most one transmission per distinct wake opportunity. There is one outstanding transaction per device. A wake opportunity opens on any unsolicited frame from the sensor (§4.4): a recognized valid report, any other Report Attributes frame, the sensor's Time-cluster read, or another unsolicited global request or cluster-specific command reaching the SDK fallback. Responses never open one. The sender does not chain another setting after an acknowledgment; a later distinct eligible frame is required. It stops on timeout, ambiguous/error response, missing mode evidence, expiry of the wake window or exhausted budget. Hardware mode is sent first; mode-dependent settings remain blocked until the engine's mode evidence permits them. The 10-second response timeout releases the slot and records uncertainty but does not autonomously retransmit. A later distinct wake or explicit `retryPending` is required. Local send failure is uncertain and consumes the possible-transmission budget. Preserve or supersession cancels further attempts for the old intent. After restart, durable attempt counts and response-signature protection are retained, but no outstanding transaction or wake opportunity is replayed. No indefinite pending traffic, forced wake polling, batching or automatic calibration replay.

H35 is the supervised first low-impact write during the tester session. The tester confirms exactly one matching response in the Diagnostics view before making further configuration changes. A duplicate or ambiguous response stops further configuration changes and the evidence is preserved. Public distribution and stable promotion remain blocked until H35 passes on recorded hardware. Successful delivery is not proof of application; the five upstream detection toggles may require a device button press.

Provisioning-cycle reporting configuration (AD-05): `doConfigure` is the authorization point; no transient fresh-add marker is required. Every invocation loads the durable commissioning record and attempts each of the four operations not yet reserved: Bind followed by change-only Configure Reporting for endpoint-1 On/Off `0x0006` and Door Lock `0x0101`. This covers a rejoin where SmartThings invokes `doConfigure` without repeating `added` or `init`. The pinned SDK dispatches `doConfigure` only while the device is not marked provisioned; `init`, restart, driver update and `driverSwitched` alone do not initiate radio traffic. Configure change-only reporting (minimum interval 0, maximum interval `0x0000`). This is the only automatic commissioning radio configuration; it is not a setting write. Use a separate persisted per-operation record, not the H34 state machine. Persist each operation reservation before its send; if persistence fails, send nothing. Wrap each of the four operations independently so one local send failure does not suppress the remaining attempts. Assign distinct explicit ZDO sequences to the two Bind requests and correlate each Bind Response by its sequence; if a response does not carry the expected sequence, leave it unmatched rather than guessing. Correlate Configure Reporting Responses by endpoint/cluster and bounded observation window. Duplicate or malformed commissioning responses remain unmatched and must never be passed to H34. Preserve independent per-operation/per-target results. Start the H34 late-response guard at commissioning and refresh it after each possible send so delayed commissioning responses cannot be mistaken for H34 responses. A repeated `doConfigure` during the active cycle does not repeat any operation whose reservation was persisted. A frame-construction failure before reservation may be rebuilt on a later `doConfigure`; local send uncertainty and restart never replay an attempted operation within that cycle. Once all four operations have been attempted and the last 130-second response window has expired, a later `doConfigure` starts a new cycle; no timer, startup or driver-switch path starts one automatically. This permits a factory-reset sensor to be recommissioned even if the SmartThings device card is retained. There is no driver-side unbind or restore operation: removing the SmartThings device or downgrading the driver does not guarantee that the sensor-side reporting configuration is reverted. Any recovery that requires clearing it must be planned and supervised separately; P100 reset behavior remains a hardware qualification item. Existing-device driver updates, `init`, restart and `driverSwitched` remain passive unless the platform separately delivers a new `doConfigure` callback.

H34 remains a separate, default-off, explicit send-now reporting experiment. Eligibility is independent for contact (On/Off `0x0006`, attribute `0x0000`, Boolean) and action (Door Lock `0x0101`, attribute `0x0055`, UInt16); explicitly request only a target that lacks native reports. The command immediately sends Bind and Configure Reporting for that target with minimum interval 0 and maximum interval `0x0000`; it does not wait for an unsolicited application frame. The tester must press the sensor button within 2–3 seconds of issuing the command to maximize the chance that the sleeping sensor receives the indirect frame. Delivery after button wake is unmeasured; a matching Bind Response proves delivery, while silence is inconclusive. Correlate Bind by ZDO sequence and Configure Reporting by cluster and bounded response window. Retain every attempt result. Because the operations are idempotent, another explicit attempt is allowed after the 130-second late-response guard even after an acknowledged or ZCL-failed result; no automatic retry or replay. The guard starts at pairing and is restarted after each possible H34 transmission. Do not use `3600` or `0xFFFF` for change-only reporting. If H07 detects duplicate action events after change-only reporting on `0x0101/0x0055`, a supervised explicit recovery may configure the ZCL default-reporting sentinel (minimum `0xFFFF`, maximum `0x0000`); verify the resulting behavior and do not assume this removes the Bind entry.

The explicit diagnostic mode read of manufacturer-specific `FCC0/0116` is also a send-now liveness probe. The user command reserves and persists the request, then sends immediately; no prior unsolicited application frame is required. The tester presses the sensor button within 2–3 seconds. A valid matching response, including a ZCL error, demonstrates that the request reached the sensor; silence is inconclusive because read support and sleepy delivery are unqualified. Keep the read strictly read-only, with no event emission, polling, automatic retry or replay. It shares the single transaction slot and late-response protection with H34 and ordinary setting writes.

The optional Boolean `verboseDiagnostics` preference defaults false and adds only driver-owned classification metadata, bounded to 16 records per frame and 16 TLV tag/type pairs per telemetry record. It emits no decoded values, addresses, keys or raw payloads and adds no traffic; it does not enable raw-frame capture. The SDK independently logs every received Zigbee frame using `received Zigbee message` and `pretty_print()`, including full payload plus LQI/RSSI. Use `smartthings edge:drivers:logcat <driver-id>` or `--all`; raw captures can contain payloads and short network addresses and must be shared privately and sanitized. A lack of decoded events in Diagnostics does not prove that no frame arrived.

Register the SDK's unhandled-message fallback to count otherwise unhandled cluster/command pairs in Diagnostics, including OTA traffic and cluster-specific commands. On the first occurrence of each distinct pair, publish Diagnostics immediately so the **Last report** field shows the pair and its count. Repeated frames update the persisted counter but do not cause repeated UI publication for that pair unless they released queued work. The fallback emits no sensor events and sends no responses of its own. An unsolicited frame (cluster-specific command, or global Read/Write/Report request) opens a wake opportunity for one queued setting; a response never does. The raw SDK receive line remains the evidence for frame contents.

### 4.4 Field-test corrections (0.1.32)

Field tests T5–T7 on a SmartThings v3 hub showed one report after pairing, then silence, and no evidence that a queued setting was ever sent. Research (Hubitat P100 driver, Zigbee2MQTT converter, Aqara documentation) found that the P100 reads the hub's Time cluster after joining and on every rejoin, that an Aqara hub answers it, and that Aqara-family devices can treat commissioning as incomplete without an answer. The driver therefore:

- **Answers the Time-cluster read.** A global Read Attributes (`0x00`) on cluster `0x000A`, client-to-server, without manufacturer code, is answered at once with a Read Attributes Response from the hub's endpoint to the requesting endpoint: frame control `0x18` (global, server-to-client, default response disabled), the request's ZCL sequence number, and one record per requested attribute in request order. Time `0x0000` is UTCTime (`0xE2`, seconds since 2000-01-01 UTC), TimeZone `0x0002` and DstShift `0x0005` are Int32 (`0x2B`) zero, LocalTime `0x0007` is UInt32 equal to UTC; any other attribute gets status `0x86` (unsupported). No reply is sent for an empty request, more than eight attributes, or a hub clock before 2024-01-01. A manufacturer-specific Time read goes to the fallback. The reply is not queued and uses no wake budget; a duplicate reply from the hub firmware itself is harmless. Diagnostics count the reads and show the last result in **Last report**.
- **Uses any unsolicited sensor frame as a wake opportunity** (rule in `events.unsolicited_frame`), so a single button press, any report or the Time read on rejoin can deliver one queued setting. The bounded sender, one transaction slot, retry budget and no-chaining rule are unchanged.
- **Replies automatically to the Basic `FFF0` reset-prevention request**, as an Aqara hub and Zigbee2MQTT do (see the H32 paragraph in §10).
- **Accepts manufacturer code `0x115F`** as well as no manufacturer code on pairing and H34 Configure Reporting responses.
- **Shows key troubleshooting results in device History**: `lastWriteStatus`, `lastReportingResponse`, `lastModeReadStatus`, `resetExperimentStatus`, and **Last report** when it shows a Time request or an unhandled message. History shows the full text that the detail tiles truncate. Each is emitted only when its text changes; all other diagnostics stay hidden.

No capability definition or presentation changes; no re-registration is needed.

Mode-read response semantics: A matching FCC0/0116 response is diagnostic evidence only, not verified on-air identity. Read support remains unqualified; record ZCL errors. A valid 3/5 value is a direct observation of the device's configured mode, not proof of active physical mode or automatic write verification. Like a spontaneous valid 0116 report, a contrary direct observation invalidates a declared or inferred mode, latches a conflict and blocks mode-dependent writes until explicit confirmation of the actual mode; a matching observation does not establish a new declaration. The mode engine handles valid direct observations independently of whether they match an outstanding diagnostic request; only an in-window matching response settles the diagnostic read. No sticky-action reads, polling, Identify, refresh-all or automatic readback. The app Diagnostics view records any conflict caused by the matched read as historical evidence, while Configuration displays the current conflict state.



Optional WP1 experiment, not a production requirement: the documented SDK `global_commands.WriteAttribute` constructor accepts a list of attribute records [S10]. Validate the exact manufacturer-specific frame construction, serializer and response decoding on the target SDK, then test a bounded two-attribute write of independent, idempotent, applicable settings (never mode or calibration), including partial failure and timeout. A batch is one outstanding transaction with immutable per-setting sent snapshots and attempt accounting; acknowledge only records supported by a valid correlated response, do not claim atomicity or replay successful settings. Retain the single-attribute baseline unless a measurable benefit and correct device behavior justify the additional complexity.

The P100 uses MAC-layer data requests influenced by report interval [S3, S7]. Do not assume MAC polls reach Edge or that the interval equals awake duration. No Poll Control handling is planned without new evidence. WP1 measures actual send-to-response timing, delivery after user button wake, burst grouping, hub queue expiry where observable and report-interval effects; refine budgets only from the results.

## 5. Incoming reports and events

All known sensor functions below use endpoint 1. Require matching endpoint, attribute, wire type and acceptable values. Reject invalid Boolean values (including ZCL null where applicable), invalid ranges and malformed frames. Unexpected endpoint/type/code becomes a diagnostic, not an invented state. Explicitly classify report vs read response using the global ZCL command (`0x0A` vs `0x01`). Confirm incoming manufacturer header behavior from actual captures; outgoing proprietary reads/writes require `0x115F`.

| Cluster / attribute | Type | Meaning and mapping | Evidence |
|---|---|---|---|
| `0006/0000` | Boolean | 0 closed, 1 open; documented for door/window mode; exclusivity of live reports to qualify | U/H, S2–S5 |
| `0101/0055` | UInt16 | 0 triple tap, 1 movement, 2 vibration, 3 orientation, 4 fall; object-mode relevance to qualify | U/H, S3/S5 |
| `FCC0/01F1` | UInt8 | 1 face up, 2 face down, 3 vertical, 4 tilt; 0 unknown | U/H, S3/S6 |
| `FCC0/01F3` | Boolean | true: static action / settled; false behavior firmware-dependent | U/X, S3/S5/S7 |
| `FCC0/01EE` | UInt8 | 1 normal, 2 abnormal; 0 unknown | U/H, S3/S6 |
| `FCC0/00F7` | Proprietary typed byte payload | Battery voltage and percentage; see §6 | U/H/R, S2–S5 |
| `FCC0/00DF` | Proprietary typed byte payload | Unknown diagnostic data; no production mapping | X/H, S2/S5 |

### 5.1 Event rules (P)

- Contact and orientation are last-reported states. Accept valid read responses for these states when mode relevance is established. Do not initialize contact to closed, battery to 100%, acceleration to inactive or action to a fabricated value. Orientation/posture 0 is unknown; other unexpected values log and do not produce invented enum values.
- `0101/0055` is sticky, not a lock state. Only unsolicited reports generate actions; no reads of it in normal refresh. Static true produces an action only from a genuine report, even though external converters may also accept read responses. Never interpret a read response as a new physical event.
- Emit each genuine repeated momentary event with `state_change = true`; qualify Routine triggers on device. Do not deduplicate by last action value. Prefer existing hub duplicate handling; introduce bounded frame-level deduplication only if captures prove duplicate deliveries and SDK exposes enough identity. Different genuine events with reused ZCL sequence numbers must not be suppressed.
- The independently default-off experimental acceleration pairing uses the pinned P100 movement action (endpoint 1, Door Lock `0055`, UInt16 value 1) to publish standard accelerationSensor active and a subsequent genuine static-true Boolean `FCC0/01F3` report to publish inactive. Both must be accepted unsolicited reports in object mode, explicitly declared or inferred from live object-mode evidence. The first valid movement may establish the inference and activate acceleration without prior declaration; setting-write authorization is unchanged. Static false, unrelated action classes, read responses and unpaired static true cannot change acceleration. Upstream now comments that false is reported, but the external converter and earlier reports say it is not reliable. Keep both observations; test per firmware. Do not assume all detection types produce a reliable settled report. Repeat native movement while active or static while inactive does not repeat the binary state, but genuine repeated exact action events are unchanged. Commit the pair only after successful native capability emission. Disablement, mode loss/conflict or transition, local recommissioning, restart and driverSwitched invalidate the pair without emitting any synthetic state; a fresh movement is needed. The last native value may remain cached by SmartThings because its standard acceleration capability is binary; the Diagnostics status identifies invalidated/stale values. While a pair is active, it includes the UTC timestamp of the first accepted movement that successfully emitted active. Repeated movement does not advance this timestamp; genuine clearing or pair invalidation removes it. No elapsed-time timer is introduced. Do not rely on the experimental state for production Routines until H09/H25 demonstrate reliable physical clearing. The opt-in preference creates no hardware intent or Zigbee traffic.
- Mode transitions: suspend incompatible event emission while uncertain; retain raw diagnostics. Do not emit synthetic closed/inactive/static events at migration. Resume on fresh relevant evidence. Retain battery and common metadata. If delayed frames cannot reliably be associated with the current mode, qualify a conservative transition policy; never treat an old action as evidence of new configuration.
- Posture is diagnostic in both profiles (object-mode availability conditional), not tamper or medical safety. Object fall is not human fall detection.

## 6. Proprietary telemetry and battery

`0xFCC0/0x00F7` contains a sequence of internal tag, ZCL type and encoded value records. Do not confuse the internal tag IDs with top-level ZCL attributes. Example from [S2]:

```text
05 21 09 00 0A 21 F8 F9 0C 20 0A 0D 23 15 00 00 00 13 20 00
17 21 06 0B 18 20 64 1A 21 30 0B 1C 10 00 65 20 05
```

`17 21 06 0B` = 2822 mV; `18 20 64` = 100%. The expected types in the capture are UInt16 voltage and UInt8 percentage. Preserve exact zero percentage; never coerce missing/invalid input to zero or 100. Treat voltage as an independent measurement. No voltage-to-percentage fallback in first production implementation. Do not infer battery percentage from top-level `0x0017` or Power Configuration.

The complete capture is 37 bytes / 10 records. In addition to the confirmed battery tags, retain the following hypotheses as diagnostic-only until tested:

| Tag | Type | Captured value | Hypothesis / test |
|---|---|---|---|
| `0x0D` | UInt32 `0x23` | 21 | Matches Basic application version 21 in this interview; compare across firmware versions and independent Basic reads, not just repeated samples on one firmware. Shared Lumi code uses tag 13 for firmware on some other models, not proof for P100. |
| `0x65` | UInt8 `0x20` | 5 | Matches `0116=5` in the same interview; compare fresh telemetry before and after controlled 3→5→3 and 5→3→5 mode transitions, including restart, timing and calibration; establish whether it represents active, requested or stale mode. |
| `0x1A` | UInt16 `0x21` | 2864 | Unknown, voltage-like magnitude alone is insufficient; do not map as voltage or percentage. |

A single matching sample cannot establish semantics. The P100 upstream definition uses the battery tags but does not establish `0x0D`/`0x65` as P100 firmware/mode fields. Do not overwrite Basic firmware metadata or migrate profiles based on these hypotheses before qualification.

### 6.1 Decoder contract (P)

Adapt the FP300 walker, not its complete battery policy. Separate framing/parser from P100 semantic interpretation. Accept the actual SDK byte-string representation once established; never blindly strip or add outer length prefixes. Track offsets, type and length; bounds-check before every read; enforce a maximum payload size consistent with incoming Zigbee frame/library limits.

- Decode/skip supported fixed-width types with correct lengths; preserve signedness and precision where interpreting them. Handle short and long string length/sentinel semantics only when implemented and tested. Unknown tag with recognized type can be skipped, including fixed-width ZCL time, identifier, IEEE address and security-key types. Retain opaque bytes internally only; never export key material or device addresses, including in verbose hex logging. Unknown type with unknown length must stop parsing; never search for an apparent battery tag inside arbitrary bytes.
- Return structured records and parse status (complete, unsupported type, truncated, invalid). A malformed/truncated payload must not overwrite previously valid battery values. An invalid Boolean with a known record width is a value error, not broken framing: retain the record with an invalid marker, report the issue and continue. Valid independent battery fields remain usable. A malformed battery field is never emitted. Explicitly test duplicate conflicting tags; reject ambiguity rather than accept last value silently. Complete recognized fields from a partly unsupported payload are diagnostic-only until a safe policy is established.
- Validate percentage 0–100; reject invalid type/null/range. Voltage must be a plausible non-null positive value, with final range derived from hardware evidence rather than arbitrary clipping. Log unknown tags at debug level; do not expose unidentified counters as user data.
- Investigate `0xFF01` only if actual P100 reports justify it. Do not assume every Aqara telemetry cluster has the same semantics.

## 7. Advanced features and firmware compatibility

The external converter [S4] defines the following, not yet in the core upstream P100 definition inspected for this revision. All are candidates requiring physical testing (X), not a public capability promise.

| Attribute (`FCC0`) | Type | Proposed meaning |
|---|---|---|
| `0270` | UInt8 `0x20` | Remote calibration candidate: write 1; offline frame test only, no live sender |
| `01F2` | Float32 `0x39` | Initial tilt angle (degrees) |
| `01F5` | Float32 `0x39` | Stationary/end tilt angle (degrees) |
| `01F6` | Float32 `0x39` | Tilt deviation (degrees) |
| `01F7` | Float32 `0x39` | Peak tilt angle (degrees) |
| `01FC` | UInt16 `0x21` | Vibration duration (seconds) |
| `01FE` | UInt16 `0x21` | Motion duration (seconds) |

Record Basic application version (`0x0001`), stack/hardware version, date code (`0x0006`), software build ID (`0x4000`) where supported, and other firmware identifiers only once verified. Do not copy FP300 `0x00EE` semantics. Application version 21 is captured; external converter targets firmware 0.0.0_0024 (check README and revision); version 25 is reported in later hardware tests. No guarantee that these are the latest versions or that application version numerically equals every vendor firmware string. Use positive observed support plus version metadata, not a guessed monotonic cutoff.

Calibration is a user-initiated momentary command, never an automatically applied preference. Require known mode, correct physical position and an explicit short-lived request. If delivery cannot be bounded safely for a sleepy device (including hub-side queueing), keep physical calibration as the only supported workflow. Do not persist/replay/retry remote calibration across restarts or after timeout; distinguish write acknowledgment from calibration success.

**Step E/H23 decision: physical calibration only in the first alpha.** Rechecked S3/S4 at their pinned commits on 2026-12-13. S4 proposes FCC0/0270 UInt8 1, but S3's P100 definition does not include that command. S9 notes remote calibration on newer firmware; this does not establish support on every P100 or on SmartThings. The official SDK can construct the S4 candidate; its offline integration test checks endpoint, cluster, manufacturer, command, type and value without sending it. The public SmartThings Zigbee send and message references [S10] expose a transmit message and options but no documented per-command delivery deadline, no cancel handle and no guarantee of discarding a command buffered by a hub or Zigbee parent. A fresh application report and a driver-side deadline bound submission, not execution; a timeout after send cannot revoke a frame. There is also a separate posture problem even with immediate delivery: many eligible wake reports are generated by opening, movement, vibration or orientation changes, not by a stationary reference posture; periodic telemetry offers a quieter opportunity but its arrival cannot be commanded by the tester, and does not prove that the sensor is stationary. A safe remote workflow must establish the intended reference at execution as well as bound delivery. The pinned SDK test asserts the inspected send signature and forwarding/no-return interface as a review gate and records bounded transport-interface evidence; this must not be interpreted as physical queue qualification or automatically authorize remote calibration if the interface changes. Do not substitute guessed tx_options bits or a longer wake window. There is deliberately no runtime calibration sender, preference, command, Routine action or pending intent; the Configuration capability displays read-only physical calibration instructions without representing them as state or success. H23 live transmission is BLOCKED by the delivery gate (not PASS); H05/H18 remain required physical tests. Reopen H23 only with verified firmware support and a documented/tested transport mechanism or device-side constraint that prevents execution outside the confirmed physical reference interval, including direct/router sleepy-device delay and interruption cases. No remote calibration packet may be sent by this alpha.

For angles: verify reference frame, sign, range, units, timing, behavior across mode/calibration changes and validity of zeros. Reject NaN/infinity. For duration: verify units with measured intervals, rounding and relation to action/static reports. No arbitrary synthetic values. Investigate tilted-window state separately; official FAQ [S9] is a lead, not a verified attribute. Do not implement three-state contact until evidence supports it.

### 7.1 `threeAxis` decision

Standard `threeAxis.threeAxis` describes a three-element integer vector [S10]. It is not a generic container for angle or orientation enums. External tests [S5] found no credible XYZ triplet in `00F7`/`FF01`, `00DF` or either Analog Input endpoint. The original Aqara vibration model `lumi.vibration.aq1` has axis support in upstream code, but that is a different device and cannot establish support here.

**Excluded from initial production profiles.** Diagnostic capture may investigate genuine XYZ data if it appears. Only revisit after identifying wire format, scaling, units, axes/reference frame and SmartThings capability semantics. Never map discrete orientation or scalar angles into invented vectors.

## 8. SmartThings capability and profile architecture

PR #330 proposes six custom capability IDs under the existing account namespace
`oceancircle09600`. The JSON definitions and presentations are checked into
`capabilities/` and `presentations/`; the registration script explicitly
targets the existing `oceancircle09600` namespace, verifies it is available
to the current CLI account, and deliberately leaves existing resources
unchanged. No organization ID is required. Registration is an account-level
operation and has not been performed by CI. The maintainer registered and
verified all twelve resources on 2026-12-13 (CAPABILITIES.md); the historical
registration script is now strictly read-only.
Inspect any pre-existing ID and its consumers before deciding whether it may
be reused or updated. Standard capability mappings below use the pinned
APIv22 SDK constructors; the actual SmartThings app presentation still needs
maintainer-side verification.

| Feature | Door/window | Object | D1 mapping / remaining gate |
|---|---|---|---|
| Battery | Yes | Yes | Standard `battery`; genuine 00F7 percentage only |
| Battery voltage | Yes | Yes | Standard `voltageMeasurement`; convert millivolts to volts |
| Contact | Yes | No | Standard `contactSensor`; valid live contact reports |
| Movement state | No | Experimental opt-in | Standard `accelerationSensor` with movement/static-true pairing, independent default-off preference and diagnostic validity; H09/H25 unqualified |
| Triple tap | No | Yes | Standard `button` pushed event plus exact custom action |
| Exact action | No | Yes | `oceancircle09600.aqaraP100Action`; repeated events use `state_change = true` |
| Orientation | No | Yes | `oceancircle09600.aqaraP100Orientation`; unknown/faceUp/faceDown/vertical/tilted |
| Posture | Diagnostic | Diagnostic if observed | `oceancircle09600.aqaraP100Posture`; unknown/normal/abnormal |
| Diagnostic refresh | Explicit mode read | Explicit mode read | FCC0/0116 only, send-now on explicit command, button-wake guidance, 10-second response window and 130-second guard; no polling or sticky-event reads; H26 remains unqualified |
| Mode evidence | Yes | Yes | `oceancircle09600.aqaraP100Configuration`; operating/observed mode, provenance and local-only confirmation command |
| Last application report / heartbeat | Diagnostic | Diagnostic | `oceancircle09600.aqaraP100Diagnostics`; separate timestamps, never infer offline from silence |
| Tilt/duration | Provisional | Provisional | `oceancircle09600.aqaraP100AdvancedMeasurements`; numerical attributes only, no qualified production claim |
| Calibration | Physical button | Physical button | Read-only guidance; remote candidate verified offline, live delivery blocked by §7 gate |
| Identify | Candidate | Candidate | Upstream supports sleepy Identify; evaluate useful SmartThings action and safe timeout |
| Firmware | Diagnostic | Diagnostic | Read-only Basic metadata through the diagnostics capability; no firmware-update control |

The exact-action enum is `tripleTap`, `movement`, `vibration`,
`orientation`, `fall` and `static`; no unknown action is emitted. There is
no fabricated initialization event. Triple tap intentionally emits both the
exact-action event and standard Button event; a Routine should select one
representation for a given automation. No `motionSensor`, lock, relay or
child device is included. Standard accelerationSensor is present in the
comprehensive alpha profile solely for the default-off experimental pairing.
The native state remains uninitialized until a genuine movement report and
physical clearing must be qualified before relying on it.

D1 ships one comprehensive profile as the initial profile and stable fallback.
Mode-specific production profiles remain optional and are not introduced here.
The profile emits no fabricated sensor defaults and checks capability support
before projecting events. On `driverSwitched`, it requests
`aqara-p100-comprehensive` through `device:try_update_metadata` before
setting `provisioning_state = "PROVISIONED"`. The same device identity and
durable engine snapshot are preserved. The profile update is asynchronous;
`infoChanged` rechecks the capability set and permits a retry if the prior
profile remains. UI default values are not hardware evidence. All twelve account resources (six definitions and six presentations) were
registered and read-back verified on 2026-12-13. The consolidated verification
script is now read-only and cannot create, update or delete them. The
`20c0ab2` candidate was packaged, assigned to the existing alpha channel and
installed on a hub; this pre-handover revision requires a new package before
mode-change qualification. G4a/G5 are complete for that candidate; G4b
verifies actual app behavior on the tester's P100 after pairing. The
maintainer has no P100; no virtual device is required.

### 8.1 Initial mode discovery and transitions (P)

For the private alpha only, the provisional mode evidence and emission rules in DEVELOPMENT_PLAN.md allow exercise of real reports before exclusivity is hardware-qualified. The stronger evidence requirements below remain gates for verified mode claims and automatic profile migration. Maintain mode evidence independently of the preference and active profile. `unknown`, user-declared, inferred, acknowledged and verified are evidence labels, not five additional transaction phases. Begin in the comprehensive profile without writing settings. Resolve unknown mode by the strongest applicable evidence:

| Evidence | Decision |
|---|---|
| Valid current `FCC0/0116` read response or unsolicited report with 3/5 | Direct observed mode, provided WP1 establishes that the attribute reflects active mode. |
| Fresh `0006/0000` contact report or `0101/0055` action report after appropriate physical exercise | Candidate door/window or object evidence respectively. Accept for inference/migration only after WP1 confirms live-report exclusivity, commissioning behavior and conflict handling on that firmware. A read response or cached interview value is not proof. |
| Fresh telemetry `00F7` tag `65` | Candidate direct mode evidence only after §6/H29 round-trip validation; never use the single published sample as proof. |
| Explicit user declaration of already-existing mode | Establish user-declared mode (not verified); guide physical calibration/exercise. No Zigbee mode write just for declaring. |
| Explicit mode-setting request and matching acknowledgment | Establish acknowledged request, not automatically verified active mode. Follow with qualified readback or fresh mode evidence/user physical confirmation. |
| Unrelated heartbeat, old/cached event, UI default, silence, or conflicting evidence | Not proof. Remain in the comprehensive profile or reconcile; do not guess. |

The published interview includes *both* an OnOff value and an old action value while `0116=5`. This is a concrete reason not to infer the current mode from cluster presence or stored values. Live reports are promising, not proven exclusive by that interview. In the comprehensive profile, a valid live report can be recorded immediately; publish mode-dependent events only with the mode relevance established by WP1, including the first report if it itself qualifies as evidence. User declaration may enable appropriate provisional presentation where qualified, with provenance visible; never silently upgrade it to verified. PR #330 implements the local commissioning assertion as
`oceancircle09600.aqaraP100Configuration.confirmOperatingMode(mode)`, with
`doorWindow` and `object` choices. It is not a hardware preference and never
queues a Zigbee write. The capability presents the driver's current
commissioning mode, the separately observed `0116` setting and evidence
provenance. The command invalidates earlier provisional observations and
records the selected existing mode as user-declared; it does not change
`deviceMode`, prove active hardware mode or perform calibration. The later
hardware-writing preference must be labelled **Change device operating mode**
and remain distinct from this local-only command. Confirm actual SmartThings
app command rendering and mode evidence behavior in WP4/H31. Conflicting live evidence invalidates inference and prompts recommissioning. For explicitly declared mode, a contrary live report is diagnostic only: suppress that event, retain the declaration and its compatible reports. A contrary direct `0116` observation still invalidates either mode source. No automated corrective mode write. Do not require migration for basic usable operation.

For an explicit hardware mode change:

1. Persist the requested mode and prioritize it over mode-dependent writes. Keep existing monitoring while the request is unsent; enter the uncertain transition only at the first possible transmission (reservation). Cancellation before reservation leaves the earlier mode intact; after a possible transmission require recommissioning. Use the single outstanding transaction rules (§4).
2. Obtain a wake opportunity and send typed `0116` write; record its exact result.
3. Obtain adequate active-mode evidence; if calibration is needed to obtain fresh reports, guide the user before migration. An acknowledged request alone is not equivalent to verified mode.
4. Apply explicitly requested applicable settings; if partial failure occurs, retain actual evidence and failed intent; no automatic hardware rollback.
5. Migrate to the qualified mode-specific profile only if supported and desirable. Otherwise continue in comprehensive fallback. If an update fails, persist observed mode, suppress incompatible events, and fall back or permit bounded/manual presentation recovery without reversing hardware mode. Retain calibration guidance and avoid inventing state.

Qualify same-device identity, preference values, supported button metadata, battery state, presentation, shared and removed capability Routines, app restart, driver/hub restart and repeated mode changes. Document how Routines depending on removed capabilities behave. If unacceptable, ship the single stable comprehensive profile; AD-03 remains a preferred UX, not a correctness dependency.

### 8.2 Routine semantics and functional health

Triple tap may intentionally emit both standard `button.pushed` and exact-action `tripleTap` for one physical gesture. These are two capability events, not duplicate Zigbee events. A Routine listening to one representation should fire once; separate Routines listening to both can both fire. Do not promise platform deduplication for a Routine configured with overlapping triggers; test actual app behavior (H25) and document selecting one representation for a given automation. Reconsider duplicate exposure if testing makes it confusing.

Retain platform online/offline semantics unchanged. Maintain separate per-device timestamps for last valid Zigbee application-layer message, last valid `00F7` report and last genuine contact/action report (and optionally orientation/static for diagnosis). Store UTC/unknown and display a read-only last sensor event timestamp and telemetry timestamp through a qualified diagnostic capability or existing suitable standard schema. Use lightweight event updates, not heartbeat polling or timer-generated sensor events. A quiet sensor may legitimately have no application events for days; absence alone is neither proof of failure nor offline. WP1 measures heartbeat cadence by mode/firmware and report interval and tests actual physical events before/after daily boundaries. No arbitrary stale-event alarm or inferred health threshold until qualified. If presentation is not feasible, retain diagnostic logs and document the limitation.

## 9. Code reuse audit (supplied archives)

All three original archives were reopened and inspected read-only. **The following audit is against the supplied ZIPs, not the current repository main branch.** Source references use one-based line numbers within the exact archived version. SHA-256 pins below were independently recalculated for v0.1.1 and match v0.1.0. No tests were executed against these legacy drivers; reuse is static analysis, not new runtime validation.

| Archive | SHA-256 |
|---|---|
| `aqara-fp300-edge-driver-v1.0.8.zip` | `19592e41fb0bbd5a1cda485158a5846263fbe621a96e4b9092cc3a6ff4f08560` |
| `aqara-h2-shutter-switch-edge-driver-oceancircle09600-v1.1.0.zip` | `84231d16b2af003c2f46ff87ea38395bd1c372053b0b40213aa25b9abad45a76` |
| `aqara-h2-wall-switches-v15-ws-k05e-dimmer.zip` | `5284e3b9f2db47ad773014cba9ef4622fddb9e337072d635792d2069f2f69597` |

### 9.1 FP300 v1.0.8 — `aqara-fp300-v1.0.8/src/init.lua` (1430 lines)

| Source | Reuse decision |
|---|---|
| 382–400 `safe_send`, `safe_build_send` | Adapt protected construction/transmission and contextual logging. Local success is not device confirmation. |
| 401–425 `read_custom_attribute`, `write_custom_attribute`, start of reporting helper | Reference only; prefer H2 SDK manufacturer-specific builders. |
| 577–630 `read_unsigned_le`, `parse_aqara_attribute_report` | Extract and harden. Actual parser recognizes 10/18/20, 21/29, 23/2B, 42 widths; only extracts battery tags; stops on unsupported/truncated input and returns partial results. It is not a general signed/Float32 decoder. Add explicit parse status, type coverage, boundary checks and tests. |
| 708–771 battery handlers | Reuse tag interpretation, not coercion/clamping or voltage-derived percentage fallback. |
| 858–887 `sampling_status_handler` | Adapt matching desired/readback and persistent confirmation; distinguish stale response and generation. |
| 990–1048 `schedule_preference_readback`, `queue_sampling_write`, `retry_pending_sampling` | Adapt bounded wake-opportunity retry pattern. Existing logic is specific to two sampling fields, shared attempt count and delayed reads; replace with per-setting transaction correlation, cancellation, write-only handling and restart reconciliation. |
| 1050–1140 repair/initial preference handling | Do not copy repair sequence or force-all writes/default policy. |

### 9.2 H2 Shutter v1.1.0 — `aqara-h2-shutter-switch-v1.1.0/src/aqara_h2_shutter/common.lua` (905 lines)

| Source | Reuse decision |
|---|---|
| 123–172 `simple_value`, component/event and endpoint helpers | Adapt minimal helpers preserving false values. Explicit endpoint 1 for P100. |
| 194–227 old preference, `preference_changed`, `write_mfg_attr`, `read_mfg_attr` | Preferred pattern: SDK `cluster_base.write_manufacturer_specific_attribute` / `read_manufacturer_specific_attribute` and explicit `.to_endpoint(1)`. Extend protection, type validation and response tracking. Missing old value does not authorize default write; provide explicit apply workflow. |
| 657–702 `emit_wireless_button_value`, `button_attr_handler` | Reuse report-only gating and `state_change = true` pattern for P100 actions and static. Do not copy H2 button code lookup or endpoint mapping. |
| 773–851 preference/lifecycle/refresh handlers; `src/init.lua` | Adopt thin entry point and explicit lifecycle separation; do not copy refresh or configure behavior for mains-powered device. |
| README | Reuse distinction between verified, best-effort, failed experiments and removed features; document real qualification gaps. |

### 9.3 H2 Wall Switches v15 — `aqara-h2-wall-switches-v15-ws-k05e-dimmer/src/aqara_h2/common.lua` (1063 lines)

| Source | Reuse decision |
|---|---|
| 55 onward `MODEL_CONFIGS` | Adopt declarative descriptor pattern for one P100 model: endpoint, attr, type, valid values, applicable modes, access evidence. No multi-model hierarchy yet. |
| 500–556 `send_to_endpoint`, `build_pref_value`, manufacturer helpers | Adapt table-driven typed preference encoding, add UInt32 and strict validation. Do not copy fallback enum/default/clamp policies. |
| 636–665 `preference_changed`, `apply_preference_changes` | Do not copy missing-old-is-change behavior or immediate read after every write. |
| 915–937 `button_attr_handler` | Repeated event emission is useful, but shutter handler is preferable because it filters sticky read responses. |
| `src/init.lua`, profiles | Reference layout only; no relay, energy, dimming, child-device or multi-endpoint code. |

### 9.4 Repository cross-check (2026-12-12)

Read-only GitHub inspection of `ldeora/SmartThingsEdgeDrivers` main confirms different FP300 and wall-switch revisions. Exact Git blob SHA identifies each inspected file independently of moving branch URLs:

| Repository path | Blob SHA | Observation |
|---|---|---|
| `aqara-fp300/src/init.lua` | `ec1bb6a5507e09e50c1e1bf7dc35e733283b10d6` | 917 lines (excluding trailing empty split); `PREVENT_LEAVE=0x00FC` at line 40, handler 482–486, configure write 811, registration 875. |
| `aqara-h2-wall-switches/src/aqara_h2/common.lua` | `9591ef1d7ae852921357956aef72780da962a1f8` | 843 lines (excluding trailing empty split); SDK helpers at 380 and 392. |
| `aqara-h2-wall-outlet/src/aqara_h2_outlet/common.lua` | `f601e88f64d83c3fe3d7f952ef51b56faa9a85fb` | SDK manufacturer-specific read/write helpers at 154–170; an additional in-repository precedent. |

The H2 shutter audit remains archive-based; the second reviewer checked that it is absent from the repository, and the expected `aqara-h2-shutter-switch` path on main independently returned 404. No exhaustive repository-wide test inventory was performed in this revision. Treat the P100 Lua/SDK test harness and CI as new work, not an existing tested framework. The verified SONOFF Hydro documents `TECHNICAL_DOCUMENTATION.md`, `TESTING.md`, `CODE_REVIEW.md` provide a useful documentation convention. The repository script `sonoff-hydro/scripts/test_alpha29_runtime.lua` (checked blob `0b6ebc0f10634a501a4e353a489a6b4f14c1f2cd`) describes a focused runtime regression harness with minimal SmartThings mocks; inspect its suitability in WP1a before adopting it.

Reuse selected self-contained functions/patterns, no runtime dependency on another driver. Preserve relevant provenance and confirm redistribution/license terms before copying code or importing third-party source; do not assume public converter code and supplied archives have the same license. Reimplement protocol facts using SmartThings APIs when appropriate.

## 10. Diagnostic driver (WP1) requirements

A private, exact-fingerprint feature-complete alpha integrates WP1 diagnostics with the intended driver rather than requiring a separately installed diagnostic package. Use the comprehensive profile and stable package identity initially; distribution is private, not a public channel. Advanced readings and other experimental features may be implemented and exposed as provisional under DEVELOPMENT_PLAN.md, not as qualified production behavior. Do not register permanent custom capabilities merely for investigative data. Every delivered `doConfigure` checks the persisted commissioning cycle and attempts only operations not yet reserved; no fresh-add marker is used. Repeated callbacks do not replay attempted operations in the active cycle. After all four attempts and the 130-second response window settle, a later `doConfigure` may start a new cycle. Capture these commissioning frames and responses separately. The post-pair passive baseline, `init`, restart, driver update and `driverSwitched` remain free of setting writes and other automatic radio traffic unless the platform separately delivers a new `doConfigure`. Never require deleting a device merely for investigation without warning. See the alpha feature policy and tester sequence in DEVELOPMENT_PLAN.md.

### 10.1 Passive baseline

- Capture pairing timestamp (UTC plus local offset), hub model/firmware, driver SDK/runtime, sensor firmware, Basic attributes, endpoints, cluster lists, direct/router topology if actually known, and calibration/mode history. Record whether descriptors are from SDK or external capture.
- Capture received endpoint/cluster, frame direction/type, manufacturer flag/code, ZCL sequence, command, attribute, data type, status and safe decoded scalar where available. Driver-owned diagnostics must not log raw Zigbee frames or enclosing telemetry payloads. The SDK's independent receive path nevertheless logs `received Zigbee message` with `pretty_print()` before dispatch, including full payload and LQI/RSSI; this is visible in logcat regardless of `verboseDiagnostics`. Use the driver ID or `--all`. Raw logcat captures can contain payloads and short network addresses: share privately and sanitize before external publication. Unknown records in our Diagnostics view retain only safe metadata (attribute/type/length/classification); opaque strings and byte arrays are not rendered. TLV IEEE-address and security-key types `0xF0`/`0xF1` are redacted by type, regardless of tag. Preserve raw bytes only in separately controlled offline fixtures after sanitization. Clearly mark when the SDK cannot expose lower-layer events. Avoid secrets, network keys and personal identifiers; use relative test device IDs.
- Register explicit SDK global handlers (`zigbee_handlers.global[cluster_id][command_id]`) for Basic `0x0000`, Lumi `0xFCC0`, On/Off `0x0006`, Door Lock `0x0101`, and Analog Input `0x000C` on the advertised endpoints: Report Attributes (`0x0A`), Read Attributes Response (`0x01`), Write Attributes Response (`0x04`) and Default Response (`0x0B`). Capture every record, including unknown attribute IDs, failed reads, `FFF0` and `00FC`; do not rely solely on known per-attribute handlers. Add the SDK unhandled-message fallback to count otherwise unhandled cluster/command pairs; it publishes Diagnostics once for each previously unseen pair, but emits no sensor events, wake accounting or responses. Exercise Time-cluster requests, OTA queries and cluster-specific commands; the Time cluster appears as a client cluster in the S2 interview, but hub handling is unknown. Absence from our Diagnostics view does not prove no traffic arrived: raw SDK logcat is the source for full received frames. Use the full parsed message; verify dispatch precedence, manufacturer-specific handling and unknown-record visibility with pinned-SDK fixtures, avoid duplicate processing, and explicitly record any SDK parsing/capture limitations. The current adapter stores record metadata and semantic classifications, not raw payloads. See S10.
- No automatic setting writes or blind reads in the post-pair passive baseline. The only automatic replies are the Time-cluster answer and the reset-prevention reply to live sensor requests (§4.4). The only automatic commissioning radio configuration is the persisted per-cycle Bind + change-only Configure Reporting for both targets described in §4.3. Each operation is attempted once per cycle; a new cycle requires a later `doConfigure` after all four attempts and the 130-second response window have settled. Existing-device driver updates, `init`, restart and `driverSwitched` alone remain passive. Observe native behavior before enabling explicit H34 and other controlled experiments. Rate-limit repetitive diagnostic logs without suppressing meaningful event evidence; retain sanitized representative fixtures.
- A paired/online device is not proof of functional reporting. Record separate last general valid application-layer message, last valid `00F7` report and last genuine contact/action report; measure heartbeat cadence in both modes and selected interval settings (H30). Exercise real sensor events, including through the daily boundary. Capture the literal manufacturer string; look for actual `LUMI` variants without broadening the fingerprint.

### 10.2 Controlled experiments

After the post-pair passive baseline, use only deliberately bounded, explicit test operations: the send-now FCC0/0116 liveness read, send-now H34 for a target without native reports, and typed writes for one chosen setting. For each send-now operation, tap the command and press the sensor button within 2–3 seconds; record the actual response or timeout. No arbitrary cluster-write UI in production. Test setting order, read support, application behavior, mode changes, physical calibration and settings persistence. Begin with known attributes, not brute-force writes. Test `00F7` tags `0D` and `65` as in §6; compare mode-specific live reports with cached/read values, including contrary-mode reports during transitions. Test initial discovery from each preconfigured mode, with no automatic mode-setting write, and explicit local-only declaration. Record actual `0x04`/`0x0B` responses, timeout/late response behavior and physical actions. Re-test H07 after binding and require exactly one event per stimulus. Qualify bounded setting-write behavior and, only if useful, the optional two-attribute experiment described in §4.3; measure whether detection changes require a separate physical press. If adding a reset-prevention handler, compare passive vs active traces and document exact evidence. Optional Identify is short-duration and manual. Never use network resets or trust-center changes as normal application actions.

### 10.3 Network risks and gate

External reports [S2] describe successful interviews but absent reports on older TI coordinator firmware, and a daily key-exchange failure on Ember: P100 appVersion 25 contact reports stopped after approximately 24 h despite continued communication. Maintaining coordinator identity `0x115F` was reported to resolve this on that stack. S6 (ZHA PR #5134) reports a CC2652P firmware change from `20210708` to `20250321` with appVersion 25 and appears to describe the same TI-coordinator failure pattern as S2; treat it as one report, not independent confirmation, unless distinct hardware/incident evidence emerges. A TI Z-Stack firmware fix is not a SmartThings driver fix. Do not assume SmartThings uses that coordinator stack; collect the exact hub model and firmware and identify the coordinator stack only where evidence permits. The Ember case is the closer comparator, but it is still not proof of SmartThings P100 behavior. S13 provides a separate SmartThings observation on a different Aqara device (W100): its author reports buttons produced no reports until reporting was configured. This is a second SmartThings data point supporting the binding hypothesis, not proof for P100. Z2M coordinator reports do not test the SmartThings binding question. None of these findings justifies holding back the bounded driver change; an Edge driver still cannot control coordinator identity, trust-center security or MAC polling. Router mediation may help in some installations but was not sufficient in the cited four-unit Ember case. Do not weaken network security or spoof coordinator identity in Lua.

Upstream `lumiPreventReset()` [S3, S11] is a separate application-layer Basic-cluster `FFF0` exchange. Rechecked against the S11 blob recorded in §14: the converter handles Basic cluster `0x0000` unsolicited Attribute Reports (`0x0A`) containing `0xFFF0` whose decoded byte value starts `AA 10 05 41 87` (at least five bytes). It writes endpoint 1 Basic `FFF0` with manufacturer code `0x115F`, Octet String (`0x41`), value bytes `AA 10 05 41 47 01 01 10 01` (nine bytes, excluding the ZCL string-length prefix). The upstream predicate does not separately require a manufacturer flag on the received report; capture its actual flag/code, endpoint and type, and do not invent an incoming-wire requirement. For illustration, the outgoing write record is `F0 FF 41 09 AA 10 05 41 47 01 01 10 01`; construct using the typed SDK, not a hard-coded full frame. WP1 logs the exact match, near misses, repeated reports and SDK decoding. **Since 0.1.32 the reply is automatic:** an exact matching request that finds no armed reply arms a one-shot automatic reply and sends it on the same wake, subject to all the rules below (one transaction slot, persisted reservation, 130-second late-response guard, no queueing or retry). If the slot is busy, the automatic arm is withdrawn and the skip reason recorded. Diagnostics mark it "(automatic reply)". The supervised path remains: Step E's default-disarmed H32 intervention lets a maintainer, after observing an exact passive request, explicitly arm one reply using the Configuration command. Arming sends nothing, expires after 120 seconds, and can be cancelled before transmission. Record the observed passive cadence: Diagnostics retains the last two distinct matching-request arrival timestamps (UTC) and their interval, without implying a fixed period or predicting delivery. Equal timestamps do not create an interval; a clock rollback invalidates the interval. If a repeatable cadence is observed, arm shortly before the next expected request; an unsent expired arm can be explicitly re-armed immediately, without a guard. Only a new matching unsolicited report (endpoint 1, server-to-client, unflagged or manufacturer 0x115F, Octet String with the documented prefix) in that interval can trigger the fixed typed reply. An existing setting transaction, diagnostic read, H34 or consumed wake prevents transmission; a skipped report is not queued. A successful reservation consumes the shared wake, is persisted before send and uses the single live transaction slot for up to 10 seconds. A local send failure is uncertain, not retried. The 130-second durable signature guard survives restart and is rebased conservatively on clock rollback. Re-arming requires a new explicit command after the guard. Restart or driver switch interrupts the arm/outstanding reply; no automatic retries, replay or background intervention. Basic-cluster write/default response evidence is tracked separately from setting writes. A matching successful Default Response is recorded as generic success, not acknowledgment; the original live slot and deadline remain unchanged, allowing a subsequent actual Write Attributes Response to settle. If only generic success arrives, the write times out with that evidence retained. A matching nonzero Default Response is an error. Acknowledgment requires a matching successful Write Attributes Response and indicates only a ZCL response consistent with the signature and time window, not proven reset prevention. Record passive and active traces and verify normal leave/recommissioning; do not arm during H33 or intentional reset/leave. Never answer read responses, unrelated frames or truncated/non-byte values; no unconditional magic writes or confusion with trust-center behavior. S11 blob rechecked at the pinned revision on 2026-12-13; no upstream implementation code copied.

**Separate prevent-leave candidate (O07):** upstream shared `lumiPreventLeave()` observes `FCC0/00FC` Boolean false and responds with manufacturer-specific Boolean true. The full current upstream P100 definition (S3, inspected 2026-12-12) includes `lumiPreventReset()` but not `lumiPreventLeave()`. The repository FP300 writes true both at configure and in a handler; that is FP300 precedent, not P100 evidence. WP1 logs any native `00FC` report and may perform one explicitly authorized, bounded manufacturer-specific read if supported. No blind write, automatic join/leave modification, or port of the FP300 configure-time behavior. A controlled write/handler requires evidence of P100 support, a reproducible problem and separate maintainer approval; preserve ordinary network leave/recommissioning behavior. Neither mechanism is a fix for a coordinator-level key exchange failure by assumption. Determine whether the hub handles Time client requests; only add standards-correct Time response handling if evidence and API access justify it (Zigbee epoch and timezone/DST semantics, not raw Unix time). OTA: device supports it; firmware distribution through community Edge is not assumed. No custom OTA server or bundled firmware in v1.0 scope.

**WP1 feasibility gate (external alpha qualification, mandatory before public distribution or stable promotion; not a prerequisite for reviewed offline implementation and not the WP6 release soak):** at least 48 hours after fresh pairing without restart/rejoin masking a daily boundary, exercise sensor before and after ~24 h and ~48 h, record actual application events and known network evidence. A failed gate requires reproducible evidence, hub firmware escalation or documented compatible configuration before public qualification. Absence of lower-layer capture cannot establish the exact root cause. Run direct and router-mediated tests and at least two hub generations for release; distinguish confirmed topology from guesses.

## 11. Proposed package architecture

```text
aqara-p100/
  config.yml
  fingerprints.yml
  profiles/
    aqara-p100-comprehensive.yml
  src/
    init.lua
    driver_template.lua
    aqara_p100/
      constants.lua
      lifecycle.lua
      zigbee.lua
      event_adapter.lua
      events.lua
      tlv.lua
      telemetry.lua
      settings.lua
      preferences.lua
      configuration.lua
      mode.lua
      engine.lua
      diagnostics.lua
      mode_read.lua
      reporting_experiment.lua
      reset_experiment.lua
      acceleration.lua
    test/
      test_p100_sdk.lua           # official APIv22 integration_test
  test/
    fixtures/zigbee.lua
    support.lua
    check.sh
    test_*.lua
    test_capability_readback.py
    validate_profile.py
  capabilities/                    # six registered version-1 definitions
  presentations/                   # six version-1 app presentations
  scripts/
    register_capabilities.sh       # read-only account verification
    compare_capabilities.py
  TECHNICAL_DOCUMENTATION.md
  DEVELOPMENT_PLAN.md
  TESTING.md
  TESTER_GUIDE_DE.md
  CAPABILITIES.md
  SDK_PROVENANCE.md
  SOURCE_PROVENANCE.md
```

The implementation uses one package identity (`aqara-p100`), the exact
`lumi.vibration.agl002` model fingerprint (Aqara plus the alpha-only LUMI
alias in §2) and explicit global handlers. PR #328
merged the official APIv22 SDK adapter and passive driver skeleton; PR #329
merged sequence-independent response correlation and its durable 130-second
response-signature guard. PR #330 begins Step D1: it adds
`profiles/aqara-p100-comprehensive.yml`, six proposed custom capability
definitions/presentations, the read-only `event_adapter.lua`, standard
battery/voltage/contact/button projection, mode-evidence presentation and the
local-only `confirmOperatingMode` command. The driver requests the
comprehensive profile on `driverSwitched` before marking provisioning
complete, preserving device identity and persisted state. The first request
is issued only by `driverSwitched`; `init` does not race it with a second
profile request. Once the profile is current, `infoChanged` and subsequent
`init` events republish Button metadata, mode state and saved diagnostics.
Profile migration retries are persisted and capped at two requests. All
diagnostic events, plus observed-mode/evidence attributes, use hidden event
visibility to avoid filling device History, except the key troubleshooting
results listed in §4.4 (since 0.1.32). No hardware-setting preferences
or production write sender are included in D1. The official
APIv22 0.63.x library release remains pinned in SDK_PROVENANCE.md and
downloaded by scoped CI. Custom capability registration is a maintainer-side
account operation; no physical hub/P100 qualification is claimed.

## 12. Work packages and review gates

| WP | Deliverables | Exit criteria |
|---|---|---|
| WP0 Research | This revised spec, archive pins, reuse audit, decision log | Original baseline merged (#324); review external-alpha amendment; resolve discrepancies or label them open; O12 gates applicable implementation and alpha distribution; closed on merge of #337 |
| WP1a Test foundation | New Lua/SDK tooling, fixture format and minimal local/CI checks | Reproducible syntax/fixture checks; document SDK limits and inspect Hydro precedent |
| WP1 Diagnostics | Integrated passive/controlled diagnostics, captures, firmware inventory | Offline integration reviewed before alpha; pairing, native reports, 48 h gate and first configuration evidence during external alpha; root cause limits documented |
| WP2 Protocol | Typed helpers, strict TLV, contact/action/orientation/static/posture decoding | Entry: applicable source provenance; offline tests and SDK verification before alpha; real captures and no phantom events qualified during alpha |
| WP3 Configuration | Pending engine, preference encoding, mode evidence and restart recovery | Sleepy writes, retry limits, sequence-independent response correlation, late-response guard, mode transitions qualified |
| WP4 UX | Capabilities, presentations, profile migration, Routine tests | Native semantics and app/Routine behavior proven; fallback chosen if migration unsuitable |
| WP5 Advanced | Remote calibration and tilt/duration experiments; tilted window investigation | Reviewed provisional alpha behavior where safe; promote each feature independently only if hardware-verified; unsupported features omitted/documented |
| WP6 Qualification/release | Private/beta package, release notes, installation instructions and results | 48 h feasibility and representative functional tests before public release; additional private observation, beta and hub coverage as practical; resolve mandatory gaps or explicitly narrow support |

WP1a baseline is merged (#325). WP1–WP5 offline implementation may proceed in independently reviewed increments before external hardware access, subject to the feature-specific evidence and safety gates in DEVELOPMENT_PLAN.md. Implementation-relevant O12 is closed by #337 on merge; the remaining private-alpha distribution gates still apply. The 48 h feasibility gate is performed on that alpha before public distribution or stable promotion. Additional 72 h private observation and seven-day beta are optional practical targets, not separate mandatory release-management stages. Review actual findings and decide readiness without unnecessary ceremony. Keep advanced experiments in the initial scope but don't hold a reliable core release indefinitely for unsupported optional attributes. Maintainer go/no-go and independent reviews are proposed. No release version or schedule promised.

## 13. Acceptance matrix

Record each case as PASS / FAIL / BLOCKED / NOT APPLICABLE with exact driver build, firmware, hub, setup, timestamp and supporting sanitized log/fixture. A test skipped due to missing hardware cannot be marked pass. Mandatory core tests unless explicitly scoped out in a reviewed release decision; optional feature tests become mandatory if the feature is shipped.

| ID | Test | Observable acceptance |
|---|---|---|
| H01 | Fresh Zigbee pairing | Exact fingerprint, correct device/profile and descriptors; record actual manufacturer string/variant; exactly one persisted attempt for both target Bind + Configure Reporting operations, with independent results and no duplicate on repeated `doConfigure`; no setting writes or unrelated capability |
| H02 | Existing device / driver change | Preserves current hardware settings; baseline without accidental writes |
| H03 | Contact polarity | Repeated physical open/close in door/window mode matches 0/1 |
| H04 | Window types | Test 1–4 with suitable physical fixtures; unsupported fixture is a documented gap |
| H05 | Physical calibration | Read-only guidance in app, stationary closed baseline / intended object reference (level face-up bench test); three physical button presses, verify indicator and real reports; no fabricated calibration success or phantom triple tap |
| H06 | Action codes 0–4 | Each enabled physical gesture generates exact event; no lock/switch/motion misuse |
| H07 | Repetition and reads | Exactly one event per physical stimulus; two genuine same-value actions still trigger twice; sticky read responses trigger none. Repeat after pairing-time binding/reporting to detect duplicate delivery or projection |
| H08 | Orientation | All four orientations, unknown 0, invalid values do not crash or fabricate state |
| H09 | Static / experimental acceleration | Record true/false transitions after each event class and interval. With opt-in in object mode (declared or inferred from live evidence), genuine movement activates, subsequent genuine static true clears; other actions/reads/static false do not change native state. Verify active-since UTC, unchanged on repeated movement, and cleared on completion/invalidation. Repeat pairs, test missing clearing and restart/disable/mode changes without synthetic events; qualify or leave disabled |
| H10 | Posture | Determine when values change and validate diagnostic semantics |
| H11 | Battery | Real payload matches gauge and voltage; 0% fixture valid, malformed payload not emitted |
| H12 | Sensitivity | Valid 1,10; invalid 0,11 rejected; observed behavior; restore intended setting |
| H13 | Interval | 5,300 s encoded UInt32, invalid 4,301 rejected; measure polling/report effects separately |
| H14 | Detection toggles | Each on/off, isolation, button wake requirement and persistence |
| H15 | Read/write support | Per-attribute positive/negative response matrix, distinguish timeout from unsupported |
| H16 | Sleepy delivery | Change while asleep, wake manually, verify bounded retry and acknowledgment/readback; measure distinct wake opportunities and button presses, no chaining after an acknowledgment (a later distinct wake is required) and stop conditions; optional batch only if SDK/device qualified |
| H17 | Concurrent intent | Rapid changes, one outstanding write, sent snapshot/token, stale/ambiguous acknowledgments and duplicate response handling |
| H18 | Mode round trip | Door/window → object → door/window; mode-specific settings, calibration, no invented state |
| H19 | Profile migration | Same ID, common state and preferences, no accidental settings writes; Routine implications recorded |
| H20 | Driver/hub restart | Pending intent survives; no replay of stale transaction/calibration; reports resume |
| H21 | Daily network boundaries | Actual contact/action tests before/after 24 h and 48 h; no hidden rejoin/reset masking issue |
| H22 | Router and hub generations | Repeat core network and functional checks on documented topology and at least two hub types |
| H23 | Remote calibration (optional) | BLOCKED for live transmission in first alpha: delivery lifetime not established. Offline typed candidate only; verify absence of command/intent and no radio send from guidance, preferences, retry, restart or 0270 report. Reopen only under §7 gate. |
| H24 | Advanced angles/durations (optional) | Measured physical references, finite values, correct units/sign/association |
| H25 | Routine behavior | Contact, orientation, repeated action, button, acceleration if shipped; one triple tap emits two intended capability events, single-representation Routine fires once; test overlapping/separate triggers and document; actual local execution only claimed if measured |
| H26 | Refresh and battery consumption | No sticky event read, no aggressive polling, bounded traffic; longer battery observation documented |
| H27 | Faults and rollback | Unsupported firmware, missed frames, failed mode/profile update handled honestly, no false states |
| H28 | Extended field observation | As practical beyond mandatory H21; record real event checks, restarts and tester feedback; no separate fixed-duration release ceremony |
| H29 | Initial mode and telemetry hypotheses | Preconfigured modes without writes; `0116`, fresh live reports, explicit declaration; test `65` across mode round trips and `0D` across firmware; conflict/unknown stays usable in comprehensive profile |
| H30 | Functional health diagnostics | Separate last actual sensor event, `00F7` report, general traffic and unhandled cluster/command counts; measure cadence by mode/interval and cross daily boundary. Telemetry cadence is unmeasured: no telemetry within 90 minutes alone proves nothing. Quiet sensor is not falsely marked offline; use raw SDK logcat for frames absent from decoded Diagnostics |
| H31 | Apply/retry UX | Preserve sentinel never sent, including sensitivity/interval; explicit default and full supported range accessible; retry unchanged failed request; preserve cancels unsent intent; migration/restart not an apply; clearly distinguish hardware mode change from local declaration and observed mode; declaration emits no Zigbee write; command/UI checked if shipped |
| H32 | Reset / prevent-leave | Global handler capture of `FFF0` and `00FC`, including unknown records; exact five-byte prefix and nine-byte response, no reply to read/near-miss/truncated input. Since 0.1.32 an exact live request is answered automatically (one per 130-second guard); record each reply's response/timeout and whether the sensor stays joined. Supervised path: record the last two distinct request times/observed interval and assess cadence without assuming periodicity. With recorded exact request and maintainer approval, arm one reply for 120 s shortly before an expected request if a cadence is established; record next matching report, response/timeout and actual behavior, not just ACK. Generic Default Response success is not write acknowledgment. Cancel unsent arm or let it expire; explicit re-arm after unsent expiry has no guard; no automatic retry/replay; normal leave preserved with experiment disarmed. If no matching passive request, intervention NOT APPLICABLE. Keep disarmed for H33; no 00FC write. |
| H33 | Idle soak (no ghost events) | Run last in the tester session, after all functional tests; may coincide with quiet stretches of the 48 h observation. Sensor untouched for at least 6 h in the mode the tester keeps (other mode optional), spanning at least one `00F7` telemetry report: zero action (`0101/0055`, static-true `FCC0/01F3`) and zero Button events without physical stimulus. Retain the tester's normal qualified acceleration configuration (enabled if qualified and intended for use in the kept mode; otherwise disabled), record the preference and starting native/diagnostic state, and require zero unstimulated native acceleration transitions when enabled. For any unstimulated report record timestamp, attribute, value, whether it equals the previous value and its timing relative to `00F7` reports. Any unstimulated action, Button or enabled native acceleration transition is FAIL; a fix must be separately reviewed and must still let genuine same-value actions trigger (H07), so no plain last-value deduplication. Repeated contact state reports are recorded but do not fail (S13 hypothesis, O14) |
| H34 | Send-now reporting-configuration experiment (conditional) | For each target independently, only if the post-pair passive baseline lacks native reports. Explicitly request only the missing target; send Bind + Configure Reporting immediately (endpoint 1, min 0/max `0x0000`) and press the sensor button within 2–3 s. Correlate Bind by ZDO sequence and Configure Reporting by cluster/window; record both statuses and subsequent physical reports. Delivery after button wake is unmeasured; silence is inconclusive. Explicit repeats are allowed after the 130-second guard even after an acknowledged/ZCL-failed attempt; no automatic retry/replay. Re-run H07 and H33. If native reports already arrive, NOT APPLICABLE (S13 hypothesis, O14). If action duplicates appear, supervised default-reporting recovery uses min `0xFFFF`/max `0x0000`; verify it and do not assume it unbinds |
| H35 | Supervised first write | In the alpha session, after passive and reporting-configuration tests and before any setting write or mode change: one explicit low-impact setting write (sensitivity or detection interval). The Diagnostics view shows exactly one matching response, no duplicate/unmatched response within the guard window, and a consistent observed value where readable. Duplicate or ambiguous response is FAIL: stop configuration changes and preserve evidence (O03). Mandatory before broad tester use of writes and before public distribution |

### 13.1 Automated tests minimum

- Full published TLV capture, zero percent, missing tags, unknown tag of known type, unknown type, malformed length, truncated value/header, conflicting duplicate tags, incorrect battery type, sentinel/null, 101%, signed and float type skipping, preservation of existing state.
- Exact endpoint/manufacturer flag/ID/type and serialized payload for each setting including Boolean false and UInt32 300; reject invalid/unknown preference without send; no startup force-all writes.
- Report vs read response for every action and static, repeated event state_change, unexpected cluster/endpoint/type/code, contact Boolean false handling (Lua numeric zero is truthy), unknown orientation/posture, mode gate.
- Queue transitions for success, failure, timeout, unsupported read, supersession, delayed old response, differing/missing response sequence, repeated builder sequence, response-signature quarantine, retry exhaustion, restart and multiple devices; verify one outstanding write and distinct wake-opportunity budgets, sentinel rejection/cancellation and explicit unchanged-value retry; no fresh-write chaining after an acknowledgment, no same-burst retry or mode dependency bypass; matching and unmatched response counters in the Diagnostics view; optional batch partial-failure fixtures if adopted; no implicit calibration replay; no readback polling of sticky attributes.
- Mode projection must show `transition` after a mode write is acknowledged, fails or is cancelled after possible transmission; Configuration status must instruct physical recalibration followed by local mode confirmation. Conflicts must instruct local confirmation, and confirmation must clear the guidance without sending a Zigbee write.
- Provisioning-cycle commissioning: exactly four sends (Bind + Configure Reporting for both endpoint-1 targets), correct clusters/intervals, independent error handling, persist-before-send per-operation record, no duplicate on repeated `doConfigure` during the active cycle, a new cycle only after all four attempts and the 130-second response window settle, no sends from `init`/restart/driverSwitched/driver update alone, distinct per-target Bind sequences, and independent Configure-Reporting-cluster response correlation. Start the H34 guard at commissioning; late commissioning responses must not settle H34.
- Send-now H34 and mode-read tests: immediate send without an unsolicited wake frame; reserve/persist before send, one transaction slot, 10-second response timeout and 130-second late-response guard, explicit repeat after guard, no automatic retry/replay, send failure uncertainty, button-wake instruction, and no false liveness conclusion from silence.
- Unhandled-message fallback: count unknown cluster/command pairs without capability events; unsolicited frames open a wake for one queued setting, responses never do; SDK integration fixtures cover Time, OTA and cluster-specific traffic where representable.
- Time-cluster reply (0.1.32): byte-exact reply through the real SDK dispatcher (frame control, echoed sequence, record order, unsupported status), no reply for a manufacturer-specific read or an unset hub clock, followed by one queued setting on the same wake. Raw SDK logcat remains independent of verboseDiagnostics.
- H34 reporting experiment: default-off, independent native-report evidence and per-target commands, endpoint-1 Bind and Configure Reporting with min=0/max=0x0000, response success/error/timeout and Bind status, explicit repeated attempts after the guard, stale-timeout isolation and no automatic restart/driverSwitched replay. Test action-reporting recovery with min=0xFFFF/max=0x0000 and verify no duplicate events after restoration.
- Global dispatch fixtures for Basic/Lumi/OnOff/DoorLock/AnalogInput reports and responses; unknown attribute and manufacturer metadata preserved where SDK permits; exact `FFF0` match and response serialization, truncated/wrong-prefix/read-response rejection and passive no-write invariant.
- Profile migration simulation including failure, observed mode disagreement, comprehensive fallback and first qualifying live report, local declaration distinct from hardware intent, preference callback during migration and event emission only for supported capability; SDK-specific tests must exercise the actual profile API. Test diagnostics with missing timestamps, quiet periods, restart and distinct report classes.

## 14. Source register and open issues

All web sources below were used in the research baseline; S1–S5 and S11 were reopened for v0.1.0; S2, S3 and S11 were rechecked for v0.1.1–0.1.2. S3/S11 and S4 were resolved to exact commits and fetched at those commits on 2026-12-12. Remaining sources require claim verification if used for implementation. The implementation-relevant O12 audit is documented in [SOURCE_PROVENANCE.md](SOURCE_PROVENANCE.md), independently reviewed and accepted for closure on merge of [PR #337](https://github.com/ldeora/SmartThingsEdgeDrivers/pull/337). No web source is a substitute for SmartThings hardware evidence.

| ID | Source |
|---|---|
| S1 | [Zigbee2MQTT device page](https://www.zigbee2mqtt.io/devices/DWZTCGQ11LM.html) — public interface, pairing/calibration |
| S2 | [Z2M issue #31503](https://github.com/Koenkk/zigbee2mqtt/issues/31503) — interview, network failures and firmware reports |
| S3 | [Upstream Lumi device definition](https://github.com/Koenkk/zigbee-herdsman-converters/blob/cb559f9d1eb45c4a32198226c42f2b27b67c21ef/src/devices/lumi.ts) — exact P100 attributes and behavior |
| S4 | [External P100 converter](https://github.com/absent42/Aqara-P100-Sensor/blob/3219cffe028d0e99d25b217d18c6e0b77ed16902/p100.mjs) — advanced feature candidates; [repository](https://github.com/absent42/Aqara-P100-Sensor) |
| S5 | [André Lung ZHA quirk](https://gist.github.com/andrelung/ae4272b205b7e781683f8de010d2e99b) — hardware corroboration, manufacturer flags and negative XYZ findings |
| S6 | [ZHA PR #5134](https://github.com/zigpy/zha-device-handlers/pull/5134) and [issue #5009](https://github.com/zigpy/zha-device-handlers/issues/5009) — CC2652P coordinator firmware report matching S2's TI-coordinator case; not independent confirmation unless distinct incident evidence emerges; not assumed merged |
| S7 | [Z2M PR #11974](https://github.com/Koenkk/zigbee-herdsman-converters/pull/11974), [#12250](https://github.com/Koenkk/zigbee-herdsman-converters/pull/12250) — initial support and static/polling |
| S8 | [Aqara product](https://www.aqara.com/eu/product/multi-state-sensor-p100/) — physical and marketing details |
| S8a | [Official P100 English user manual](https://cdn.aqara.com/cdn/opencloud-product/mainland/product-manual/material/prd/1448795344553353216/en-user-manual-20260119195123.pdf) — Device Calibration Method and Indicator Light Instructions; inspected 2026-12-13 (stationary reference posture, three presses, calibration indicator); no SmartThings remote delivery claim |
| S9 | [Aqara door/window FAQ](https://forum.aqara.com/t/p100-multi-state-sensor-feature-definitions-and-faqs-01-door-and-window-sensor/328911) — physical detection and advanced leads |
| S10 | [SmartThings capability reference](https://developer.smartthings.com/docs/devices/capabilities/capabilities-reference), [Zigbee message handlers](https://developer.smartthings.com/docs/edge-device-drivers/zigbee/zigbee_message_handlers.html), [Edge Zigbee driver](https://developer.smartthings.com/docs/edge-device-drivers/zigbee/driver.html), [ZCL Global Commands](https://developer.smartthings.com/docs/edge-device-drivers/zigbee/zcl/zcl_commands.html) — standard capabilities and SDK, global dispatch and list-based WriteAttribute construction; [Zigbee device send](https://developer.smartthings.com/docs/edge-device-drivers/zigbee/device.html) and [Zigbee messages](https://developer.smartthings.com/docs/edge-device-drivers/zigbee/messages.html) rechecked 2026-12-13 for H23 |
| S11 | [Upstream Lumi library](https://github.com/Koenkk/zigbee-herdsman-converters/blob/cb559f9d1eb45c4a32198226c42f2b27b67c21ef/src/lib/lumi.ts) — shared telemetry and reset prevention |
| S12 | [Sprut issue #4809](https://github.com/sprut/Hub/issues/4809) — additional diagnostic lead |
| S13 | [Aqara W100 SmartThings Edge driver](https://github.com/ertlabs/smartthings-aqara-w100/tree/94e7a245b6434f256ba644c5d5e8ef8d91f55a87) (Apache-2.0, commit `94e7a245b6434f256ba644c5d5e8ef8d91f55a87`) — different device (`lumi.sensor_ht.agl001`). Author-reported SmartThings observations used only as P100 test hypotheses: buttons send nothing until reporting is configured; maximum reporting interval `0xFFFF` gives no reports, `3600` repeats the last value hourly (ghost presses), `0` is change-only (cited from Z2M issue #32584, not independently verified); standard Power Configuration reads back 0; the generated device card shows only the first capability; driver switch sends `driverSwitched`, not `doConfigure`. No code is reused |

Content snapshots rechecked on 2026-12-12 (full Git blob SHA, now fetched at the S3/S11 commit pinned above): S3 `src/devices/lumi.ts` = `e20b33562cff706928d8ab6a9d4bcd82ad7e902d`; S11 `src/lib/lumi.ts` = `9c448ce57692c05c06550d800289b4daf4f818c8`. These identify exact checked content and corroborate the second review. S4 commit `3219cffe028d0e99d25b217d18c6e0b77ed16902`: `p100.mjs` blob `1f6554b30273bb47df66a38aa9f9e7a838457f5c`; `README.md` blob `52706c2596de64475d1e018f361d897c893ac68e` (external converter targets firmware 0.0.0_0024). S4 has no LICENSE file at the pinned revision (repository reviewer inspection and independent LICENSE lookup returned 404); no redistribution permission is assumed. Reimplement protocol facts, not source code. The implementation-relevant source, license and SDK provenance review is complete for O12 on merge of #337; see [SOURCE_PROVENANCE.md](SOURCE_PROVENANCE.md). The pinned SDK integration is exercised by CI as documented in [SDK_PROVENANCE.md](SDK_PROVENANCE.md); actual hub runtime and physical device behavior remain unqualified.

### Open decisions / evidence ledger

| ID | Question | Priority | Resolution gate |
|---|---|---|---|
| O01 | SmartThings daily network compatibility, hub-level Time handling and lower-layer visibility | Critical | WP1/H21/H22 |
| O02 | Initial mode discovery: `0116`, live contact/action exclusivity, `00F7` tag `65`, declaration, conflicting evidence; unreadable settings | High | WP1/WP3/H29 |
| O03 | `0x04`/`0x0B` response visibility, correlation, wake-opportunity grouping and hub queue expiry behavior | High | WP1/WP3/H35 |
| O04 | Static false reliability and event pairing across firmware | High | WP1/WP2/H09 |
| O05 | Profile transitions and Routine continuity; comprehensive bootstrap/fallback usability | High | WP4/H19 |
| O06 | Battery outer type/SDK decoding, unsupported TLV types, tag `0D` firmware hypothesis and unknown tag `1A` | High | WP1/WP2/H29 |
| O07 | Reset-prevention `0000/FFF0` upstream prefix and reply documented (§10.3); verify actual SDK capture, device behavior and need; separate `FCC0/00FC` prevent-leave candidate (not in upstream P100); no blind writes | High | WP1/H32 |
| O08 | Advanced calibration safety, firmware support, angle/duration semantics; remote transmission blocked by §7 delivery gate | High | WP5/H23/H24 |
| O09 | Tilted-window state and posture semantics | Medium | WP1/WP5 |
| O10 | Standard/custom schemas and namespace, sentinel rendering, explicit retry command, declaration and functional-health diagnostics | High | WP4/H30/H31 |
| O11 | Raw XYZ or unidentified diagnostic records | Low | WP1/WP5 if evidence arises |
| O12 | Implementation-relevant source, SDK and code/license provenance: [audit record](SOURCE_PROVENANCE.md) | Closed on merge | [PR #337](https://github.com/ldeora/SmartThingsEdgeDrivers/pull/337), independent review accepted; G3 complete on merge; reassess if new sources/features enter scope |
| O13 | New Lua/SDK test foundation and scoped CI; Hydro precedent | High | WP1a/WP2 and Step C SDK/diagnostic paths exercised by green CI run 49034224387 on commit f9405f0; hardware remains untested |
| O14 | Whether the P100 re-reports sticky action/static values without stimulus, and whether the post-pair baseline delivers contact/action reports (S13 hypotheses from a different Aqara device) | High | H07/H33 and H34 only if native reports are missing |
| O15 | Unhandled Zigbee traffic (Time client requests, OTA queries, cluster-specific commands) and the coverage/semantics of the SDK fallback hook | High | Pinned-SDK fallback test, raw logcat and H30 during tester session |

## 15. Revision history and next step

**0.1.0 — 2026-12-12:** Consolidate agreed architecture, upstream protocol, external firmware leads, prior-driver static audit, diagnostic requirements and test matrix. Clarify limitations of FP300 parser and retry mechanism; explicitly preserve unknown settings, distinguish acknowledgment from verification, propose neutral bootstrap profile, exclude threeAxis pending evidence and gate acceleration/remote calibration on measured behavior.

**0.1.1 — 2026-12-12:** Incorporate independently checked WP0 review. Preserve four architectural principles; merge bootstrap and fallback into one comprehensive profile, define evidence-based discovery, add sentinel preferences and explicit retry, simplify configuration to one outstanding transaction, distinguish application health from online status, add `0D`/`65` telemetry hypotheses and `00FC` candidate, clarify response semantics, repository/ZIP provenance and new testing work. Extend acceptance matrix H29–H32. Pin upstream revisions before WP2; distinguish WP1 feasibility from release soak.

### Review disposition (v0.1.1)

| Review item | Disposition |
|---|---|
| Payload, tags and write example | Confirmed from S2; tag interpretations remain hypotheses, not production mappings. |
| Archive hashes and line numbers | Already pinned in v0.1.0, recalculated; clarify archive vs repository. H2 outlet helper confirmed via repository blob. |
| `00FC` | Confirm FP300 precedent and shared upstream helper; absent from full P100 definition. Observe before any controlled experiment. |
| Initial mode and fallback | Accept combined comprehensive profile. Live reports are candidates, not proven exclusive; S2 includes cached values from both clusters. Declaration is separate from write intent. |
| Apply/retry and state complexity | Accept sentinel UI plus explicit retry proposal; minimal per-setting records/one transaction with sent snapshot retained for correctness. |
| Wake delivery | Accept opportunity-based retries; avoid universal assumptions about parent retention or wake duration. |
| Health, triple tap, posture, aliases | Accept diagnostics and H25 tests; no inactivity alarm, no speculative fingerprint; posture diagnostic throughout. |
| Response and gates | Accept expected `0x04`, distinct 48 h/72 h gates, mandatory O12 before WP2. |
| Test infrastructure | Accept as new scoped work; document Hydro conventions, inspect script before reuse. No exhaustive repository CI inventory claimed. |

**0.1.2 — 2026-12-12:** Second independent review approves WP1/WP1a subject to maintainer sign-off; incorporate non-blocking refinements. Record exact upstream reset handshake and source blob identifiers, require global diagnostic handlers, qualify bounded fresh-setting chaining and optional multi-attribute writes, distinguish mode controls and prefer labelled enum sentinels, clarify repository provenance, and expand H16/H31/H32 and automated test requirements. Keep O12 and feasibility gates unchanged.

**0.1.3 — 2026-12-12:** External tester constraint changes AD-04 sequencing. Combine diagnostics and best-effort features in a single private alpha, retain evidence classifications and the safety/qualification gates, pin core and advanced converter sources, move the hardware feasibility gate to external alpha before public distribution. See DEVELOPMENT_PLAN.md for explicit provisional feature behavior and review sequence. WP1a merged in #325. No physical SmartThings P100 results are available.

**0.1.4 — 2026-12-12:** Record Step C implementation baseline: official SmartThings APIv22 0.63.x library release pinned by tag commit and SHA-256; scoped CI downloads and verifies the artifact; actual integration-test cases cover global report dispatch, read/write/default response parsing, Float32 and OctetString decoding, manufacturer-specific read/write SDK builders, message field/length checks, official test-only send path, passive lifecycle and no-radio-send production behavior. Add the exact Aqara/lumi.vibration.agl002 fingerprint and passive driver skeleton; document sanitized diagnostics and Basic firmware capture. No production profiles/capabilities/preferences or hardware qualification are included yet; SDK CI must be green before claiming SDK test completion.

**0.1.5 — 2026-12-12:** Record successful pinned SDK CI qualification for Step C (run 49029404601 on commit 4968c8a: Lua fixture and SDK integration jobs; run 49029404558: documentation links and workflow validation). Tighten Read Attributes Response normalization so a missing ZCL status cannot be treated as success, with an SDK-adapter regression test. Update implementation and qualification status; no physical hub or P100 hardware qualification is claimed.

**0.1.6 — 2026-12-12:** Resolve the Step C lifecycle review finding: register the correctly named `driverSwitched` handler, reinitialize local state, mark PROVISIONED without radio traffic and test dispatch through the official SDK with a capability-bearing prior profile. Record the mandatory Step D profile assignment on driver switch. Record the separate pre-write gate from the SDK sequence review: APIv22's builder `seqno` is not proven to be the on-air transaction identity; Step B response correlation and late-response protection must be corrected before any writes are connected. Step C CI passed on commit f9405f0 (run 49034224387; documentation links run 49034218279). No physical hub or P100 hardware qualification is claimed.

**0.1.7 — 2026-12-12:** Make the metadata-only correlation limitation explicit: without a verified on-air sequence or lower-layer token, a duplicate response can be ambiguous if it arrives during a later transaction with the same signature. Require stack-level single delivery/duplicate suppression to be observed during hardware qualification; otherwise keep writes disabled. This limitation is recorded in the alpha plan, testing notes and response-correlation specification.

**0.1.8 — 2026-12-12:** Record the Step B response-correlation correction in PR #329: match the single outstanding write by endpoint, cluster, response command/original command, manufacturer context and timeout window; treat builder and received ZCL sequence values as diagnostics only; replace sequence quarantine with a durable 130-second response-signature guard; and identify local send attempts independently. The software gate for connecting a bounded sender in Step D/E is closed. Hardware qualification must still verify APS duplicate suppression and very-late response behavior; a response arriving after the guard expires can remain ambiguous.

**0.1.9 — 2026-12-13:** Record the first Step D increment in PR #330: define the comprehensive profile and six custom capability contracts/presentations under the existing `oceancircle09600` namespace; map valid semantic observations to standard/custom capability events; preserve repeated actions and triple-tap Button semantics; add the read-only diagnostic summary and local-only operating-mode confirmation; and request comprehensive-profile migration on `driverSwitched` before marking provisioning complete. Capability registration remains a maintainer-side account operation. No hardware-setting preferences, write sender, package installation or SmartThings hardware qualification is claimed.

**0.1.10 — 2026-12-13:** Incorporate the independent PR #330 review. Correct all seven detail-view enum layouts to SDK-supported state/list structures; combine operating-mode state and command into one list; put contactSensor first in the profile; publish Button metadata, mode and persisted diagnostics after profile migration and on restart; avoid duplicate init/driverSwitched metadata requests and cap persisted profile-migration attempts at two; force repeated operating-mode confirmations to emit state changes and re-emit the current value on rejection; hide diagnostic and secondary mode-evidence events from History; share one capability-support helper; and exercise all six custom capability schemas through the pinned SDK mock capability channel. Registration remains blocked pending final review and account-level presentation verification.


**0.1.11 — 2026-12-13:** Add acceptance cases H33 (idle soak: no unstimulated action or Button events, without plain last-value deduplication) and H34 (conditional, default-off reporting-configuration contingency with change-only intervals; never `3600` or `0xFFFF`, never automatic). Register the Aqara W100 Edge driver as source S13 and open O14. Both cases are hypotheses taken from a different Aqara device; no P100 behavior is claimed and no code is reused.

**0.1.12 — 2026-12-13:** Implement Step D2: add all nine hardware-setting preferences with non-writing defaults (including report-interval sentinel 0), detect only explicit changes from previously stored values, expose configuration status and failed-setting retry, and connect the complete bounded wake-aware Zigbee sender with persist-before-send reservation, transaction-specific timeout handling and stale-callback protection. Add visible matching/unmatched response diagnostics and tests for preference normalization, retries, timeout/clock rollback, sender failures and explicit-intent-only writes. H35 is the supervised first physical write in the tester session; no separate master write switch is used.

**0.1.13 — 2026-12-13:** Resolve the circular write gate: the complete write path ships in the alpha, and the duplicate/very-late response check becomes the supervised first write in the tester session (H35) rather than a precondition for the build. No separate master write switch; non-writing sentinels and explicit preference changes are the control, and a duplicate or ambiguous response stops further configuration changes. Public distribution still requires the H35 result. Define alpha distribution gates G1–G7 in DEVELOPMENT_PLAN.md, including a concrete completion criterion for custom capability registration and app verification, and require the H34 experiment switched off in the Step E build.

**0.1.14 — 2026-12-13:** Move the idle soak (H33) to the end of the tester session so issues found in functional testing can be fixed while it runs; require it in the mode the tester keeps (other mode optional), allow it to coincide with quiet stretches of the 48 h observation, and ask the tester to note any unstimulated event throughout the session.

**0.1.15 — 2026-12-13:** Step E implements the default-off H34 reporting contingency with independent targets, a shared wake budget, a bounded late-response guard, explicit recovery of non-final attempts, Bind Response evidence, and separate projection of preference rejections and H34 results. The H34 hypothesis remains unqualified on physical P100 hardware; H35 and H33 retain their agreed positions in the tester session.

**0.1.16 — 2026-12-13:** Add an explicit, expiring diagnostic mode read (FCC0/0116 only), shared wake/transaction budget, no polling or automatic replay, durable cooldown and visible read outcome. Add separately default-off verbose metadata diagnostics without payload values or extra Zigbee traffic. Read support and hub delivery still require physical qualification. H35 and H33 remain unchanged.

**0.1.17 — 2026-12-13:** Clarify that a diagnostic mode read is direct configuration evidence: a contrary valid observation latches a conflict, blocks mode-dependent settings and requires explicit confirmation, rather than silently discarding the evidence. Report the conflict at read time in Diagnostics and distinguish reservation failure from frame construction failure. Request the read when settings and H34 are idle. No change to the mode engine's existing evidence rules, radio policy or alpha gates.

**0.1.18 — 2026-12-13:** Implement independently default-off native acceleration from valid object-mode movement/static-true report pairs. Preserve exact repeated actions, prohibit synthetic states, invalidate session-local pairing across preference/mode/lifecycle changes, and expose stale-state evidence in Diagnostics. The same comprehensive profile contains accelerationSensor for alpha testing; H09/H25 and O04 remain hardware gates. No extra radio traffic or new custom capability ID.

**0.1.19 — 2026-12-13:** Clarify that experimental acceleration monitoring accepts either declared or live-inferred object mode, without weakening write authorization. Include the UTC active-since timestamp in Diagnostics, stable across repeated movement and cleared on pair completion/invalidation. H33 retains and records the intended qualified acceleration configuration and requires no unstimulated native acceleration transitions when enabled. No timer or hardware traffic added.

**0.1.20 — 2026-12-13:** Implement supervised default-disarmed H32 reset prevention using the immutable S11 Basic FFF0 protocol facts. Explicit one-shot arm/cancel, prior matching request evidence, exact live trigger, shared wake/transaction budget, typed SDK reply, reserve/persist-before-send, separate response diagnostics and durable guard. Physical need and effectiveness remain O07/H32; no automatic reset or prevent-leave intervention.

**0.1.21 — 2026-12-13:** H32 diagnostics retain the last two distinct request arrival timestamps and observed interval, invalidated on clock rollback. Document cadence-based supervised arming and immediate explicit re-arm after unsent expiry. Successful Default Response is separate evidence, not acknowledgment; the original deadline remains and only the actual matching Write Attributes Response can acknowledge the write. No change to radio payload, arming window, guard or other alpha gates.

**0.1.22 — 2026-12-13:** Resolve Step E calibration scope using the pre-existing §7 delivery gate. Recheck S3/S4 and official physical guidance S8a; test the candidate 0270 frame only in the pinned SDK without transmission; expose read-only physical calibration instructions and assert no live remote calibration command/intent exists. H23 live transmission remains BLOCKED, H05/H18 physical qualification remains required. No claim of firmware support or bounded downstream delivery.

**0.1.23 — 2026-12-13:** Clarify both reference postures in the in-app physical calibration guidance. H23 additionally requires control of the physical reference at execution: movement-triggered wake opportunities and unscheduled telemetry alone cannot establish that posture. Pin the inspected SDK send signature/forwarding as a fail-closed review gate; no change to the physical-only decision or hardware qualification requirements.

**0.1.24 — 2026-12-13:** Record independent acceptance of the O12/G3 implementation provenance audit in [SOURCE_PROVENANCE.md](SOURCE_PROVENANCE.md) and close O12 on merge of #337. Track final Step E schema reconciliation as the first G4 task, and the maintainer's own-code license decision before public distribution. No hardware status, runtime behavior, schema, delivery gate or release authorization changes.

**0.1.25 — 2026-12-13:** Split G4 into pre-distribution maintainer account readback/private package-install qualification (G4a) and real-device app acceptance during the external tester session (G4b). No virtual device or synthetic screenshots. Reconcile the registration procedure with the final Step E contracts and require explicit JSON readback comparison; no capability schema or driver behavior changes.

**0.1.26 — 2026-12-13:** Record live account registration/readback acceptance for all six definitions and six presentations, narrowly normalize the three observed presentation defaults, retire automatic creation after incomplete inventory/duplicate-create evidence, and require a consolidated read-only verification before private packaging. No capability schema, presentation input, runtime, hardware status or distribution authorization changes.

**0.1.27 — 2026-12-13:** Add the alpha-only exact-model `LUMI` fingerprint alias (not evidence of a LUMI unit); expose settled mode transitions and conflicts with explicit recalibration/confirmation guidance and regression coverage for acknowledgment, terminal failure and cancellation; correct the telemetry capture, package tree, read-only registration description and no-chaining statements; record the completed G4a/G5 candidate and add the German tester handover guide. No capability schema, presentation, write-frame or automatic radio behavior changes. The new source still requires packaging before the tester's mode-change qualification.

**0.1.28 — 2026-12-13:** Approve one persisted, one-shot fresh-pairing Bind + change-only Configure Reporting attempt for On/Off and Door Lock; keep setting writes and all restart/update/driver-switch paths passive. Separate pairing correlation from H34 and start the H34 guard at pairing. Convert H34 and FCC0/0116 mode read to explicit send-now operations with button-wake instructions and guarded explicit repeats. Add unhandled-frame diagnostics, raw SDK logcat caveats, exactly-once-per-stimulus H07, supervised action-reporting recovery, corrected coordinator evidence assessment and a revised tester sequence. No P100 hardware result is claimed.

**0.1.29 — 2026-12-13:** Implement AD-05 in the driver template with a transient fresh-add marker consumed once by `doConfigure` (so later provisioning callbacks on existing devices are passive), a durable per-operation one-shot pairing record, persist-before-send Bind/Configure Reporting for both endpoint-1 targets, independent response correlation and a pairing-to-H34 late-response guard. Make H34 and FCC0/0116 explicit send-now operations without consuming unsolicited wake budget; permit explicit H34 repeats after the guard, including acknowledged/ZCL-failed outcomes. Add the SDK unhandled-message fallback with metadata-only counters and no capability events or responses. Add pure-Lua and SDK regression coverage for pairing idempotence, response matching, send-now transactions and Time/OTA/cluster-specific fallback traffic. No P100 hardware result is claimed.

**0.1.30 — 2026-12-14:** Confirm the final AD-05 policy: every delivered `doConfigure` attempts only unreserved operations in a durable commissioning cycle; after all four attempts and the 130-second response window settle, a later `doConfigure` may start a new cycle. Assign distinct explicit ZDO sequences to the two pairing Binds and assert matched responses in the pinned SDK test. Publish Diagnostics on the first occurrence of each previously unseen unhandled cluster/command pair so **Last report** is visible. Repair SDK-test cleanup on failure, reconcile all lifecycle documentation and add cycle-settlement and first-occurrence publication regression tests. No P100 hardware result is claimed.

**0.1.31 — 2026-12-14:** Record squash-merges of PR #343 and PR #344 into `main` (merge commits `6314a1f` and `91d630f`) and successful main-branch Lua fixture, pinned APIv22 SDK integration and documentation-link workflows for both commits. Mark the `20c0ab2` package as the superseded platform-validation candidate; require fresh read-only capability verification, replacement candidate packaging and maintainer-hub installation from the integrated main head before mode-change qualification. No P100 hardware result or public-release authorization is claimed.

**0.1.32 — 2026-12-17:** Field-test corrections after T5–T7 (§4.4): answer the P100's Time-cluster read (UTC, zero offsets, unsupported status for other attributes); treat any unsolicited sensor frame, not only a recognized report, as a wake opportunity for one queued setting; reply automatically to the exact Basic `FFF0` reset-prevention request within the existing H32 bounds; accept manufacturer code `0x115F` on pairing and H34 Configure Reporting responses; show key troubleshooting diagnostics in device History. Pure-Lua and pinned-SDK tests updated and extended. No capability re-registration needed. No P100 hardware result is claimed.
