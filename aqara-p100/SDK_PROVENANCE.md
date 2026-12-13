# SmartThings Edge SDK provenance for Aqara P100

The step C integration tests use the official SmartThings Edge Lua library
release, not locally recreated framework mocks.

| Item | Pinned value |
|---|---|
| Upstream repository | SmartThingsCommunity/SmartThingsEdgeDrivers |
| Release | APIv22 Hub Release 0.63.x |
| Tag | apiv22_63 |
| Tag commit | 018bbf96e95a9a0e62159770b38564b98c1191c7 |
| Published | 2026-12-02 |
| Asset | lua_libs-api_v22_63X.tar.gz |
| Asset size | 5,406,188 bytes |
| Published SHA-256 | ee99e8a0dbad5589860683b87bdd0a53ba46d70468d8d601d9e1a02fba6ff27d |

The CI job downloads this exact release asset, verifies the published SHA-256,
extracts it into a temporary directory, and runs the SDK integration tests
against its integration_test, st.zigbee, Zigbee message and data-type
modules. The SDK is not vendored or modified in this repository. In the
pinned runtime, cluster_base builders return sendable message objects exposing
get_fields, get_length and pretty_print; they do not expose the serialize
method described generically by the public message documentation. Tests
therefore exercise the official device:send path and structured message fields
rather than inventing a local serializer. The integration_test Lua runner can
return process status 0 even when individual cases fail; the project CI wrapper
parses the final Passed N of N tests summary and fails closed unless N is
nonzero and all registered cases passed.

The upstream repository is Apache-2.0 licensed. The release asset is fetched
at test time and is not redistributed by this project.

The public reference documentation currently advertises API version 21, while
the official latest release at this baseline is API version 22. Therefore the
pinned release artifact and its actual integration tests are the test oracle
for SDK behavior; documentation/API discrepancies are recorded rather than
silently assumed away.

No SmartThings hub or P100 hardware is exercised by these offline tests.

## H23 calibration delivery gate

The public [Zigbee device send reference](https://developer.smartthings.com/docs/edge-device-drivers/zigbee/device.html)
and [message reference](https://developer.smartthings.com/docs/edge-device-drivers/zigbee/messages.html)
were checked on 2026-12-13. They document sending a Zigbee message and its
transmit options, not a per-command expiry/cancellation guarantee covering
hub and parent-router buffering. The APIv22 integration suite constructs the
S4 calibration candidate in a test only, checks typed fields and length,
and emits bounded source-interface evidence from the hash-verified SDK
artifact. The test asserts the inspected ZigbeeDevice:send(zb_tx) signature,
forwarding of device ID and message to the Zigbee channel, and absence of a
return statement in that implementation; a changed interface or unavailable
device source fails the test and requires reassessment. This is a deliberately
narrow review sentinel, not proof of downstream queue behavior or a complete
API audit. It deliberately does not send the candidate. A Lua timer cannot
prove or enforce over-the-air delivery expiry. H23 live execution remains
blocked until such a guarantee is demonstrated; physical calibration is
supported and the runtime has no calibration intent or transmit path.
