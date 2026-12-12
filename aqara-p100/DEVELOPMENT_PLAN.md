# Aqara P100 — external alpha development plan

## Decision and baseline

The maintainer cannot currently test with a P100 and requests a best-effort,
full-featured first build for an external tester. This plan amends the sequencing
of AD-04 in technical specification v0.1.3; it does not waive its safety rules
or turn externally observed protocol facts into SmartThings hardware results.
WP0 (#324) and the initial WP1a foundation (#325, squash merge
`2d2b3e23754412cbd4330d6f60970813fdaa9344`) are complete as reviewed
baselines. SDK integration and O13 remain open.

Build one private alpha (working version 0.1.0-alpha.1) through small
reviewed PRs. Do not distribute intermediate development builds to the tester.
Keep one package identity and comprehensive profile for the first alpha,
with optional mode-specific presentation after real platform qualification.
Do not require re-pairing for driver upgrades. No stable/public release claim.
A complete implementation is a goal, not a claim that the sensor or SDK is bug-free.

## First candidate feature contract

| Feature | Initial alpha policy |
|---|---|
| Pairing and lifecycle | Exact Aqara/lumi.vibration.agl002 fingerprint; no defaults, binding or reporting writes at join/restart |
| Battery and voltage | Only genuine complete valid 00F7 fields; separate percentage/voltage, no estimation |
| Contact and action | Native contact from valid live reports and standard button for triple tap, custom exact action; no sticky read events |
| Orientation, static and posture | Native reported values via meaningful custom states/events; posture diagnostic |
| Acceleration | Candidate opt-in test only if movement/static pairing is sensible; no synthetic inactive timer or stuck default; omit from normal profile if unqualified |
| Mode discovery | Comprehensive profile; explicitly declared current mode or provisional evidence from matching native reports/direct 0116 values; label provenance, conflict returns to unknown, tag 65 diagnostic only |
| Nine configuration settings | Non-writing sentinels, explicit intent, mode first, bounded wake-aware single transaction, ack distinct from observed state; no default apply |
| Reset prevention | Exact upstream FFF0 recognition and diagnostic logging; opt-in narrowly scoped response only after SDK checks and explicit maintainer approval; no unconditional writes or 00FC intervention |
| Advanced tilt and duration | Implement candidate typed mappings from pinned external converter; show as provisional, only emit actual valid reports, no fake defaults; test units/reference frame |
| Remote calibration | Implement only if explicit one-shot command and bounded delivery can be demonstrated; otherwise physical calibration remains available, experimental write disabled pending evidence |
| Functional health and firmware | Log general traffic, 00F7 and genuine application events separately; no inactivity alarm; Basic firmware metadata when observed |
| Refresh/Identify | Bounded explicit reads only of reviewed state attributes; optional short Identify if SDK supports it; no reads of sticky action |
| Profile migration | Defer automatic switching for first alpha unless actual platform qualification becomes available; comprehensive profile provides both modes |
| XYZ, tilted-window state, OTA, 00FC write | Diagnostic research only; no unsupported feature claims or custom OTA server |

### Mode evidence during alpha

To avoid a deadlock where hardware evidence is required before the tester
can observe any capability events, use the following conservative provisional
policy in the comprehensive profile. Valid *unsolicited* mode-relevant reports
may establish provisional mode from unknown, based on the upstream and external
converter definitions; explicitly declared mode may also enable applicable
reports. Direct 0116 value 3/5 is observed configuration, not guaranteed active
mode. Do not infer from cached/read contact or action, tag 65, defaults, or
an acknowledgment alone. Incompatible evidence is logged and invalidates
provisional mode, with no automatic mode write; suppress ambiguous mode-dependent
emission during a requested transition until there is fresh attributable
evidence or explicit recommissioning. Test conflicts and stale events.
This permits testing without claiming report exclusivity is proven.
Never use a provisional inference alone to migrate profiles or silently
send mode-dependent settings: require explicit commissioning declaration
or corroborated active mode for those writes.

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
| C | Real Edge SDK adapter, global capture, lifecycle and exact fingerprint | SDK version/provenance, global dispatch and serialization tests, strict mocks, passive no-send invariant |
| D | Comprehensive profile, native/custom capability definitions, preferences and provisional advanced readings | Actual schema verification, package/profile consistency, no fake defaults, UI limitations recorded |
| E | Controlled refresh/reset/calibration experiments as safely supportable, diagnostics, tester guide, candidate assembly | Review all changes, CI green, exact package, sanitized logs, feature inventory and known gaps |

Parallel review is possible; merge each self-contained increment before
candidate assembly. Keep O12 open until implementation-relevant source,
SDK and license provenance are verified. No tester package before all
applicable offline gates and maintainer sign-off; do not block preparation
on unavailable hardware. Features without a defensible safe implementation
stay disabled or diagnostic-only, even if desirable.

## One external alpha session

Give the tester a private invitation, a short installation/commissioning
guide and a single checklist. Record exact hub/firmware, sensor firmware,
driver version, existing protocol and mode, pairing topology if known.
Start passive: pair, capture native traffic, exercise the current mode,
record contact/actions, orientation/static and battery. Then explicitly
declare/change mode and test other settings and both modes, physical
calibration, optional advanced observations and Routines. Request sanitized
logs or screenshots only when useful; do not ask for secrets or device IDs.

Record failures as evidence, not tester error. Preserve settings and identity
on upgrades; publish a targeted corrected build only if necessary. Observe
actual events before and after the ~24 h and ~48 h boundaries without
rejoining/restarting to mask a failure. The 48-hour feasibility gate still
blocks public distribution or stable promotion. Retain the distinct 72-hour
private and proposed seven-day beta release gates and hardware acceptance
matrix in the technical specification. No claims of a second hub generation
or firmware combination until exercised.

## Source and validation status

S3/S11 at `cb559f9d1eb45c4a32198226c42f2b27b67c21ef` match both previously
reviewed blob hashes; S4 at `3219cffe028d0e99d25b217d18c6e0b77ed16902`
documents firmware 0.0.0_0024 and advanced fields. The 37-byte telemetry
example is preserved from the original Z2M issue body in WP1a.
Remaining external sources and actual Edge SDK provenance must be assessed
before using their claims or distribution. All SmartThings hardware cases
are presently untested. This first increment is not a packageable driver.
