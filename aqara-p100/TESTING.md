# Aqara P100 — testing and evidence

## WP1a: minimal test foundation

Current specification: v0.1.3 (external-alpha amendment). Original v0.1.2
baseline merged in PR #324 (commit `e40d9664c7d13b6f298cd31373111bb563e789f1`);
WP1a foundation merged in #325. The offline protocol modules added for the
external alpha are not yet a packageable driver or a WP1 hardware result.

From the repository root:

```bash
bash aqara-p100/test/check.sh
```

Requires Bash and Lua 5.3 (CI targets Lua 5.3.6 on Ubuntu 24.04).
The CI patch-version check is intentional; if the runner packages change,
review and update the pin rather than silently accepting a new runtime.
On Gentoo or other Linux distributions, use the installed Lua 5.3 executable
name, e.g. `LUA_BIN=lua bash aqara-p100/test/check.sh` if it is Lua 5.3.
The script rejects another Lua language version, prints the runtime version,
syntax-checks Lua sources without executing them, and runs fixture checks.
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
The SDK is not vendored, pinned or executed by this initial foundation.
Pure Lua tests must not be presented as SDK or hub qualification.

WP1a is intentionally small. Real handler/fixture tests follow in WP1,
production protocol tests in WP2. Implementation-relevant O12 provenance is mandatory before external alpha
distribution; the 48-hour feasibility gate is mandatory before public release,
not before offline implementation (see DEVELOPMENT_PLAN.md). O13 is only partially
addressed until the diagnostic and SDK test paths are exercised.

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
