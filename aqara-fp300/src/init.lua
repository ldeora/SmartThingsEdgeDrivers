-- Aqara FP300 Presence Sensor Zigbee Edge Driver for SmartThings
-- Release build with firmware 0.0.0_6542-compatible Lumi reporting setup.
-- v1.0.8 supports the FP300 absence-delay range of 1-300 seconds.
-- Detection, battery, sampling and firmware-discovery behavior is unchanged.

local capabilities = require "st.capabilities"
local ZigbeeDriver = require "st.zigbee"
local clusters = require "st.zigbee.zcl.clusters"
local cluster_base = require "st.zigbee.cluster_base"
local device_management = require "st.zigbee.device_management"
local data_types = require "st.zigbee.data_types"
local utils = require "st.utils"
local log = require "log"

local target_distance_cap = capabilities["oceancircle09600.aqaratargetdistance"]

local TemperatureMeasurement = clusters.TemperatureMeasurement
local RelativeHumidity = clusters.RelativeHumidity
local IlluminanceMeasurement = clusters.IlluminanceMeasurement
local PowerConfiguration = clusters.PowerConfiguration

local AQARA_CLUSTER_ID = 0xFCC0
local AQARA_CLUSTER = { ID = AQARA_CLUSTER_ID, NAME = "AqaraManufacturerSpecific" }
local AQARA_MFG_CODE = 0x115F
local FP300_MODEL = "lumi.sensor_occupy.agl8"
local MULTISTATE_INPUT_CLUSTER_ID = 0x0012
local MULTISTATE_PRESENT_VALUE_ATTR = 0x0055

local DRIVER_VERSION = "aqara-fp300-v1.0.8"
local INFO_CHANGED_DEBOUNCE_SECONDS = 1
local BATTERY_STRUCT_STALE_SECONDS = 4 * 60 * 60
local BATTERY_REQUEST_DEBOUNCE_SECONDS = 60
local SAMPLING_RETRY_DEBOUNCE_SECONDS = 30
local SAMPLING_MAX_RETRIES = 3
local FIRMWARE_REQUEST_DEBOUNCE_SECONDS = 4 * 60 * 60

local FIELDS = {
  DETECTION_RANGE_MASK = "fp300_detection_range_mask",
  DETECTION_RANGE_RAW = "fp300_detection_range_raw",
  DETECTION_RANGE_PREFIX = "fp300_detection_range_prefix",
  TARGET_DISTANCE_METERS = "fp300_target_distance_meters",
  LED_SCHEDULE_RAW = "fp300_led_schedule_raw",
  INFO_CHANGED_GENERATION = "fp300_infochanged_generation",
  MOTION_AUTO_CLEAR_GENERATION = "fp300_motion_auto_clear_generation",
  PRESENCE_AUTO_CLEAR_GENERATION = "fp300_presence_auto_clear_generation",
  LAST_PRESENCE_MODE = "fp300_last_presence_mode",
  PIR_FALLBACK_PRESENCE_ACTIVE = "fp300_pir_fallback_presence_active",
  BATTERY_LAST_STRUCT_TIME = "fp300_battery_last_struct_time",
  BATTERY_LAST_REQUEST_TIME = "fp300_battery_last_request_time",
  PENDING_TEMP_HUM_SAMPLING = "fp300_pending_temp_hum_sampling",
  PENDING_LIGHT_SAMPLING = "fp300_pending_light_sampling",
  PENDING_SAMPLING_LAST_ATTEMPT = "fp300_pending_sampling_last_attempt",
  PENDING_SAMPLING_RETRY_COUNT = "fp300_pending_sampling_retry_count",
  CONFIRMED_TEMP_HUM_SAMPLING = "fp300_confirmed_temp_hum_sampling",
  CONFIRMED_LIGHT_SAMPLING = "fp300_confirmed_light_sampling",
  FIRMWARE_VERSION = "fp300_firmware_version",
  FIRMWARE_LAST_REQUEST_TIME = "fp300_ota_fw_last_request",
}

local ATTR = {
  AQARA_ATTRIBUTE_REPORT = 0x00F7,
  RESTART_DEVICE = 0x00E8,
  OTA_INFO = 0x00EE,
  PREVENT_LEAVE = 0x00FC,
  BATTERY_VOLTAGE = 0x0017,
  MOTION_SENSITIVITY = 0x010C,
  PRESENCE = 0x0142,
  PIR_DETECTION = 0x014D,
  PIR_DETECTION_INTERVAL = 0x014F,
  SPATIAL_LEARNING = 0x0157,
  AI_ADAPTIVE_SENSITIVITY = 0x015D,
  AI_INTERFERENCE_IDENT = 0x015E,
  TARGET_DISTANCE = 0x015F,
  TEMP_HUMIDITY_SAMPLING_PERIOD = 0x0162,
  TEMP_REPORTING_INTERVAL = 0x0163,
  TEMP_REPORTING_THRESHOLD = 0x0164,
  TEMP_REPORTING_MODE = 0x0165,
  HUMIDITY_REPORTING_INTERVAL = 0x016A,
  HUMIDITY_REPORTING_THRESHOLD = 0x016B,
  HUMIDITY_REPORTING_MODE = 0x016C,
  TEMP_HUMIDITY_SAMPLING = 0x0170,
  LIGHT_SAMPLING = 0x0192,
  LIGHT_SAMPLING_PERIOD = 0x0193,
  LIGHT_REPORTING_INTERVAL = 0x0194,
  LIGHT_REPORTING_THRESHOLD = 0x0195,
  LIGHT_REPORTING_MODE = 0x0196,
  ABSENCE_DELAY_TIMER = 0x0197,
  TRACK_TARGET_DISTANCE = 0x0198,
  PRESENCE_DETECTION_OPTIONS = 0x0199,
  DETECTION_RANGE_RAW = 0x019A,
  LED_DISABLED_NIGHT = 0x0203,
  LED_SCHEDULE_RAW = 0x023E,
}

local KNOWN_AQARA_FIRMWARE = {
  [16682] = "0.0.0_6542",
}

local ATTR_LABELS = {
  [ATTR.AQARA_ATTRIBUTE_REPORT] = "aqara attribute report",
  [ATTR.RESTART_DEVICE] = "restart device",
  [ATTR.OTA_INFO] = "OTA / firmware metadata",
  [ATTR.PREVENT_LEAVE] = "prevent leave",
  [ATTR.BATTERY_VOLTAGE] = "battery",
  [ATTR.MOTION_SENSITIVITY] = "motion sensitivity",
  [ATTR.PRESENCE] = "presence",
  [ATTR.PIR_DETECTION] = "PIR detection",
  [ATTR.PIR_DETECTION_INTERVAL] = "PIR detection interval",
  [ATTR.SPATIAL_LEARNING] = "spatial learning",
  [ATTR.AI_ADAPTIVE_SENSITIVITY] = "AI adaptive sensitivity",
  [ATTR.AI_INTERFERENCE_IDENT] = "AI interference identification",
  [ATTR.TARGET_DISTANCE] = "target distance",
  [ATTR.TEMP_HUMIDITY_SAMPLING_PERIOD] = "temp/humidity sampling period",
  [ATTR.TEMP_REPORTING_INTERVAL] = "temperature reporting interval",
  [ATTR.TEMP_REPORTING_THRESHOLD] = "temperature reporting threshold",
  [ATTR.TEMP_REPORTING_MODE] = "temperature reporting mode",
  [ATTR.HUMIDITY_REPORTING_INTERVAL] = "humidity reporting interval",
  [ATTR.HUMIDITY_REPORTING_THRESHOLD] = "humidity reporting threshold",
  [ATTR.HUMIDITY_REPORTING_MODE] = "humidity reporting mode",
  [ATTR.TEMP_HUMIDITY_SAMPLING] = "temp/humidity sampling mode",
  [ATTR.LIGHT_SAMPLING] = "light sampling mode",
  [ATTR.LIGHT_SAMPLING_PERIOD] = "light sampling period",
  [ATTR.LIGHT_REPORTING_INTERVAL] = "light reporting interval",
  [ATTR.LIGHT_REPORTING_THRESHOLD] = "light reporting threshold",
  [ATTR.LIGHT_REPORTING_MODE] = "light reporting mode",
  [ATTR.ABSENCE_DELAY_TIMER] = "absence delay",
  [ATTR.TRACK_TARGET_DISTANCE] = "track target distance",
  [ATTR.PRESENCE_DETECTION_OPTIONS] = "presence detection mode",
  [ATTR.DETECTION_RANGE_RAW] = "detection range raw",
  [ATTR.LED_DISABLED_NIGHT] = "LED disabled at night",
  [ATTR.LED_SCHEDULE_RAW] = "LED schedule",
}


local FP300_REFRESH_ATTRS = {
  ATTR.OTA_INFO,
  ATTR.PREVENT_LEAVE,
  ATTR.MOTION_SENSITIVITY,
  ATTR.PRESENCE,
  ATTR.PIR_DETECTION,
  ATTR.PIR_DETECTION_INTERVAL,
  ATTR.AI_ADAPTIVE_SENSITIVITY,
  ATTR.AI_INTERFERENCE_IDENT,
  ATTR.TARGET_DISTANCE,
  ATTR.ABSENCE_DELAY_TIMER,
  ATTR.PRESENCE_DETECTION_OPTIONS,
  ATTR.DETECTION_RANGE_RAW,
  ATTR.LED_DISABLED_NIGHT,
  ATTR.LED_SCHEDULE_RAW,
}

local LUMI_DETECTION_REPORTING = {
  { attribute = ATTR.PRESENCE, label = "presence", data_type = data_types.Uint8.ID, minimum_interval = 0, maximum_interval = 300, reportable_change = 1 },
  { attribute = ATTR.PIR_DETECTION, label = "PIR detection", data_type = data_types.Uint8.ID, minimum_interval = 0, maximum_interval = 300, reportable_change = 1 },
}

local function can_handle_fp300(_, _, device)
  local model = device:get_model()
  local manufacturer = device:get_manufacturer()
  if model ~= FP300_MODEL then
    return false
  end
  return manufacturer == "Aqara" or manufacturer == "LUMI"
end

local function device_name(device)
  return device.label or device.id or "?"
end

local function raw_value(value)
  if type(value) == "table" and value.value ~= nil then
    return value.value
  end
  return value
end

local function get_field_value(device, field_name)
  return device:get_field(field_name)
end

local function get_field_number(device, field_name, default)
  local value = get_field_value(device, field_name)
  if value == nil then
    return default
  end
  local number_value = tonumber(value)
  if number_value == nil then
    return default
  end
  return number_value
end

local function get_pref(device, pref_id, default)
  local prefs = device.preferences or {}
  local value = prefs[pref_id]
  if value == nil then
    return default
  end
  return value
end

local function get_pref_number(device, pref_id, default)
  local value = tonumber(get_pref(device, pref_id, default))
  if value == nil then
    return default
  end
  return value
end

local function normalize_sampling_pref(value, default)
  if value == nil then return default end
  if value == false or value == "false" then return "off" end
  return tostring(value)
end

local function clamp_number(value, min_value, max_value)
  if value == nil then return nil end
  return utils.clamp_value(value, min_value, max_value)
end

local function clamp_battery_percentage(millivolts)
  if millivolts == nil then return nil end
  local pct = math.floor((((millivolts - 2850) / (3000 - 2850)) * 100) + 0.5)
  return clamp_number(pct, 0, 100)
end

local function normalize_aqara_battery_voltage(raw)
  raw = tonumber(raw)
  if raw == nil then return nil end

  -- Most FP300 0x00F7 tag 0x17 payloads are millivolts (e.g. 2916).
  if raw >= 2000 and raw <= 4000 then
    return raw
  end

  -- Some ZHA captures expose the same value in 10 mV units (e.g. 320 = 3.20 V).
  -- Accept that form defensively without changing the authoritative percentage path.
  if raw >= 200 and raw <= 400 then
    return raw * 10
  end

  return nil
end

local function format_value_for_log(value)
  local raw = raw_value(value)
  if type(raw) == "string" then
    local bytes = {}
    for i = 1, #raw do
      bytes[#bytes + 1] = string.format("%02X", raw:byte(i))
    end
    return string.format("0x%s", table.concat(bytes, " "))
  end
  return tostring(raw)
end

local function describe_presence_mode(value)
  local n = tonumber(raw_value(value))
  if n == 0 then return "both" end
  if n == 1 then return "mmwave" end
  if n == 2 then return "pir" end
  return "unknown"
end

local function boolish_active(value)
  local raw = raw_value(value)
  if raw == true then return true end
  if raw == false or raw == nil then return false end
  local numeric = tonumber(raw)
  if numeric ~= nil then
    return numeric ~= 0
  end
  return false
end


local function next_generation(device, field_name)
  local generation = (get_field_number(device, field_name, 0) or 0) + 1
  device:set_field(field_name, generation, { persist = false })
  return generation
end

local function current_presence_mode(device)
  local stored = get_field_number(device, FIELDS.LAST_PRESENCE_MODE, nil)
  if stored ~= nil then
    return stored
  end

  local prefs = device.preferences or {}
  local map = { both = 0, mmwave = 1, pir = 2 }
  return map[prefs.fp300PresenceMode or "both"] or 0
end

local function pir_presence_fallback_enabled(device)
  local prefs = device.preferences or {}
  -- In PIR-only mode the firmware may not update 0x0142 at all, so mirror PIR
  -- into the presence capability automatically. In both/mmWave modes this remains
  -- opt-in to avoid changing the previously working mmWave presence behavior.
  return current_presence_mode(device) == 2 or prefs.fp300PirPresenceFallback == true
end

local function motion_auto_clear_seconds(device)
  local value = get_pref_number(device, "fp300MotionAutoClear", 0)
  value = tonumber(value) or 0
  if value <= 0 then
    return 0
  end
  return clamp_number(math.floor(value + 0.5), 5, 600) or 0
end

local function presence_auto_clear_seconds(device)
  local motion_clear = motion_auto_clear_seconds(device)
  local absence_delay = clamp_number(get_pref_number(device, "fp300AbsenceDelay", 10), 1, 300) or 10
  local value = math.max(absence_delay + 5, motion_clear)
  return clamp_number(value, 5, 900) or 20
end

local function schedule_motion_auto_clear(device)
  local seconds = motion_auto_clear_seconds(device)
  if seconds <= 0 then
    log.info(string.format("[FP300][%s] PIR motion auto-clear disabled", device_name(device)))
    return
  end

  local generation = next_generation(device, FIELDS.MOTION_AUTO_CLEAR_GENERATION)
  log.info(string.format(
    "[FP300][%s] scheduling PIR motion auto-clear in %s s",
    device_name(device),
    tostring(seconds)
  ))

  device.thread:call_with_delay(seconds, function()
    if get_field_value(device, FIELDS.MOTION_AUTO_CLEAR_GENERATION) ~= generation then
      return
    end
    log.warn(string.format(
      "[FP300][%s] PIR motion auto-clear fired; firmware did not send 0x014D=0",
      device_name(device)
    ))
    device:emit_event(capabilities.motionSensor.motion("inactive"))
  end)
end

local function cancel_motion_auto_clear(device)
  next_generation(device, FIELDS.MOTION_AUTO_CLEAR_GENERATION)
end

local function schedule_pir_presence_auto_clear(device)
  if not pir_presence_fallback_enabled(device) then
    return
  end

  local seconds = presence_auto_clear_seconds(device)
  local generation = next_generation(device, FIELDS.PRESENCE_AUTO_CLEAR_GENERATION)
  log.info(string.format(
    "[FP300][%s] scheduling PIR presence fallback auto-clear in %s s",
    device_name(device),
    tostring(seconds)
  ))

  device.thread:call_with_delay(seconds, function()
    if get_field_value(device, FIELDS.PRESENCE_AUTO_CLEAR_GENERATION) ~= generation then
      return
    end
    if get_field_value(device, FIELDS.PIR_FALLBACK_PRESENCE_ACTIVE) ~= true then
      return
    end
    log.warn(string.format(
      "[FP300][%s] PIR presence fallback auto-clear fired; firmware did not send usable 0x0142",
      device_name(device)
    ))
    device:set_field(FIELDS.PIR_FALLBACK_PRESENCE_ACTIVE, false, { persist = false })
    device:emit_event(capabilities.presenceSensor.presence("not present"))
  end)
end

local function clear_pir_presence_fallback(device)
  next_generation(device, FIELDS.PRESENCE_AUTO_CLEAR_GENERATION)
  device:set_field(FIELDS.PIR_FALLBACK_PRESENCE_ACTIVE, false, { persist = false })
end

local function safe_send(device, msg, label)
  if msg == nil then return false end
  local ok, err = pcall(function() device:send(msg) end)
  if not ok then
    log.warn(string.format("[FP300][%s] send failed for %s: %s", device_name(device), label or "message", tostring(err)))
    return false
  end
  return true
end

local function safe_build_send(device, label, builder)
  local ok, msg_or_err = pcall(builder)
  if not ok then
    log.warn(string.format("[FP300][%s] message build failed for %s: %s", device_name(device), label or "message", tostring(msg_or_err)))
    return false
  end
  return safe_send(device, msg_or_err, label)
end

local function read_custom_attribute(device, attribute_id)
  local message = cluster_base.read_attribute(
    device,
    data_types.ClusterId(AQARA_CLUSTER_ID),
    data_types.AttributeId(attribute_id)
  )
  message.body.zcl_header.frame_ctrl:set_mfg_specific()
  message.body.zcl_header.mfg_code = data_types.validate_or_build_type(AQARA_MFG_CODE, data_types.Uint16, "mfg_code")
  return message
end

local function write_custom_attribute(device, attribute_id, data_type, value)
  local data = data_types.validate_or_build_type(value, data_type)
  local message = cluster_base.write_attribute(
    device,
    data_types.ClusterId(AQARA_CLUSTER_ID),
    data_types.AttributeId(attribute_id),
    data
  )
  message.body.zcl_header.frame_ctrl:set_mfg_specific()
  message.body.zcl_header.mfg_code = data_types.validate_or_build_type(AQARA_MFG_CODE, data_types.Uint16, "mfg_code")
  return message
end

local function configure_custom_reporting(device, config)
  local message = cluster_base.configure_reporting(
    device,
    data_types.ClusterId(AQARA_CLUSTER_ID),
    config.attribute,
    config.data_type,
    config.minimum_interval,
    config.maximum_interval,
    config.reportable_change
  )
  message.body.zcl_header.frame_ctrl:set_mfg_specific()
  message.body.zcl_header.mfg_code = data_types.validate_or_build_type(AQARA_MFG_CODE, data_types.Uint16, "mfg_code")
  return message
end

local read_custom_attrs

local function configure_lumi_detection_reporting(driver, device, reason)
  local hub_eui = driver.environment_info and driver.environment_info.hub_zigbee_eui
  log.info(string.format(
    "[FP300][%s] configuring Lumi detection reporting for 0x0142/0x014D (%s)",
    device_name(device),
    reason or "configure"
  ))

  if hub_eui then
    safe_send(device, device_management.build_bind_request(device, AQARA_CLUSTER_ID, hub_eui), "bind Aqara/Lumi manufacturer cluster 0xFCC0")
  else
    log.warn(string.format("[FP300][%s] cannot bind 0xFCC0: hub Zigbee EUI missing", device_name(device)))
  end

  for _, config in ipairs(LUMI_DETECTION_REPORTING) do
    log.info(string.format(
      "[FP300][%s] configure reporting %s (0x%04X): min=%s max=%s change=%s type=0x%02X mfg=0x%04X",
      device_name(device),
      config.label,
      config.attribute,
      tostring(config.minimum_interval),
      tostring(config.maximum_interval),
      tostring(config.reportable_change),
      config.data_type,
      AQARA_MFG_CODE
    ))
    safe_build_send(device, "configure Lumi detection reporting", function()
      return configure_custom_reporting(device, config)
    end)
  end

  device.thread:call_with_delay(2, function()
    read_custom_attrs(device, { ATTR.PRESENCE, ATTR.PIR_DETECTION, ATTR.PRESENCE_DETECTION_OPTIONS, ATTR.DETECTION_RANGE_RAW }, "Lumi reporting configure readback")
  end)
end

local function read_multistate_present_value(device)
  return cluster_base.read_attribute(
    device,
    data_types.ClusterId(MULTISTATE_INPUT_CLUSTER_ID),
    data_types.AttributeId(MULTISTATE_PRESENT_VALUE_ATTR)
  )
end

local function log_status_value(device, attribute_id, value)
  local label = ATTR_LABELS[attribute_id] or string.format("0x%04X", attribute_id)
  local suffix = ""
  if attribute_id == ATTR.PRESENCE_DETECTION_OPTIONS then
    suffix = string.format(" (%s)", describe_presence_mode(value))
  elseif attribute_id == ATTR.PRESENCE or attribute_id == ATTR.PIR_DETECTION then
    suffix = boolish_active(value) and " (active/present by non-zero decoding)" or " (inactive/not present)"
  end
  log.info(string.format(
    "[FP300][%s] %s (0x%04X) = %s%s",
    device_name(device),
    label,
    attribute_id,
    format_value_for_log(value),
    suffix
  ))
end

read_custom_attrs = function(device, attrs, reason)
  log.info(string.format("[FP300][%s] reading FP300 status attributes (%s)", device_name(device), reason or "manual"))
  for _, attr_id in ipairs(attrs) do
    safe_build_send(device, string.format("read 0x%04X", attr_id), function()
      return read_custom_attribute(device, attr_id)
    end)
  end
  safe_build_send(device, "read multistate present value", function()
    return read_multistate_present_value(device)
  end)
end

local function request_battery_struct(device, reason, force)
  local now = os.time()
  local last_struct = get_field_number(device, FIELDS.BATTERY_LAST_STRUCT_TIME, 0) or 0
  local last_request = get_field_number(device, FIELDS.BATTERY_LAST_REQUEST_TIME, 0) or 0

  if not force and last_struct > 0 and (now - last_struct) < BATTERY_STRUCT_STALE_SECONDS then
    return
  end
  if not force and last_request > 0 and (now - last_request) < BATTERY_REQUEST_DEBOUNCE_SECONDS then
    return
  end

  device:set_field(FIELDS.BATTERY_LAST_REQUEST_TIME, now, { persist = false })
  log.debug(string.format("[FP300][%s] requesting 0x00F7 battery struct (%s)", device_name(device), reason or "stale"))
  safe_build_send(device, "read 0x00F7 battery struct", function()
    return read_custom_attribute(device, ATTR.AQARA_ATTRIBUTE_REPORT)
  end)
end

local function request_firmware_version(device, reason, force)
  local now = os.time()
  local known_version = get_field_value(device, FIELDS.FIRMWARE_VERSION)
  local last_request = get_field_number(device, FIELDS.FIRMWARE_LAST_REQUEST_TIME, 0) or 0

  if not force and known_version ~= nil and tostring(known_version) ~= "" then
    return
  end
  if not force and last_request > 0 and (now - last_request) < FIRMWARE_REQUEST_DEBOUNCE_SECONDS then
    return
  end

  device:set_field(FIELDS.FIRMWARE_LAST_REQUEST_TIME, now, { persist = true })
  log.debug(string.format("[FP300][%s] requesting Aqara OTA metadata 0x00EE (%s)", device_name(device), reason or "unknown firmware"))
  safe_build_send(device, "read Aqara firmware metadata 0x00EE", function()
    return read_custom_attribute(device, ATTR.OTA_INFO)
  end)
end

local function refresh_all(device, reason)
  log.info(string.format("[FP300][%s] %s refresh starting", device_name(device), DRIVER_VERSION))

  local temp_hum_mode = normalize_sampling_pref(get_pref(device, "fp300TempHumSampling", "medium"), "medium")
  local light_mode = normalize_sampling_pref(get_pref(device, "fp300LightSampling", "medium"), "medium")

  if temp_hum_mode ~= "off" then
    safe_send(device, TemperatureMeasurement.attributes.MeasuredValue:read(device), "refresh temperature")
    safe_send(device, RelativeHumidity.attributes.MeasuredValue:read(device), "refresh humidity")
  else
    log.debug(string.format("[FP300][%s] skipping temperature/humidity refresh because sampling is Off", device_name(device)))
  end

  if light_mode ~= "off" then
    safe_send(device, IlluminanceMeasurement.attributes.MeasuredValue:read(device), "refresh illuminance")
  else
    log.debug(string.format("[FP300][%s] skipping illuminance refresh because sampling is Off", device_name(device)))
  end

  request_battery_struct(device, reason or "refresh", true)
  read_custom_attrs(device, FP300_REFRESH_ATTRS, reason or "refresh")
end

local function read_unsigned_le(raw, index, length)
  local value = 0
  for offset = 0, length - 1 do
    value = value + ((raw:byte(index + offset) or 0) << (8 * offset))
  end
  return value
end

local function parse_aqara_attribute_report(raw)
  local parsed = {}
  if type(raw) ~= "string" then
    return parsed
  end

  local index = 1
  while index + 1 <= #raw do
    local tag = raw:byte(index)
    local zcl_type = raw:byte(index + 1)
    index = index + 2

    local length = nil
    if zcl_type == 0x10 or zcl_type == 0x18 or zcl_type == 0x20 then
      length = 1
    elseif zcl_type == 0x21 or zcl_type == 0x29 then
      length = 2
    elseif zcl_type == 0x23 or zcl_type == 0x2B then
      length = 4
    elseif zcl_type == 0x42 then
      if index > #raw then break end
      length = raw:byte(index)
      index = index + 1
    else
      break
    end

    if length == nil or index + length - 1 > #raw then
      break
    end

    -- FP300 0x00F7 battery fields:
    -- tag 0x17 = battery voltage, tag 0x18 = the device's own percentage gauge.
    -- Do not parse unrelated 0x00F7 presence/PIR tags here; live state must come
    -- from manufacturer attributes 0x0142 and 0x014D.
    if tag == 0x17 and (zcl_type == 0x20 or zcl_type == 0x21 or zcl_type == 0x23) then
      parsed.battery_raw_17 = read_unsigned_le(raw, index, length)
    elseif tag == 0x18 and (zcl_type == 0x20 or zcl_type == 0x21 or zcl_type == 0x23) then
      parsed.battery_raw_18 = read_unsigned_le(raw, index, length)
    end

    index = index + length
  end

  return parsed
end

local retry_pending_sampling

local function handle_temperature(_, device, value)
  local raw = tonumber(raw_value(value))
  if raw == nil then return end
  local c = (raw / 100.0) + get_pref_number(device, "tempOffset", 0)
  c = math.floor((c * 100) + 0.5) / 100
  log.debug(string.format("[FP300][%s] temperature raw=%s -> %.2f C", device_name(device), tostring(raw), c))
  device:emit_event(capabilities.temperatureMeasurement.temperature({ value = c, unit = "C" }))
end

local function handle_humidity(_, device, value)
  local raw = tonumber(raw_value(value))
  if raw == nil then return end
  local pct = (raw / 100.0) + get_pref_number(device, "humidityOffset", 0)
  pct = clamp_number(math.floor(pct + 0.5), 0, 100)
  log.debug(string.format("[FP300][%s] humidity raw=%s -> %s %%", device_name(device), tostring(raw), tostring(pct)))
  device:emit_event(capabilities.relativeHumidityMeasurement.humidity(pct))
end

local function handle_illuminance(_, device, value)
  local raw = tonumber(raw_value(value))
  if raw == nil then return end
  local lux = math.floor((raw / 1000.0) + 0.5)
  log.debug(string.format("[FP300][%s] illuminance raw=%s -> %s lux", device_name(device), tostring(raw), tostring(lux)))
  device:emit_event(capabilities.illuminanceMeasurement.illuminance(lux))
end

local function handle_presence(_, device, value)
  log_status_value(device, ATTR.PRESENCE, value)
  local is_present = boolish_active(value)

  -- A real mmWave/presence report wins over any temporary PIR fallback state.
  clear_pir_presence_fallback(device)
  device:emit_event(capabilities.presenceSensor.presence(is_present and "present" or "not present"))
  if retry_pending_sampling ~= nil then
    retry_pending_sampling(device, "presence report")
  end
  request_firmware_version(device, "device awake after presence report", false)
  request_battery_struct(device, "device awake after presence report", false)
end

local function handle_pir_detection(_, device, value)
  log_status_value(device, ATTR.PIR_DETECTION, value)
  local is_active = boolish_active(value)

  if is_active then
    device:emit_event(capabilities.motionSensor.motion("active"))
    schedule_motion_auto_clear(device)

    if pir_presence_fallback_enabled(device) then
      log.warn(string.format(
        "[FP300][%s] using PIR fallback for presence because 0x0142 is unreliable/missing",
        device_name(device)
      ))
      device:set_field(FIELDS.PIR_FALLBACK_PRESENCE_ACTIVE, true, { persist = false })
      device:emit_event(capabilities.presenceSensor.presence("present"))
      schedule_pir_presence_auto_clear(device)
    end
  else
    cancel_motion_auto_clear(device)
    device:emit_event(capabilities.motionSensor.motion("inactive"))

    if get_field_value(device, FIELDS.PIR_FALLBACK_PRESENCE_ACTIVE) == true then
      clear_pir_presence_fallback(device)
      device:emit_event(capabilities.presenceSensor.presence("not present"))
    end
  end

  if retry_pending_sampling ~= nil then
    retry_pending_sampling(device, "PIR report")
  end
  request_firmware_version(device, "device awake after PIR report", false)
  request_battery_struct(device, "device awake after PIR report", false)
end

local function emit_battery_percent(device, pct, source)
  pct = clamp_number(math.floor((tonumber(pct) or 0) + 0.5), 0, 100)
  if pct == nil then return end
  log.info(string.format("[FP300][%s] battery %s -> %s %%", device_name(device), source or "decoded", tostring(pct)))
  device:emit_event(capabilities.battery.battery(pct))
end

local function handle_battery(_, device, value)
  -- Top-level 0xFCC0/0x0017 is not the FP300 battery percentage. Firmware
  -- 0.0.0_6542 has been observed returning values such as 12 while the device's
  -- own gauge reports full. Keep the handler only to make that explicit in logs.
  log.debug(string.format(
    "[FP300][%s] ignoring top-level manufacturer battery-like 0x0017 = %s; battery comes from 0x00F7 tags 0x17/0x18",
    device_name(device),
    tostring(raw_value(value))
  ))
end

local function handle_standard_battery_percentage(_, device, value)
  -- FP300 standard PowerConfiguration reports are not authoritative. Depending
  -- on firmware/integration they have been observed as 0 or stuck at 100%.
  log.debug(string.format(
    "[FP300][%s] ignoring standard BatteryPercentageRemaining raw=%s",
    device_name(device),
    tostring(raw_value(value))
  ))
end

local function handle_standard_battery_voltage(_, device, value)
  -- Same reason as above: use Aqara's 0x00F7 battery struct instead.
  log.debug(string.format(
    "[FP300][%s] ignoring standard BatteryVoltage raw=%s",
    device_name(device),
    tostring(raw_value(value))
  ))
end

local function handle_aqara_attribute_report(_, device, value)
  local parsed = parse_aqara_attribute_report(raw_value(value))
  local has_battery_data = parsed.battery_raw_17 ~= nil or parsed.battery_raw_18 ~= nil

  if has_battery_data then
    device:set_field(FIELDS.BATTERY_LAST_STRUCT_TIME, os.time(), { persist = true })
  end

  -- Tag 0x18 is the FP300's own battery gauge and is authoritative.
  local pct = tonumber(parsed.battery_raw_18)
  if pct ~= nil and pct >= 0 and pct <= 100 then
    emit_battery_percent(device, pct, "from Aqara 0x00F7 tag 0x18")
    return
  end

  -- Compatibility fallback for older/odd payloads where only voltage is present.
  local millivolts = normalize_aqara_battery_voltage(parsed.battery_raw_17)
  if millivolts ~= nil then
    local derived = clamp_battery_percentage(millivolts)
    if derived ~= nil then
      emit_battery_percent(device, derived, string.format("derived from Aqara 0x00F7 tag 0x17 (%d mV)", millivolts))
      return
    end
  end

  if has_battery_data then
    log.warn(string.format("[FP300][%s] 0x00F7 battery struct did not contain a usable gauge", device_name(device)))
  end
end

local function handle_prevent_leave(_, device, value)
  log_status_value(device, ATTR.PREVENT_LEAVE, value)
  local current = raw_value(value)
  if current == false or current == 0 then
    safe_build_send(device, "prevent-leave", function()
      return write_custom_attribute(device, ATTR.PREVENT_LEAVE, data_types.Boolean, true)
    end)
  end
end

local function handle_target_distance(_, device, value)
  log_status_value(device, ATTR.TARGET_DISTANCE, value)
  local raw = tonumber(raw_value(value))
  if raw == nil then return end
  local meters = math.floor(((raw / 100.0) * 100) + 0.5) / 100
  local previous = get_field_value(device, FIELDS.TARGET_DISTANCE_METERS)
  device:set_field(FIELDS.TARGET_DISTANCE_METERS, meters, { persist = false })

  if target_distance_cap ~= nil and target_distance_cap.distance ~= nil then
    device:emit_event(target_distance_cap.distance({ value = meters, unit = "m" }))
  end

  if previous == nil or previous ~= meters then
    log.info(string.format("[FP300][%s] target distance = %.2f m", device_name(device), meters))
  end
end

local function handle_detection_range_raw(_, device, value)
  log_status_value(device, ATTR.DETECTION_RANGE_RAW, value)
  local raw = raw_value(value)

  if type(raw) == "string" then
    device:set_field(FIELDS.DETECTION_RANGE_RAW, raw, { persist = false })
    if #raw >= 5 then
      local prefix = (raw:byte(1) or 0) + ((raw:byte(2) or 0) << 8)
      local mask = (raw:byte(3) or 0) + ((raw:byte(4) or 0) << 8) + ((raw:byte(5) or 0) << 16)
      device:set_field(FIELDS.DETECTION_RANGE_PREFIX, prefix, { persist = true })
      device:set_field(FIELDS.DETECTION_RANGE_MASK, mask, { persist = true })
      log.info(string.format("[FP300][%s] detection range prefix=0x%04X mask=0x%06X", device_name(device), prefix, mask))
    elseif #raw >= 3 then
      local legacy_mask = (raw:byte(1) or 0) + ((raw:byte(2) or 0) << 8) + ((raw:byte(3) or 0) << 16)
      device:set_field(FIELDS.DETECTION_RANGE_MASK, legacy_mask, { persist = true })
      log.info(string.format("[FP300][%s] legacy detection range mask=0x%06X", device_name(device), legacy_mask))
    end
  elseif type(raw) == "number" then
    device:set_field(FIELDS.DETECTION_RANGE_MASK, raw, { persist = true })
    log.info(string.format("[FP300][%s] numeric detection range mask=0x%06X", device_name(device), raw))
  end
end

local function handle_led_schedule(_, device, value)
  log_status_value(device, ATTR.LED_SCHEDULE_RAW, value)
  local raw_number = tonumber(raw_value(value))
  if raw_number ~= nil then
    device:set_field(FIELDS.LED_SCHEDULE_RAW, raw_number, { persist = true })
  end
end

local function handle_ota_info(_, device, value)
  log_status_value(device, ATTR.OTA_INFO, value)
  local file_version = tonumber(raw_value(value))
  if file_version == nil then return end

  local version = KNOWN_AQARA_FIRMWARE[file_version]
  if version == nil then
    version = string.format("Aqara fileVersion %d", file_version)
  end

  device:set_field(FIELDS.FIRMWARE_VERSION, version, { persist = true })
  log.info(string.format(
    "[FP300][%s] firmware from Aqara 0x00EE fileVersion %d -> %s",
    device_name(device),
    file_version,
    version
  ))
  device:emit_event(capabilities.firmwareUpdate.currentVersion({ value = version }))
end
local function status_only_handler(attribute_id)
  return function(_, device, value)
    log_status_value(device, attribute_id, value)
  end
end

local function sampling_status_handler(attribute_id, pending_field, confirmed_field)
  return function(_, device, value)
    log_status_value(device, attribute_id, value)
    local actual = tonumber(raw_value(value))
    if actual == nil then
      return
    end
    device:set_field(confirmed_field, actual, { persist = true })

    local pending = get_field_value(device, pending_field)
    if pending == nil then
      return
    end

    if actual == tonumber(pending) then
      log.info(string.format(
        "[FP300][%s] confirmed %s (0x%04X) = %d; clearing pending retry",
        device_name(device),
        ATTR_LABELS[attribute_id] or "sampling mode",
        attribute_id,
        actual
      ))
      device:set_field(pending_field, nil, { persist = true })
      device:set_field(FIELDS.PENDING_SAMPLING_RETRY_COUNT, 0, { persist = true })
    else
      log.warn(string.format(
        "[FP300][%s] %s readback mismatch: wanted %s, device reports %s; keeping pending retry",
        device_name(device),
        ATTR_LABELS[attribute_id] or "sampling mode",
        tostring(pending),
        tostring(actual)
      ))
    end
  end
end

local function handle_presence_detection_options(_, device, value)
  log_status_value(device, ATTR.PRESENCE_DETECTION_OPTIONS, value)
  local mode = tonumber(raw_value(value))
  if mode ~= nil then
    device:set_field(FIELDS.LAST_PRESENCE_MODE, mode, { persist = true })
  end
end

local function handle_multistate_present_value(_, device, value)
  log.info(string.format(
    "[FP300][%s] MultistateInput PresentValue (0x0012/0x0055) = %s",
    device_name(device),
    format_value_for_log(value)
  ))
end

local function encode_time_string(value)
  if type(value) ~= "string" then return nil end
  local hours, minutes = string.match(value, "^(%d%d):(%d%d)$")
  hours = tonumber(hours)
  minutes = tonumber(minutes)
  if hours == nil or minutes == nil then return nil end
  if hours < 0 or hours > 23 or minutes < 0 or minutes > 59 then return nil end
  return hours, minutes
end

local function encode_led_schedule(start_time, end_time)
  local start_hour, start_min = encode_time_string(start_time)
  local end_hour, end_min = encode_time_string(end_time)
  if start_hour == nil or end_hour == nil then return nil end
  return start_hour | (start_min << 8) | (end_hour << 16) | (end_min << 24)
end

local function build_detection_range_raw(mask, prefix)
  local safe_prefix = clamp_number(tonumber(prefix) or 0x0300, 0, 0xFFFF) or 0x0300
  local safe_mask = clamp_number(tonumber(mask) or 0xFFFFFF, 0, 0xFFFFFF) or 0xFFFFFF

  local b0 = safe_prefix & 0xFF
  local b1 = (safe_prefix >> 8) & 0xFF
  local b2 = safe_mask & 0xFF
  local b3 = (safe_mask >> 8) & 0xFF
  local b4 = (safe_mask >> 16) & 0xFF

  return string.char(b0, b1, b2, b3, b4), safe_prefix, safe_mask
end

local function get_detection_range_mask_from_preferences(device)
  local old_mask = get_field_value(device, FIELDS.DETECTION_RANGE_MASK) or 0xFFFFFF
  local prefs = device.preferences or {}
  local bands = {
    prefs.fp300Range0to1,
    prefs.fp300Range1to2,
    prefs.fp300Range2to3,
    prefs.fp300Range3to4,
    prefs.fp300Range4to5,
    prefs.fp300Range5to6,
  }

  local new_mask = old_mask
  for band_index, enabled in ipairs(bands) do
    local group_shift = (band_index - 1) * 4
    local band_bits = 0x0F << group_shift
    if enabled == nil or enabled == true then
      new_mask = (new_mask | band_bits)
    else
      new_mask = (new_mask & (~band_bits))
    end
  end
  return new_mask & 0xFFFFFF
end

local function write_detection_range_mask(device, mask, force_label)
  local current_prefix = get_field_number(device, FIELDS.DETECTION_RANGE_PREFIX, 0x0300) or 0x0300
  local raw_bytes, safe_prefix, safe_mask = build_detection_range_raw(mask, current_prefix)
  safe_build_send(device, force_label or "detection range", function()
    return write_custom_attribute(device, ATTR.DETECTION_RANGE_RAW, data_types.OctetString, raw_bytes)
  end)
  device:set_field(FIELDS.DETECTION_RANGE_PREFIX, safe_prefix, { persist = true })
  device:set_field(FIELDS.DETECTION_RANGE_MASK, safe_mask, { persist = true })
  device:set_field(FIELDS.DETECTION_RANGE_RAW, raw_bytes, { persist = false })
  log.info(string.format("[FP300][%s] wrote detection range prefix=0x%04X mask=0x%06X", device_name(device), safe_prefix, safe_mask))
end

local function write_pref_attribute(device, attribute_id, data_type, value, label)
  log.info(string.format(
    "[FP300][%s] writing %s (0x%04X) = %s",
    device_name(device),
    label or ATTR_LABELS[attribute_id] or "attribute",
    attribute_id,
    format_value_for_log(value)
  ))
  return safe_build_send(device, label or string.format("write 0x%04X", attribute_id), function()
    return write_custom_attribute(device, attribute_id, data_type, value)
  end)
end

local function schedule_preference_readback(device, attribute_id, label)
  device.thread:call_with_delay(1, function()
    safe_build_send(device, label or string.format("readback 0x%04X", attribute_id), function()
      return read_custom_attribute(device, attribute_id)
    end)
  end)
end

local function queue_sampling_write(device, attribute_id, pending_field, value, label)
  device:set_field(pending_field, value, { persist = true })
  device:set_field(FIELDS.PENDING_SAMPLING_RETRY_COUNT, 0, { persist = true })
  device:set_field(FIELDS.PENDING_SAMPLING_LAST_ATTEMPT, os.time(), { persist = false })
  write_pref_attribute(device, attribute_id, data_types.Uint8, value, label)
  schedule_preference_readback(device, attribute_id, (label or "sampling") .. " readback")
end

retry_pending_sampling = function(device, reason)
  local pending_temp_hum = get_field_value(device, FIELDS.PENDING_TEMP_HUM_SAMPLING)
  local pending_light = get_field_value(device, FIELDS.PENDING_LIGHT_SAMPLING)
  if pending_temp_hum == nil and pending_light == nil then
    return
  end

  local retry_count = get_field_number(device, FIELDS.PENDING_SAMPLING_RETRY_COUNT, 0) or 0
  if retry_count >= SAMPLING_MAX_RETRIES then
    log.warn(string.format(
      "[FP300][%s] pending sampling change not confirmed after %d wake-window retries; leaving it pending until the user changes the setting again",
      device_name(device),
      retry_count
    ))
    return
  end

  local now = os.time()
  local last_attempt = get_field_number(device, FIELDS.PENDING_SAMPLING_LAST_ATTEMPT, 0) or 0
  if last_attempt > 0 and (now - last_attempt) < SAMPLING_RETRY_DEBOUNCE_SECONDS then
    return
  end
  retry_count = retry_count + 1
  device:set_field(FIELDS.PENDING_SAMPLING_RETRY_COUNT, retry_count, { persist = true })
  device:set_field(FIELDS.PENDING_SAMPLING_LAST_ATTEMPT, now, { persist = false })

  log.info(string.format(
    "[FP300][%s] retrying pending sampling change(s) while device is awake (%s), attempt %d/%d",
    device_name(device),
    reason or "report",
    retry_count,
    SAMPLING_MAX_RETRIES
  ))

  if pending_temp_hum ~= nil then
    write_pref_attribute(device, ATTR.TEMP_HUMIDITY_SAMPLING, data_types.Uint8, tonumber(pending_temp_hum), "retry temp/humidity sampling")
    schedule_preference_readback(device, ATTR.TEMP_HUMIDITY_SAMPLING, "retry temp/humidity sampling readback")
  end
  if pending_light ~= nil then
    write_pref_attribute(device, ATTR.LIGHT_SAMPLING, data_types.Uint8, tonumber(pending_light), "retry light sampling")
    schedule_preference_readback(device, ATTR.LIGHT_SAMPLING, "retry light sampling readback")
  end
end

local function run_repair_detection(device)
  local prefs = device.preferences or {}
  log.warn(string.format("[FP300][%s] running firmware-update detection repair sequence", device_name(device)))

  local presence_mode_map = { both = 0, mmwave = 1, pir = 2 }
  local sensitivity_map = { low = 1, medium = 2, high = 3 }
  local presence_mode = presence_mode_map[prefs.fp300PresenceMode or "both"] or 0
  local sensitivity = sensitivity_map[prefs.fp300MotionSensitivity or "medium"] or 2
  local absence_delay = clamp_number(tonumber(prefs.fp300AbsenceDelay) or 10, 1, 300) or 10
  local pir_interval = clamp_number(tonumber(prefs.fp300PirInterval) or 10, 2, 300) or 10
  local mask = nil

  if prefs.fp300DetectionRangeMask ~= nil then
    mask = clamp_number(tonumber(prefs.fp300DetectionRangeMask) or 0xFFFFFF, 0, 0xFFFFFF)
  else
    mask = get_detection_range_mask_from_preferences(device)
  end

  write_pref_attribute(device, ATTR.PRESENCE_DETECTION_OPTIONS, data_types.Uint8, presence_mode, "repair presence mode")
  write_pref_attribute(device, ATTR.MOTION_SENSITIVITY, data_types.Uint8, sensitivity, "repair motion sensitivity")
  write_pref_attribute(device, ATTR.ABSENCE_DELAY_TIMER, data_types.Uint32, absence_delay, "repair absence delay")
  write_pref_attribute(device, ATTR.PIR_DETECTION_INTERVAL, data_types.Uint16, pir_interval, "repair PIR interval")
  write_pref_attribute(device, ATTR.AI_ADAPTIVE_SENSITIVITY, data_types.Uint8, prefs.fp300AiAdaptive and 1 or 0, "repair AI adaptive")
  write_pref_attribute(device, ATTR.AI_INTERFERENCE_IDENT, data_types.Uint8, prefs.fp300AiInterference and 1 or 0, "repair AI interference")
  write_detection_range_mask(device, mask, "repair detection range")

  device.thread:call_with_delay(2, function()
    refresh_all(device, "repair readback")
  end)
end

local function apply_preferences(driver, device, old_prefs, force_all)
  local prefs = device.preferences or {}
  old_prefs = old_prefs or {}

  local function changed(pref_id)
    return force_all or old_prefs[pref_id] ~= prefs[pref_id]
  end

  if changed("fp300RepairDetection") and prefs.fp300RepairDetection == true then
    run_repair_detection(device)
  end

  if changed("fp300ReconfigRpt") and prefs.fp300ReconfigRpt == true then
    configure_lumi_detection_reporting(driver, device, "manual preference")
  end

  if changed("fp300BatteryMode") then
    log.info(string.format(
      "[FP300][%s] legacy battery interpretation preference retained for profile compatibility; v1.0.6 uses Aqara 0x00F7 tag 0x18",
      device_name(device)
    ))
  end

  if force_all or changed("fp300DetectionRangeMask") then
    local mask = clamp_number(tonumber(prefs.fp300DetectionRangeMask) or get_detection_range_mask_from_preferences(device), 0, 0xFFFFFF)
    write_detection_range_mask(device, mask, force_all and "configure detection range" or "preference detection range")
  elseif changed("fp300Range0to1") or changed("fp300Range1to2") or changed("fp300Range2to3") or changed("fp300Range3to4") or changed("fp300Range4to5") or changed("fp300Range5to6") then
    write_detection_range_mask(device, get_detection_range_mask_from_preferences(device), "preference detection range bands")
  end

  if changed("fp300PresenceMode") then
    local map = { both = 0, mmwave = 1, pir = 2 }
    local value = map[prefs.fp300PresenceMode or "both"]
    if value ~= nil then
      device:set_field(FIELDS.LAST_PRESENCE_MODE, value, { persist = true })
      write_pref_attribute(device, ATTR.PRESENCE_DETECTION_OPTIONS, data_types.Uint8, value, "presence mode")
    end
  end

  if changed("fp300MotionSensitivity") then
    local map = { low = 1, medium = 2, high = 3 }
    local value = map[prefs.fp300MotionSensitivity or "medium"]
    if value ~= nil then
      write_pref_attribute(device, ATTR.MOTION_SENSITIVITY, data_types.Uint8, value, "motion sensitivity")
    end
  end

  if changed("fp300AbsenceDelay") then
    local value = clamp_number(tonumber(prefs.fp300AbsenceDelay) or 10, 1, 300)
    write_pref_attribute(device, ATTR.ABSENCE_DELAY_TIMER, data_types.Uint32, value, "absence delay")
  end

  if changed("fp300PirInterval") then
    local value = clamp_number(tonumber(prefs.fp300PirInterval) or 10, 2, 300)
    write_pref_attribute(device, ATTR.PIR_DETECTION_INTERVAL, data_types.Uint16, value, "PIR interval")
  end

  if changed("fp300AiAdaptive") then
    write_pref_attribute(device, ATTR.AI_ADAPTIVE_SENSITIVITY, data_types.Uint8, prefs.fp300AiAdaptive and 1 or 0, "AI adaptive")
  end

  if changed("fp300AiInterference") then
    write_pref_attribute(device, ATTR.AI_INTERFERENCE_IDENT, data_types.Uint8, prefs.fp300AiInterference and 1 or 0, "AI interference")
  end

  if changed("fp300TempHumSampling") then
    local map = { off = 0, low = 1, medium = 2, high = 3, custom = 4 }
    local mode = normalize_sampling_pref(prefs.fp300TempHumSampling, "medium")
    local value = map[mode]
    if value ~= nil then
      queue_sampling_write(device, ATTR.TEMP_HUMIDITY_SAMPLING, FIELDS.PENDING_TEMP_HUM_SAMPLING, value, "temp/humidity sampling")
    end
  end

  if changed("fp300TempHumSamplePeriod") then
    local value = clamp_number(tonumber(prefs.fp300TempHumSamplePeriod) or 60, 0.5, 3600)
    write_pref_attribute(device, ATTR.TEMP_HUMIDITY_SAMPLING_PERIOD, data_types.Uint32, math.floor((value * 1000) + 0.5), "temp/humidity sample period")
  end

  if changed("fp300TempRptInterval") then
    local value = clamp_number(tonumber(prefs.fp300TempRptInterval) or 600, 600, 3600)
    write_pref_attribute(device, ATTR.TEMP_REPORTING_INTERVAL, data_types.Uint32, math.floor((value * 1000) + 0.5), "temperature report interval")
  end

  if changed("fp300TempRptThreshold") then
    local value = clamp_number(tonumber(prefs.fp300TempRptThreshold) or 0.2, 0.2, 3.0)
    write_pref_attribute(device, ATTR.TEMP_REPORTING_THRESHOLD, data_types.Uint16, math.floor((value * 100) + 0.5), "temperature report threshold")
  end

  if changed("fp300TempReportingMode") then
    local map = { threshold = 1, interval = 2, both = 3 }
    local value = map[prefs.fp300TempReportingMode or "both"]
    if value ~= nil then
      write_pref_attribute(device, ATTR.TEMP_REPORTING_MODE, data_types.Uint8, value, "temperature report mode")
    end
  end

  if changed("fp300HumRptInterval") then
    local value = clamp_number(tonumber(prefs.fp300HumRptInterval) or 600, 600, 3600)
    write_pref_attribute(device, ATTR.HUMIDITY_REPORTING_INTERVAL, data_types.Uint32, math.floor((value * 1000) + 0.5), "humidity report interval")
  end

  if changed("fp300HumRptThreshold") then
    local value = clamp_number(tonumber(prefs.fp300HumRptThreshold) or 2.0, 2.0, 15.0)
    write_pref_attribute(device, ATTR.HUMIDITY_REPORTING_THRESHOLD, data_types.Uint16, math.floor((value * 100) + 0.5), "humidity report threshold")
  end

  if changed("fp300HumRptMode") then
    local map = { threshold = 1, interval = 2, both = 3 }
    local value = map[prefs.fp300HumRptMode or "both"]
    if value ~= nil then
      write_pref_attribute(device, ATTR.HUMIDITY_REPORTING_MODE, data_types.Uint8, value, "humidity report mode")
    end
  end

  if changed("fp300LightSampling") then
    local map = { off = 0, low = 1, medium = 2, high = 3, custom = 4 }
    local mode = normalize_sampling_pref(prefs.fp300LightSampling, "medium")
    local value = map[mode]
    if value ~= nil then
      queue_sampling_write(device, ATTR.LIGHT_SAMPLING, FIELDS.PENDING_LIGHT_SAMPLING, value, "light sampling")
    end
  end

  if changed("fp300LightSamplingPeriod") then
    local value = clamp_number(tonumber(prefs.fp300LightSamplingPeriod) or 60, 0.5, 3600)
    write_pref_attribute(device, ATTR.LIGHT_SAMPLING_PERIOD, data_types.Uint32, math.floor((value * 1000) + 0.5), "light sampling period")
  end

  if changed("fp300LightRptInterval") then
    local value = clamp_number(tonumber(prefs.fp300LightRptInterval) or 60, 20, 3600)
    write_pref_attribute(device, ATTR.LIGHT_REPORTING_INTERVAL, data_types.Uint32, math.floor((value * 1000) + 0.5), "light report interval")
  end

  if changed("fp300LightRptThreshold") then
    local value = clamp_number(tonumber(prefs.fp300LightRptThreshold) or 3.0, 3.0, 20.0)
    write_pref_attribute(device, ATTR.LIGHT_REPORTING_THRESHOLD, data_types.Uint16, math.floor((value * 100) + 0.5), "light report threshold")
  end

  if changed("fp300LightReportingMode") then
    local map = { threshold = 1, interval = 2, both = 3 }
    local value = map[prefs.fp300LightReportingMode or "both"]
    if value ~= nil then
      write_pref_attribute(device, ATTR.LIGHT_REPORTING_MODE, data_types.Uint8, value, "light report mode")
    end
  end

  if changed("fp300LedDisabledNight") then
    write_pref_attribute(device, ATTR.LED_DISABLED_NIGHT, data_types.Boolean, prefs.fp300LedDisabledNight and true or false, "LED disabled at night")
  end

  if changed("fp300LedScheduleStart") or changed("fp300LedScheduleEnd") then
    local encoded = encode_led_schedule(prefs.fp300LedScheduleStart, prefs.fp300LedScheduleEnd)
    if encoded ~= nil then
      write_pref_attribute(device, ATTR.LED_SCHEDULE_RAW, data_types.Uint32, encoded, "LED schedule")
      device:set_field(FIELDS.LED_SCHEDULE_RAW, encoded, { persist = true })
    end
  end

  if changed("fp300TrackDist") and prefs.fp300TrackDist == true then
    write_pref_attribute(device, ATTR.TRACK_TARGET_DISTANCE, data_types.Uint8, 1, "track target distance")
    device.thread:call_with_delay(1, function()
      safe_build_send(device, "read target distance", function()
        return read_custom_attribute(device, ATTR.TARGET_DISTANCE)
      end)
    end)
    device.thread:call_with_delay(3, function()
      safe_build_send(device, "read target distance", function()
        return read_custom_attribute(device, ATTR.TARGET_DISTANCE)
      end)
    end)
  end

  if changed("fp300SpatialLearn") and prefs.fp300SpatialLearn == true then
    write_pref_attribute(device, ATTR.SPATIAL_LEARNING, data_types.Uint8, 1, "spatial learning")
  end

  if changed("fp300RestartDevice") and prefs.fp300RestartDevice == true then
    write_pref_attribute(device, ATTR.RESTART_DEVICE, data_types.Boolean, true, "restart device")
  end
end

local function added_handler(_, device)
  device:emit_event(capabilities.presenceSensor.presence("not present"))
  device:emit_event(capabilities.motionSensor.motion("inactive"))
end

local function init_handler(_, device)
  log.info(string.format("[FP300][%s] init %s", device_name(device), DRIVER_VERSION))
  if get_field_value(device, FIELDS.DETECTION_RANGE_MASK) == nil then
    device:set_field(FIELDS.DETECTION_RANGE_MASK, 0xFFFFFF, { persist = true })
  end
  if get_field_value(device, FIELDS.DETECTION_RANGE_PREFIX) == nil then
    device:set_field(FIELDS.DETECTION_RANGE_PREFIX, 0x0300, { persist = true })
  end

  -- v1.0.3 exposed sampling Off as boolean/string false, while v1.0.4 could
  -- still lose a correct Off write if the sleepy device was unavailable. Requeue
  -- only explicit Off preferences; never rewrite normal sampling modes on update.
  local prefs = device.preferences or {}
  if normalize_sampling_pref(prefs.fp300TempHumSampling, "medium") == "off"
      and get_field_number(device, FIELDS.CONFIRMED_TEMP_HUM_SAMPLING, -1) ~= 0
      and get_field_value(device, FIELDS.PENDING_TEMP_HUM_SAMPLING) == nil then
    queue_sampling_write(device, ATTR.TEMP_HUMIDITY_SAMPLING, FIELDS.PENDING_TEMP_HUM_SAMPLING, 0, "ensure temp/humidity sampling Off")
  end
  if normalize_sampling_pref(prefs.fp300LightSampling, "medium") == "off"
      and get_field_number(device, FIELDS.CONFIRMED_LIGHT_SAMPLING, -1) ~= 0
      and get_field_value(device, FIELDS.PENDING_LIGHT_SAMPLING) == nil then
    queue_sampling_write(device, ATTR.LIGHT_SAMPLING, FIELDS.PENDING_LIGHT_SAMPLING, 0, "ensure light sampling Off")
  end
end

local function do_configure(driver, device)
  log.info(string.format("[FP300][%s] configuring %s", device_name(device), DRIVER_VERSION))
  local hub_eui = driver.environment_info and driver.environment_info.hub_zigbee_eui
  if hub_eui then
    safe_send(device, device_management.build_bind_request(device, TemperatureMeasurement.ID, hub_eui), "bind temp")
    safe_send(device, device_management.build_bind_request(device, RelativeHumidity.ID, hub_eui), "bind humidity")
    safe_send(device, device_management.build_bind_request(device, IlluminanceMeasurement.ID, hub_eui), "bind illuminance")
  end

  safe_send(device, TemperatureMeasurement.attributes.MeasuredValue:configure_reporting(device, 30, 300, 20), "cfg temp")
  safe_send(device, RelativeHumidity.attributes.MeasuredValue:configure_reporting(device, 30, 300, 100), "cfg humidity")
  safe_send(device, IlluminanceMeasurement.attributes.MeasuredValue:configure_reporting(device, 30, 300, 1000), "cfg illuminance")

  -- Firmware 0.0.0_6542 may answer manual reads but not
  -- autonomously report the proprietary Lumi presence/PIR attributes.
  -- Bind 0xFCC0 and configure reporting for 0x0142 and 0x014D.
  configure_lumi_detection_reporting(driver, device, "doConfigure")

  safe_build_send(device, "prevent-leave", function()
    return write_custom_attribute(device, ATTR.PREVENT_LEAVE, data_types.Boolean, true)
  end)

  -- Keep configure conservative. Do not force-write every preference
  -- during driver switch/install. Existing detection settings should remain intact;
  -- use the explicit repair preference when a forced detection rewrite is desired.

  device.thread:call_with_delay(4, function()
    refresh_all(device, "configure readback")
  end)
end

local function refresh_handler(_, device, _)
  refresh_all(device, "manual refresh")
end

local function info_changed(driver, device, _, args)
  local old_prefs = {}
  if args and args.old_st_store and args.old_st_store.preferences then
    old_prefs = args.old_st_store.preferences
  end

  local generation = (get_field_number(device, FIELDS.INFO_CHANGED_GENERATION, 0) or 0) + 1
  device:set_field(FIELDS.INFO_CHANGED_GENERATION, generation, { persist = false })

  device.thread:call_with_delay(INFO_CHANGED_DEBOUNCE_SECONDS, function()
    if get_field_value(device, FIELDS.INFO_CHANGED_GENERATION) ~= generation then
      return
    end
    apply_preferences(driver, device, old_prefs, false)
  end)
end

local supported_capabilities = {
  capabilities.presenceSensor,
  capabilities.motionSensor,
  capabilities.battery,
  capabilities.firmwareUpdate,
  capabilities.temperatureMeasurement,
  capabilities.relativeHumidityMeasurement,
  capabilities.illuminanceMeasurement,
  capabilities.refresh,
}

if target_distance_cap ~= nil then
  table.insert(supported_capabilities, target_distance_cap)
end

local fp300_driver_template = {
  supported_capabilities = supported_capabilities,
  capability_handlers = {
    [capabilities.refresh.ID] = {
      [capabilities.refresh.commands.refresh.NAME] = refresh_handler,
    },
  },
  zigbee_handlers = {
    attr = {
      [TemperatureMeasurement.ID] = {
        [TemperatureMeasurement.attributes.MeasuredValue.ID] = handle_temperature,
      },
      [RelativeHumidity.ID] = {
        [RelativeHumidity.attributes.MeasuredValue.ID] = handle_humidity,
      },
      [IlluminanceMeasurement.ID] = {
        [IlluminanceMeasurement.attributes.MeasuredValue.ID] = handle_illuminance,
      },
      [PowerConfiguration.ID] = {
        [PowerConfiguration.attributes.BatteryPercentageRemaining.ID] = handle_standard_battery_percentage,
        [PowerConfiguration.attributes.BatteryVoltage.ID] = handle_standard_battery_voltage,
      },
      [MULTISTATE_INPUT_CLUSTER_ID] = {
        [MULTISTATE_PRESENT_VALUE_ATTR] = handle_multistate_present_value,
      },
      [AQARA_CLUSTER_ID] = {
        [ATTR.AQARA_ATTRIBUTE_REPORT] = handle_aqara_attribute_report,
        [ATTR.OTA_INFO] = handle_ota_info,
        [ATTR.PREVENT_LEAVE] = handle_prevent_leave,
        [ATTR.BATTERY_VOLTAGE] = handle_battery,
        [ATTR.PRESENCE] = handle_presence,
        [ATTR.PIR_DETECTION] = handle_pir_detection,
        [ATTR.MOTION_SENSITIVITY] = status_only_handler(ATTR.MOTION_SENSITIVITY),
        [ATTR.PIR_DETECTION_INTERVAL] = status_only_handler(ATTR.PIR_DETECTION_INTERVAL),
        [ATTR.AI_ADAPTIVE_SENSITIVITY] = status_only_handler(ATTR.AI_ADAPTIVE_SENSITIVITY),
        [ATTR.AI_INTERFERENCE_IDENT] = status_only_handler(ATTR.AI_INTERFERENCE_IDENT),
        [ATTR.TEMP_HUMIDITY_SAMPLING] = sampling_status_handler(ATTR.TEMP_HUMIDITY_SAMPLING, FIELDS.PENDING_TEMP_HUM_SAMPLING, FIELDS.CONFIRMED_TEMP_HUM_SAMPLING),
        [ATTR.TEMP_HUMIDITY_SAMPLING_PERIOD] = status_only_handler(ATTR.TEMP_HUMIDITY_SAMPLING_PERIOD),
        [ATTR.TEMP_REPORTING_INTERVAL] = status_only_handler(ATTR.TEMP_REPORTING_INTERVAL),
        [ATTR.TEMP_REPORTING_THRESHOLD] = status_only_handler(ATTR.TEMP_REPORTING_THRESHOLD),
        [ATTR.TEMP_REPORTING_MODE] = status_only_handler(ATTR.TEMP_REPORTING_MODE),
        [ATTR.HUMIDITY_REPORTING_INTERVAL] = status_only_handler(ATTR.HUMIDITY_REPORTING_INTERVAL),
        [ATTR.HUMIDITY_REPORTING_THRESHOLD] = status_only_handler(ATTR.HUMIDITY_REPORTING_THRESHOLD),
        [ATTR.HUMIDITY_REPORTING_MODE] = status_only_handler(ATTR.HUMIDITY_REPORTING_MODE),
        [ATTR.LIGHT_SAMPLING] = sampling_status_handler(ATTR.LIGHT_SAMPLING, FIELDS.PENDING_LIGHT_SAMPLING, FIELDS.CONFIRMED_LIGHT_SAMPLING),
        [ATTR.LIGHT_SAMPLING_PERIOD] = status_only_handler(ATTR.LIGHT_SAMPLING_PERIOD),
        [ATTR.LIGHT_REPORTING_INTERVAL] = status_only_handler(ATTR.LIGHT_REPORTING_INTERVAL),
        [ATTR.LIGHT_REPORTING_THRESHOLD] = status_only_handler(ATTR.LIGHT_REPORTING_THRESHOLD),
        [ATTR.LIGHT_REPORTING_MODE] = status_only_handler(ATTR.LIGHT_REPORTING_MODE),
        [ATTR.ABSENCE_DELAY_TIMER] = status_only_handler(ATTR.ABSENCE_DELAY_TIMER),
        [ATTR.PRESENCE_DETECTION_OPTIONS] = handle_presence_detection_options,
        [ATTR.TARGET_DISTANCE] = handle_target_distance,
        [ATTR.DETECTION_RANGE_RAW] = handle_detection_range_raw,
        [ATTR.LED_DISABLED_NIGHT] = status_only_handler(ATTR.LED_DISABLED_NIGHT),
        [ATTR.LED_SCHEDULE_RAW] = handle_led_schedule,
      },
    },
  },
  lifecycle_handlers = {
    init = init_handler,
    added = added_handler,
    doConfigure = do_configure,
    infoChanged = info_changed,
  },
  can_handle = can_handle_fp300,
  health_check = false,
  shared_device_thread_enabled = true,
}

local driver = ZigbeeDriver("aqara-fp300", fp300_driver_template)
driver:run()
