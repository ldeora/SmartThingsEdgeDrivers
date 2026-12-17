# Aqara P100 — external alpha development plan

## Decision and baseline

The maintainer cannot currently test with a P100 and requests a best-effort,
full-featured first build for an external tester. This plan amends the sequencing
of AD-04 in technical specification v0.1.3; it does not waive its safety rules
or turn externally observed protocol facts into SmartThings hardware results.
WP0 (#324), WP1a (#325), WP2 (#327), Step C (#328), the Step B response-
correlation correction (#329) and Step D1 (#330) are merged baselines. PR #330
adds the comprehensive profile, six custom capability contracts/presentations,
read-only event projection and driverSwitched profile migration. PR #331
implements explicit hardware preferences, retry/status controls, visible
matching/unmatched response diagnostics and the complete bounded wake-aware
sender for the private alpha. There is no master write switch; only explicit
preference changes create intent. PR #332 adds the default-off H34 reporting
contingency. PR #343 (merge commit `6314a1f`) and PR #344 (merge commit
`91d630f`) are now squash-merged into `main`. Main-branch CI passed for both
merge commits: Lua fixtures, pinned APIv22 SDK integration and documentation
links (Aqara P100 runs #297 and #298). PR #343 adds the alpha-only exact-model
LUMI fingerprint alias and clearer settled-mode/conflict diagnostics. PR #344
implements persisted `doConfigure` commissioning cycles, distinct Bind
sequences, send-now H34 and FCC0/0116 diagnostics, and first-occurrence
unhandled-frame Diagnostics publication. H34 remains default-off; H35 remains
the supervised first setting write. The earlier `20c0ab2` package is a
superseded platform-validation candidate; it must not be handed to the tester
as the final build. The replacement candidate must be packaged from the
integrated `main` head `91d630f` after fresh read-only capability
verification, then assigned privately and installed on the maintainer's hub.
No P100-specific hardware qualification is claimed yet.

**Field-test corrections (specification 0.1.32, 2026-12-17).** Tester runs
T5–T7 on a SmartThings v3 hub produced one report after pairing and then
silence, and a queued setting was most likely never sent because only a
recognized report could open a wake. Research found that the P100 reads the
hub's Time cluster after joining and on rejoin and that Aqara hubs answer it.
The driver now answers that read, treats any unsolicited sensor frame as a
wake opportunity for one queued setting, replies automatically to the exact
`FFF0` reset-prevention request within the H32 bounds, accepts manufacturer
code `0x115F` on Configure Reporting responses and shows key troubleshooting
diagnostics in device History. See TECHNICAL_DOCUMENTATION.md §4.4. No
capability re-registration is needed. These changes are not yet hardware-tested.

Build one private alpha (working version 0.1.0-alpha.1) through small
reviewed PRs. Do not distribute intermediate development builds to the tester.
Keep one package identity and comprehensive profile for the first alpha,
with optional mode-specific presentation after real platform qualification.
Do not require re-pairing for driver upgrades. No stable/public release claim.
A complete implementation is a goal, not a claim that the sensor or SDK is bug-free.

## First candidate feature contract

| Feature | Initial alpha policy |
|---|---|
| Pairing and lifecycle | Exact Aqara/lumi.vibration.agl002 fingerprint plus alpha-only LUMI alias for the same model; every delivered `doConfigure` attempts only operations not yet reserved in the persisted commissioning cycle. Four independently persisted-at-most-once operations: distinct-sequence Bind and change-only Configure Reporting for On/Off and Door Lock; no setting writes. Repeated `doConfigure`, restart, driver update and `driverSwitched` do not replay attempts in the active cycle; after all four attempts and the 130-second response window settle, a later `doConfigure` may start a new cycle. No fresh-add marker. |
| Battery and voltage | Only genuine complete valid 00F7 fields; separate percentage/voltage, no estimation |
| Contact and action | Native contact from valid live reports and standard button for triple tap, custom exact action; no sticky read events |
| Orientation, static and posture | Native reported values via meaningful custom states/events; posture diagnostic |
| Acceleration | Standard accelerationSensor in comprehensive alpha profile; independently default-off movement/static-true pairing in declared or live-inferred object mode. No synthetic inactive timer, initialization or polling. Diagnostics includes active-since UTC and identifies stale cached state; H09/H25 gate reliable use |
| Mode discovery | Comprehensive profile; explicitly declared current mode or provisional evidence from matching native reports/direct 0116 values; label provenance; contrary live report invalidates inference but preserves explicit declaration; contrary direct configuration evidence invalidates mode; tag 65 diagnostic only |
| Nine configuration settings | Non-writing sentinels, explicit intent, mode first, bounded wake-aware single transaction, ack distinct from observed state; no default apply |
| Reset prevention | Since 0.1.32: automatic one-shot reply to each exact live FFF0 request within the H32 bounds (one slot, 130-second guard, no queueing or retry). The supervised path remains: explicit H32 arm/cancel requires prior exact passive FFF0 evidence and maintainer approval for hardware intervention. One reply on a fresh matching report within 120 s; observed cadence aids supervised arming, unsent expiry permits immediate explicit re-arm. Separate response diagnostics distinguish generic Default Response success from write acknowledgment; shared budget and durable guard. No unconditional writes or 00FC intervention |
| Advanced tilt and duration | Implement candidate typed mappings from pinned external converter; show as provisional, only emit actual valid reports, no fake defaults; test units/reference frame |
| Calibration | Physical button calibration with read-only in-app guidance. S4 remote 0270 candidate tested offline only; live sender excluded by the existing bounded-delivery gate (H23 BLOCKED), not an unfinished alpha command |
| Functional health and firmware | Log general traffic, 00F7, genuine application events, Time-cluster reads (answered since 0.1.32) and unhandled cluster/command pairs separately; no inactivity alarm; Basic firmware metadata when observed; use SDK raw logcat for frames not routed to Diagnostics |
| Refresh/Identify | Explicit send-now diagnostic read of FCC0/0116 only; tester presses the button within 2–3 s. A matching response proves reachability; silence is inconclusive because read support and sleepy delivery are unqualified. Direct contrary mode evidence blocks mode-dependent settings until explicit confirmation. No polling, sticky action reads or Identify |
| Profile migration | Use the comprehensive profile for both modes; D1 migrates an existing device to it on driverSwitched. Defer mode-specific profile switching unless platform migration and Routine continuity are qualified |
| XYZ, tilted-window state, OTA, 00FC write | Diagnostic research only; no unsupported feature claims or custom OTA server |

### Mode evidence during alpha

To avoid a deadlock where hardware evidence is required before the tester
can observe any capability events, use the following conservative provisional
policy in the comprehensive profile. Valid *unsolicited* mode-relevant reports
may establish provisional mode from unknown, based on the upstream and external
converter definitions; explicitly declared mode may also enable applicable
reports. Direct 0116 value 3/5 is observed configuration, not guaranteed active
mode. Do not infer from cached/read contact or action, tag 65, defaults, or
an acknowledgment alone. Incompatible live evidence invalidates an inferred
mode; for an explicit declaration, record the contrary report and suppress only
the incompatible event, preserving monitoring in the declared mode. Contrary
direct 0116 evidence invalidates either source. No automatic mode write.
A queued but unsent mode request does not interrupt monitoring. Suppress
ambiguous mode-dependent emission from the first possible transmission
(reservation) until the request settles and the user explicitly recommissions.
Cancellation before any reservation leaves the earlier mode intact; after a
possible send it does not. Test conflicts and stale events. Following a large
clock rollback, the first otherwise eligible frame only rebases time and is
not a wake opportunity; wait for the next distinct eligible frame before any
send. This is intentional conservative behavior and should be shown in diagnostics.
This permits testing without claiming report exclusivity is proven.
Never use a provisional inference alone to migrate profiles or silently
send mode-dependent settings: require explicit commissioning declaration
or corroborated active mode for those writes.

### Tester controls and diagnostics

Keep experimental reset replies, acceleration pairing and verbose diagnostics
individually disabled by default. Calibration remains physical only; the
remote candidate is excluded from the runtime because bounded downstream
delivery has not been demonstrated. A future remote command requires a
separate reviewed, explicit short-lived action and proof of safe execution.
Reset replies require
prior maintainer approval, the exact upstream request and bounded behavior.
No experimental switch authorizes unrelated writes. Acceleration is provisional
and must never invent a state; if unsafe or unreliable, leave it disabled.
Keep the same comprehensive profile and package identity across updates.

Provide a compact read-only app summary (subject to verified capability schema):
last report class/time, telemetry parse status, configuration status, mode
provenance and firmware where available. Screenshots should suffice for common
findings. For the revised supervised tester session, start CLI logcat at the
beginning so raw SDK receive lines are available for unhandled traffic; this
is not a normal-use prerequisite. Never expose raw identifiers, address/key
bytes, secrets or unsanitized frames in the app summary or exported logs. Map SmartThings enum preference
strings explicitly to canonical values before calling the typed settings encoder.
Step D1 provides a distinct local-only **Confirm operating mode** command so
a tester can recommission the currently selected mode without changing a
preference away and back. The command must not write 0116 or imply hardware
verification by itself.

### Boundaries

Keep passive startup non-writing; do not make a reset-prevention reply an
implicit exception. Use real SDK builders and explicit global handlers;
separate SDK adaptation from pure semantics. Only a received real report
can become a momentary event. No code copied from third-party converters;
reimplement documented protocol facts. Check actual capability schemas and
namespace before any custom registration; review registration separately.
No public channel assignment, firmware distribution, hardware certification,
or promise of perfect compatibility.

## Review sequence (internal PRs, one tester build)

| Step | Scope | Offline exit requirement |
|---|---|---|
| A | Specification amendment, pinned protocol sources, pure TLV/battery decoder and typed setting contract | Strict fixtures, negative cases, no SDK dependency |
| B | Pure report classification, mode evidence, configuration transaction engine | Invalid inputs, repeated events, stale responses, restart, retry exhaustion, per-device isolation |
| C | Real Edge SDK adapter, global capture, lifecycle and exact fingerprint | Pin an official SmartThings Lua library release; real integration framework dispatch, message construction and test-only send-path checks, strict supplemental mocks, passive no-send invariant |
| D | Comprehensive profile, native/custom capability definitions, preferences and provisional advanced readings | Actual schema verification, package/profile consistency, driverSwitched migration from an existing profile, no fake defaults, UI limitations recorded; complete bounded sender ships in the alpha using Step B correlation and persist-before-send; H35 is the supervised first hardware write, not a pre-build gate |
| E | Controlled refresh/reset/calibration experiments as safely supportable, including the default-off reporting-configuration contingency (H34), diagnostics, tester guide, candidate assembly | Review, green CI, installable private build containing the complete write path and H34 switched off, short checklist and known limitations |

### Step C implementation status (PR #328 squash-merged; CI green; independent review complete)

PR #328 was squash-merged into `main` as `8fbaf960b8a8ea01520da80f5e1c5513a41d469b`. The current Step C implementation adds the driver entry point and template, the exact
Aqara/lumi.vibration.agl002 fingerprint, passive lifecycle handlers and global
capture for Basic, On/Off, Analog Input, Door Lock and Lumi. Each cluster
registers Report Attributes, Read Attributes Response, Write Attributes
Response and Default Response handlers. At the Step C baseline, the passive lifecycle did not bind, configure
reporting, read or write Zigbee attributes; `doConfigure` and `driverSwitched`
marked local provisioning complete without radio traffic. The approved AD-05 policy supersedes the Step C passive `doConfigure`
behavior: every delivered invocation checks the persisted commissioning
record and attempts any of the four operations not yet reserved. There is no
fresh-add marker. `init`, restart, driver update and `driverSwitched` alone
remain radio-passive. Once all four attempts and the 130-second response
window have settled, a later `doConfigure` may begin a new cycle. `driverSwitched` also resets ephemeral runtime state; it
deliberately leaves the prior profile unchanged in Step C. PR #330 requests
`aqara-p100-comprehensive` on this event before marking the migration complete.

The SDK adapter normalizes actual SDK ZCL records into the pure classifier,
feeds the transaction response correlator, captures Basic firmware metadata,
and persists a durable snapshot separately from ephemeral runtime state.
It uses the official manufacturer-specific SDK read/write builders to
construct candidate messages. The test exercises the official device:send
path; production code does not send them in Step C. Diagnostics
retain message/record metadata, telemetry status, firmware identifiers and
last application event separately; raw frames and enclosing telemetry payloads
are not logged. The TLV diagnostic formatter redacts types F0/F1 independent
of tag and never prints opaque bytes.

The official APIv22 0.63.x library release is pinned in SDK_PROVENANCE.md by
tag commit and published SHA-256. A scoped CI job downloads and verifies that
artifact, then runs the official integration-test framework against report
dispatch (including a framework-delivered driverSwitched event with a
capability-bearing prior profile), response-body parsing, Float32 and
octet-string representations, manufacturer-specific read/write message
construction and test-only send, endpoint-2 capture, response-sequence
diagnostics and passive no-radio-send behavior. The final PR-head CI run 49034938219 passed both lua-fixtures and sdk-integration
on commit 5471da7; the separate documentation-link workflow (run 49034938242)
also passed. Independent re-review is complete. At the Step C baseline, the fingerprint referenced the planned comprehensive
profile and no profile YAML, capability definitions, preferences or app
events were present. PR #330 begins Step D by adding the comprehensive profile,
capability contracts/presentations, read-only event projection and profile
migration. Hardware-setting preferences and the bounded write sender remain
for the next Step D increment.


### Step B response correlation: implemented; hardware qualification remains

The independent Step C review found that the official APIv22 SDK's ZCL header
builder initializes `seqno` to `0x00`, and `ZigbeeDevice:send` passes the
message to the native channel without rewriting it. The value returned by
`zigbee.sequence(message)` is therefore only a builder-header observation,
not a verified on-air transaction sequence. The Step B correction in PR #329
removes sequence equality from transaction matching: the builder hint and
received response sequence are retained separately as diagnostic evidence.

The engine correlates the single outstanding write by endpoint, cluster,
response command (Write Attributes Response) or Default Response original
command (`0x02`), manufacturer code (or the explicit manufacturer-flag-absent
case), and the response timeout window. A per-attribute error must identify
the exact target attribute; a success-only response is accepted only because
there is one outstanding write. Missing manufacturer metadata or a different
code remains ineligible. The durable response-signature guard is keyed by
endpoint/cluster/manufacturer, so it conservatively holds back every setting
write for this device. It is installed at reservation for 130 seconds and is
cleared early by a valid correlated response. It survives timeout, uncertain
local send, restart and clock rollback; attempt identity rejects stale local
send-failure callbacks. PR #329 tests the metadata matching, guard and restart
behavior.

The remaining limitation is narrower than the guard window: after the
130-second guard expires, a response more than 130 seconds late could arrive
while a later write with the same response signature is outstanding and be
mistaken for that write's response. Zigbee APS duplicate suppression is
expected to discard duplicate frames, but this has not been qualified on a
physical hub/P100. The first low-impact write is therefore supervised as H35
inside the alpha session. If a duplicate or ambiguous response is observed,
stop further configuration changes and preserve the evidence. This does not
block assembling or distributing the private alpha to the one tester.

The software response-correlation engine and bounded sender are implemented.
Writes ship in the alpha without a separate master switch: only a previously
stored preference change creates a setting intent, and every setting defaults
to the non-writing preserve sentinel. The sender waits for an eligible
unsolicited application frame, persists its reservation before exactly one
send, allows one outstanding transaction and uses the existing bounded
attempt/timeout policy. H35 checks the residual duplicate/very-late-response
risk during the tester session, not before the build.

### Write enablement in the alpha

Writes ship in the alpha. The tester's P100 is the only available hardware,
so the duplicate/very-late response check cannot precede the alpha; it is a
step inside the alpha session (H35), not a separate build or release stage.
Before broad use, the tester performs one supervised write of a low-impact
setting (sensitivity or detection interval) and confirms in the diagnostics
view exactly one matching response. If a duplicate or ambiguous response is
observed, further configuration changes stop until a stronger correlation
signal exists. Public distribution and stable promotion require this result
on recorded hardware.

No separate master write switch is added: every setting preference defaults
to a non-writing "keep device setting" sentinel and a write is only sent after
an explicit preference change, so stopping configuration changes is the
disable mechanism. The risk being checked is bounded: with one outstanding
write per device, a late duplicate can at worst mark a later write to the same
signature as acknowledged early. Observed/verified values stay independent
from acknowledgment, and stale responses cannot settle newer attempts.

### Step D1 — comprehensive profile and read-only event projection (PR #330)

The first Step D increment adds `profiles/aqara-p100-comprehensive.yml`, the
six proposed custom capability definitions/presentations, and a registration
script pinned to the existing `oceancircle09600` namespace. The profile uses
standard battery, voltageMeasurement, contactSensor and button capabilities;
custom capabilities represent exact action, orientation, diagnostic posture,
provisional advanced measurements, mode evidence and read-only diagnostics.
The driver projects only classified events, emits repeated action events with
`state_change = true`, and maps triple tap to both exact action and standard
Button events. Contact is first in the profile to prioritize the contact
state on the generated device card. Detail-view enums use the SDK-supported
state layout; the operating-mode selector combines its command and current
state in one list. D1 excluded native acceleration; the later Step E opt-in
increment includes accelerationSensor for hardware qualification without
adding motionSensor or inventing inactive states.

The local-only `confirmOperatingMode` command records commissioning evidence;
it never writes `FCC0/0116`. On `driverSwitched`, the driver makes one metadata request for the
comprehensive profile and `PROVISIONED` state; `init` does not issue a
competing request. After the platform applies the profile, `infoChanged`
re-emits Button metadata, mode state and persisted diagnostics. Subsequent
`init` events do the same after resetting ephemeral event-deduplication
state. Migration attempts are persisted and capped at two, preventing an
unbounded retry loop if the profile remains rejected. This preserves the
existing device identity and durable engine state. It does not bind, configure
reporting, read or write Zigbee attributes. Diagnostic attributes and the
secondary observed-mode/evidence attributes are emitted with hidden visibility
so changing timestamps do not flood device History. Custom capabilities are
proposed but must be registered in the maintainer's SmartThings organization
before packaging; CI validates their local contracts, not account-level
registration.

D1 was intentionally read-only. Step D2 adds nine explicit preference
controls: eight labelled enum preferences with a non-writing `preserve`
default, plus an integer report interval where 0 means preserve and 5–300
seconds are accepted. Missing prior preference values never create intent;
only a detected change from a previously stored value is queued. The
Configuration capability now exposes a read-only status summary and an
explicit `retryPending` command that resets only failed, still-managed
settings. It does not retry defaults or calibration.

The sender runs only after an eligible unsolicited application frame, allows
one outstanding transaction and one send per distinct wake opportunity, and
persists the reservation/response guard before sending exactly once. It uses
the existing four-attempt budget and 10-second response timeout. Timeouts do
not autonomously retry; a later distinct wake or explicit retry is required.
The Configuration capability exposes status and retryPending; the Diagnostics
view shows the last write outcome, matching-response count, and any later
unmatched response with the same endpoint/cluster/manufacturer signature.
There is no master write switch. Preserve defaults and missing previous
preference values create no intent.

The account-level capability definitions must not be registered until the
final Step E schema is accepted, because the registration script never
overwrites existing definitions or presentations. Hardware duplicate
suppression, very-late-response behavior, actual wake timing, app preference
rendering and the need for a further physical press are checked during the
supervised tester session, not treated as preconditions for the private alpha.

Parallel review is possible; merge each self-contained increment before
candidate assembly. The independent reviewer accepted the implementation-relevant
source, SDK and license provenance audit in [SOURCE_PROVENANCE.md](SOURCE_PROVENANCE.md);
O12/G3 closed with the merge of #337. PRs #343 and #344 are now merged into
`main` at `91d630f`; both merge commits passed the scoped Lua fixture, pinned
SDK integration and documentation-link workflows. The earlier `20c0ab2`
package is retained as historical platform-validation evidence, not the
tester-facing build. Build the replacement candidate from the integrated
`main` only after a fresh read-only capability verification; then install it
on the maintainer's hub and record the returned driver ID/version. Do not
distribute an intermediate rebuild or start H35 without the supervised
tester session. Do not block offline preparation on unavailable hardware.
Features without a defensible safe implementation stay disabled or
diagnostic-only, even if desirable.

## Alpha distribution gates

The earlier private candidate `20c0ab2` was packaged, assigned and installed
on a hub on 2026-12-13 for platform validation; this does not constitute
completed tester handover or P100 qualification. PRs #343 and #344 are now
merged into `main` at `91d630f`, and both main-branch CI runs passed. The
earlier package is superseded; the replacement candidate has not yet been
packaged or installed. G1–G3 are complete. G4a account registration/readback
is complete, but the fresh read-only verification and installation of the
replacement candidate remain pending. G5 is complete only for `20c0ab2`;
repeat candidate assembly for the integrated main build. G6 guide/checklist
content is prepared; handover with the replacement candidate remains pending.
G7 maintainer sign-off remains pending until current-candidate assembly and
G6 are complete. G4b is real-device acceptance during the external alpha,
not a pre-distribution gate. The maintainer has no P100; no virtual device,
simulated screenshots or separate layout fixture is required.

| Gate | Requirement |
|---|---|
| G1 | **COMPLETE 2026-12-14.** Steps A–E and pre-handover corrections are merged as reviewed increments, including #343 and #344; no intermediate build is to be distributed. |
| G2 | **COMPLETE for main `91d630f`.** The main push workflows passed for merge commits `6314a1f` and `91d630f`: Lua fixtures, pinned APIv22 SDK integration and documentation links. Re-run the scoped CI on any later candidate source change. |
| G3 | **Complete on merge of #337.** O12 independently accepted: [implementation-relevant source, SDK and license provenance audit](SOURCE_PROVENANCE.md); protocol facts reimplemented, no third-party implementation identified in scoped review |
| G4a | **Account registration/readback COMPLETE 2026-12-13.** All six version-1 definitions and presentations were read back and matched; the consolidated verifier passed on `f9a6a80`. #343/#344 change no capability schema or presentation. Before packaging the replacement candidate, rerun `./aqara-p100/scripts/register_capabilities.sh --verify-only` on current `main`; no resource creation/update is needed. Install the replacement package on the maintainer's hub as part of G5. |
| G4b | Tester, at the beginning of the real-device session after pairing: inspect detail view, preferences, contact card (once a real state is reported), confirm actual existing mode locally and check selector settling, Action/Configuration Routine conditions and applicable command controls. Record screenshots of actual available data as useful; verify report-dependent attributes and supervised command behavior as their functional cases run. Continue unaffected tests on a presentation failure; do not bypass safety or invent sensor values. No virtual device. This is not a pre-distribution gate. |
| G5 | **COMPLETE for historical candidate `20c0ab2` only.** That package was uploaded, assigned to `ARoedl SmartThings Edge Drivers` and installed on hub `bccf8932-54cb-41f3-b047-813733182069` (driver ID `8441c143-f9be-4fd8-aaff-a78d9ab801b6`). It predates #343/#344 and is superseded. The replacement built from `main` `91d630f` still needs packaging, private assignment and maintainer-hub installation; record its returned driver ID/version before marking G5 complete. H34 remains default-off; no P100 behavior is claimed. |
| G6 | **CONTENT PREPARED; handover pending.** German quick guide in [TESTER_GUIDE_DE.md](TESTER_GUIDE_DE.md); the single H01–H35 acceptance matrix (including H33 and H35) is in §13 of [TECHNICAL_DOCUMENTATION.md](TECHNICAL_DOCUMENTATION.md), with execution guidance in [TESTING.md](TESTING.md). The guide is reconciled with the merged commissioning-cycle behavior. Send it together with the replacement candidate's exact driver version/channel and installation instructions; do not ask for H35 before a supervised session is arranged. |
| G7 | **PENDING.** Maintainer sign-off after G1, G2, G3, current-candidate G4a/G5 and G6 (G4b pending tester). Record the outstanding own-code license decision before any public distribution; it is not a private-alpha blocker. |

Startup stays non-writing in every build, and every experiment stays
individually disabled by default (reset reply, acceleration, verbose
diagnostics, H34). Remote calibration has no live control or intent in this
alpha; the in-app physical instructions are read-only.

## One external alpha session

Give the tester a private invitation, a short installation/commissioning
guide and a single checklist. Record exact hub model/firmware, sensor firmware,
driver version, existing protocol and mode, and the known router path (up to
the three routers involved; distinguish observed from inferred topology).
Ask which physical actions the tester performed during the original session.

### A. Isolate the Zigbee route with the original driver

Do not treat simply moving the sensor closer as a route test. A sleepy Zigbee
end device normally remains attached to its existing parent router until it
loses contact with that parent. To test a direct connection, start logcat,
delete the sensor in SmartThings, and pair it again directly beside the hub
using the original driver (without AD-05 pairing-time configuration). Confirm
the actual mode locally and repeat the same physical contact/action checks.
Record each action and whether an event arrives.

If reports now arrive, the previous route is the leading explanation. Record
that evidence and stop before applying the new automatic configuration to a
device that now works. If reports still do not arrive, the route is less
likely to be the cause and the driver change is the next test.

### B. Test the provisioning-cycle configuration

Install the integrated private alpha candidate built from main `91d630f`.
A normal update to an already-provisioned device
does not itself deliver `doConfigure`; the pinned SDK dispatches it during
provisioning/rejoin while the device is not yet marked provisioned. No
fresh-add marker is required. For a deterministic test, delete the sensor
again and pair it directly beside the hub with logcat already running. The
driver makes one persisted attempt for each of four operations: distinct-
sequence Bind and change-only Configure Reporting for endpoint-1 On/Off
(`0006/0000`, Contact) and Door Lock (`0101/0055`, Action). It does not write
mode or other sensor settings. Record the Bind and Configure Reporting
responses separately. A Bind response is matched only if its ZDO sequence
matches; silence or an unmatched response is inconclusive.

A later `doConfigure` can continue operations that were never reserved in
the current cycle. It will not replay an attempted operation. Once all four
operations have been attempted and the 130-second response window has
settled, a subsequent `doConfigure` starts a new cycle, allowing a factory-
reset sensor to be recommissioned even if its SmartThings device card remains.

### C. Explicit diagnostics and remaining acceptance

If native reports are still missing after AD-05, explicitly run the send-now
FCC0/0116 liveness read and press the sensor button within 2–3 seconds.
Record a matching response, ZCL error or timeout; silence is inconclusive.
Then explicitly send H34 for each target that still lacks native reports,
pressing the button within 2–3 seconds of each command. H34 sends immediately;
wait at least 130 seconds before an explicit repeat. No automatic retries
occur. Record whether reports begin and require exactly one event per
physical stimulus under H07.

If neither provisioning-time configuration nor the explicit diagnostics produces
useful evidence, preserve raw SDK receive/logcat evidence and the exact hub
model/firmware. Do not confuse a missing Diagnostics entry with no received
frame; inspect unhandled Time, OTA or cluster-specific traffic. Do not assume
the hub's Time-cluster behavior.

After reporting tests, perform the supervised first setting write (H35) of
one low-impact setting and confirm exactly one matching response. If a
duplicate or ambiguous response appears, stop further configuration changes
and preserve the evidence. Only after a clean H35 result test other settings,
mode changes, both modes, physical calibration, optional advanced
observations and Routines. Throughout the session, note any action or Button
event that appears without physical stimulus. Run H33 idle soak last, after
functional tests: leave the sensor untouched for at least six hours in the
mode the tester will keep, spanning at least one telemetry report. Telemetry
cadence is unmeasured; absence of telemetry within 90 minutes alone proves
nothing. Zero unstimulated action or Button events is required. Keep
acceleration enabled during H33 if qualified and intended for normal use in
the kept mode; otherwise leave it disabled. Record the preference and
starting native/diagnostic state; if enabled, zero unstimulated native
acceleration transitions are also required. The soak may overlap quiet
stretches of the 48-hour observation; a soak in the other mode is optional.
Request sanitized screenshots and logs privately; never publish raw logcat
with payloads or network addresses.

Record failures as evidence, not tester error. Preserve settings and identity
on upgrades; publish a targeted corrected build only if necessary. Observe
actual events before and after the ~24 h and ~48 h boundaries without
rejoining/restarting to mask a failure. The 48-hour feasibility gate still
blocks public distribution or stable promotion. Use the existing hardware
acceptance matrix selectively for useful tester coverage; additional
observation beyond 48 hours is welcome but does not require a separate
fixed-duration release stage. Keep release management light: reviewed
changes, green tests, private channel updates and documented hardware
findings. Do not promise automatic delivery timing; verify update arrival and
retained identity/preferences with the tester. No claims of a second hub
generation or firmware combination until exercised.

## Source and validation status

S3/S11 at `cb559f9d1eb45c4a32198226c42f2b27b67c21ef` match both previously
reviewed blob hashes; S4 at `3219cffe028d0e99d25b217d18c6e0b77ed16902`
documents firmware 0.0.0_0024 and advanced fields. No LICENSE file is
present at the checked LICENSE path; the reviewer also found no license file
at that revision. Reimplement protocol facts only. The 37-byte telemetry
example is preserved from the original Z2M issue body in WP1a.
The official Edge SDK provenance is pinned in SDK_PROVENANCE.md; its SDK
integration and fixture CI are green on the merged Step C baseline. PR #331
adds the Step D2 write path and response diagnostics; PR #332 implements the
default-off, per-target H34 reporting contingency. PR #333 added the
FCC0/0116 diagnostic read and default-off verbose metadata preference. PR #344
implements the approved AD-05 persisted `doConfigure` commissioning cycle
with distinct per-target Bind sequences and change-only Configure Reporting,
makes H34 and the FCC0/0116 read explicit send-now operations with response
windows and durable guards, and publishes Diagnostics on the first occurrence
of each otherwise-unhandled Zigbee cluster/command pair.
The implementation has pure-Lua and pinned-SDK regression coverage; none of
these changes establishes P100 hardware behavior. The acceleration increment
implements a default-off movement/static-true native pairing with stale-state
diagnostics and no hardware writes. H09/H25 still qualify its physical
behavior. Step E implements the default-disarmed H32 reset intervention; only
a supervised one-shot after passive matching evidence and approval is
permitted. The calibration scope is closed for the first alpha under the
existing delivery gate: physical guidance is included, remote frame tested
offline only and H23 live transmission remains blocked. Steps A–E are merged.
The independent reviewer accepted [SOURCE_PROVENANCE.md](SOURCE_PROVENANCE.md)
as the O12/G3 record in #337; G3 is complete. Unused research leads
remain hypotheses and need reassessment only if they enter implementation scope.
All P100-specific SmartThings hardware cases remain untested. G4a and G5
passed on 2026-12-13: all six definitions and presentations were verified,
and candidate `20c0ab2` was packaged, assigned and installed as the earlier
platform-validation build (see [CAPABILITIES.md](CAPABILITIES.md) and
[TESTING.md](TESTING.md)). PR #343 and PR #344 are now squash-merged into
`main` as `6314a1f` and `91d630f`; both main-branch CI runs passed the Lua
fixture suite, pinned APIv22 SDK integration and documentation links. The
replacement candidate from `91d630f` still requires fresh read-only capability
verification, packaging and maintainer-hub installation before mode-change
qualification. The German guide and H01–H35 matrix are prepared; send them
with the replacement candidate. G7 maintainer sign-off remains pending.
G4b begins with the real P100 at the tester's session; no virtual device or
maintainer screenshots are prerequisites.
The maintainer's own-code license decision remains outstanding before public
distribution; it does not block the private alpha.
