# Aqara FP300 Presence Sensor – SmartThings Edge Driver

Release: **v1.0.8**

Community SmartThings Zigbee Edge driver for the **Aqara FP300 Presence Sensor** (`lumi.sensor_occupy.agl8`).

## Supported device

- Aqara FP300 / PS-S04D
- Zigbee model: `lumi.sensor_occupy.agl8`
- Manufacturers: `Aqara`, `LUMI`

## Capabilities

- Presence sensor
- Motion sensor / PIR detection
- Battery
- Firmware version (`firmwareUpdate.currentVersion`)
- Temperature
- Relative humidity
- Illuminance
- Target distance (`oceancircle09600.aqaratargetdistance`)
- Refresh

## Firmware 0.0.0_6542 reporting fix

Recent FP300 Zigbee firmware can answer manual reads for the proprietary Aqara/Lumi detection attributes while failing to report them autonomously after pairing. This driver explicitly binds the Aqara manufacturer-specific cluster `0xFCC0` and configures reporting for:

- `0x0142` presence
- `0x014D` PIR detection

Both are configured as manufacturer-specific `Uint8` reports using manufacturer code `0x115F`. This proven production path is unchanged in v1.0.8.

## Battery handling

Firmware `0.0.0_6542` may not push the `0x00F7` Lumi structure autonomously. The driver requests that structure when needed and uses:

- tag `0x18` as the FP300's own 0–100% battery gauge;
- tag `0x17` as battery voltage and a compatibility fallback.

Standard `PowerConfiguration` battery values and the misleading top-level manufacturer `0x0017` value are not allowed to overwrite the authoritative gauge.

## Sampling modes and sleepy-device writes

The FP300 supports `Off`, `Low`, `Medium`, `High`, and `Custom` sampling modes for temperature/humidity and light. Because the FP300 is a sleepy Zigbee end device, a preference write can be missed when the device is asleep.

v1.0.7 persists an unconfirmed sampling-mode change and retries it only when a presence/PIR report proves the device is awake. The pending change is cleared only after a matching readback. Retries are debounced and capped to avoid repeated writes if the device refuses a setting.

When a sampler is set to `Off`, manual Refresh no longer explicitly reads the corresponding environmental measurement.

## Firmware version

The profile includes SmartThings `firmwareUpdate` capability for version visibility. The FP300 returns `UNSUPPORTED_ATTRIBUTE` for Zigbee Basic `SWBuildID` (`0x4000`), so the driver uses Aqara manufacturer attribute `0x00EE` instead.

Known Aqara file versions are mapped to their confirmed human-readable firmware version; currently `16682` maps to `0.0.0_6542`. Unknown future values are displayed as `Aqara fileVersion <n>` rather than guessed. Existing installations also request `0x00EE` opportunistically during a presence/PIR wake window until a firmware version has been learned, so a driver update does not require re-pairing. v1.0.7 uses a new dedicated persisted debounce key for these Aqara OTA reads, so stale request timestamps left by v1.0.5's failed `SWBuildID` mechanism cannot suppress firmware discovery after upgrading.

The driver does **not** perform Aqara OTA firmware transfer or initiate firmware updates.

## Useful preferences

- **Presence detection mode**: both sensors, mmWave only, or PIR only.
- **Motion sensitivity**: low, medium, or high.
- **Absence delay**: configurable from 1 to 300 seconds (1-second increments, default 10 seconds); device-reported absence can take longer than the configured value.
- **PIR detection interval**: PIR detection cadence.
- **Temperature/humidity sampling mode** and **light sampling mode**.
- **Reconfigure reporting**: reruns the `0xFCC0` bind and reporting setup for presence/PIR.
- **Repair detection**: force-writes the main detection settings and reads them back.
- **Motion auto-clear**: optional fallback only; default is disabled.

## Compatibility

The package key remains `aqara-fp300-presence-sensor`, so this release updates the existing SmartThings Edge driver object rather than creating a new driver.

## v1.0.8 absence-delay update

The SmartThings preference and all three Lua validation points now accept 1–300 seconds, matching Zigbee2MQTT converter change #12577 (June 29, 2026). The default remains 10 seconds. Aqara attribute `0x0197` is still written as manufacturer-specific `Uint32` seconds. The PIR-presence fallback auto-clear deliberately retains its safety margin (`absence_delay + 5 s`) to avoid premature synthetic absence. For battery-powered devices, press the physical wake button immediately before applying the new preference, if the write does not take effect on the first attempt.
