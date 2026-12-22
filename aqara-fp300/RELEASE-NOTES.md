# Release notes

## v1.0.8

Absence-delay preference range update, with no other functional driver changes.

- Accepts 1–300 seconds (integer, 1-second increments) instead of 10–300 seconds in the SmartThings profile and all three Lua validation paths.
- Keeps the default at 10 seconds for existing installations.
- Retains proprietary Aqara attribute `0x0197` (manufacturer-specific `0xFCC0`, `Uint32`) and its existing write/readback behavior.
- Preserves the deliberate +5-second safety margin in the PIR-to-presence fallback auto-clear; this is not the device's configured absence delay.
- Keeps the existing package key `aqara-fp300-presence-sensor`; no re-pairing should be necessary.
- Aligned with Zigbee2MQTT PR Koenkk/zigbee-herdsman-converters#12577, merged 2026-06-29.

## v1.0.7

Firmware-discovery migration fix only; production detection, battery, sampling, and firmware decoding behavior is unchanged from v1.0.6.

- Keeps the proven `0xFCC0` presence/PIR reporting path unchanged.
- Keeps the confirmed `0x00F7` battery implementation unchanged.
- Keeps the wake-aware and readback-confirmed sampling-mode implementation unchanged.
- Keeps Aqara `0x00EE` as the firmware metadata source and the confirmed `16682 -> 0.0.0_6542` mapping.
- Fixes upgrades from v1.0.5/v1.0.6 by moving the firmware-read debounce timestamp to a new persisted field (`fp300_ota_fw_last_request`).
- This prevents the stale timestamp from v1.0.5's failed `Basic/SWBuildID` request from suppressing the first wake-aware `0x00EE` read after an upgrade.
- No re-pairing is required; an existing installation can learn the firmware version on the next eligible presence/PIR wake window.
- `firmwareUpdate` remains read-only/version visibility; no Aqara OTA transfer command is implemented.
- Package key remains `aqara-fp300-presence-sensor`.

## v1.0.6

Firmware-version visibility fix only; production detection, battery, and sampling behavior is unchanged from v1.0.5.

- Keeps the proven `0xFCC0` presence/PIR reporting path unchanged.
- Keeps the confirmed `0x00F7` battery implementation unchanged.
- Keeps the wake-aware and readback-confirmed sampling-mode implementation unchanged.
- Removes FP300 `Basic/SWBuildID` (`0x4000`) requests because firmware `0.0.0_6542` explicitly returns `UNSUPPORTED_ATTRIBUTE`.
- Uses Aqara manufacturer attribute `0x00EE` as the firmware metadata source already read during normal status refresh.
- Preserves wake-aware discovery for existing installations: until the version is known, a presence/PIR wake window can trigger a debounced `0x00EE` read instead of the unsupported `SWBuildID` read used in v1.0.5.
- Maps confirmed Aqara file version `16682` to `firmwareUpdate.currentVersion = 0.0.0_6542`.
- Unknown future file versions are exposed as `Aqara fileVersion <n>` rather than guessed.
- `firmwareUpdate` remains read-only/version visibility; no Aqara OTA transfer command is implemented.
- Package key remains `aqara-fp300-presence-sensor`.

## v1.0.5

Production-safety follow-up to v1.0.4.

- Keeps the proven firmware `0.0.0_6542` detection fix unchanged: bind `0xFCC0` and configure manufacturer-specific reporting for `0x0142` presence and `0x014D` PIR detection.
- Keeps the confirmed `0x00F7` battery handling introduced in v1.0.4:
  - tag `0x18`: device battery percentage
  - tag `0x17`: battery voltage / compatibility fallback
- Makes the two sampling-mode writes wake-aware:
  - desired `0x0170` temperature/humidity sampling and `0x0192` light sampling values are persisted as pending until confirmed by readback;
  - failed/unconfirmed writes are retried only after a presence/PIR report proves the sleepy device is awake;
  - retries are debounced and capped at three wake-window retries to avoid battery-draining retry loops.
- Requeues explicit legacy/previous `Off` preferences on upgrade only when they have not already been confirmed on the device.
- Manual Refresh no longer explicitly reads temperature/humidity when their sampling preference is `Off`, or illuminance when light sampling is `Off`.
- Makes firmware version discovery wake-aware: `Basic/SWBuildID` is requested opportunistically while the device is awake until a version has been learned; manual Refresh still forces a read.
- `firmwareUpdate` remains read-only/version visibility; no Aqara OTA transfer command is implemented.
- Package key remains `aqara-fp300-presence-sensor`.

## v1.0.4

- Fixed the broken sampling `Off` enum values.
- Replaced speculative compact battery mapping with the confirmed FP300 `0x00F7` battery structure.
- Added stale battery refresh while the device is awake.
- Added `firmwareUpdate` capability and `Basic/SWBuildID` handling.
- Preserved the v1.0.3 presence/PIR reporting fix unchanged.

## v1.0.3

- Production release with manufacturer-specific presence/PIR reporting fix and conservative battery workaround.

## v1.0.2

- Conservative battery handling for ambiguous small Aqara `0x0017` values.

## v1.0.1

- Hardened battery decoding and ignored standard Zigbee placeholder battery values.

## v1.0.0

- Release build based on the working diagnostic driver.
- Added manufacturer-specific reporting for Lumi presence/PIR attributes.
