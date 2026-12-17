-- SmartThings capability projection. Pure protocol and mode decisions stay
-- in events.lua/engine.lua; this module only emits supported profile events.
local capabilities = require "st.capabilities"
local log = require "log"
local constants = require "aqara_p100.constants"
local engine = require "aqara_p100.engine"
local settings = require "aqara_p100.settings"
local mode_read = require "aqara_p100.mode_read"
local acceleration = require "aqara_p100.acceleration"
local reset_experiment = require "aqara_p100.reset_experiment"

local M = {}
local C = constants.CAPABILITY
local QUIET = { visibility = { displayed = false } }
-- Key troubleshooting results are shown in device History, where the app
-- displays the full text (the detail tiles truncate it). Each is emitted
-- only when its text changes. Routine values stay hidden.
local VISIBLE = nil

local function supports(device, id)
  if type(device.supports_capability_by_id) == "function" then
    local ok, result = pcall(device.supports_capability_by_id, device, id, "main")
    if ok then return result == true end
  end
  local main = device.profile and device.profile.components
      and device.profile.components.main
  local listed = main and main.capabilities
  if type(listed) ~= "table" then return false end
  for key, capability in pairs(listed) do
    if key == id or capability == id
        or (type(capability) == "table"
          and (capability.id == id or capability.ID == id)) then
      return true
    end
  end
  return false
end

M.supports = supports

local PUBLISHED_ATTRIBUTES = {
  [C.ACTION] = { "lastAction" },
  [C.ORIENTATION] = { "orientation" },
  [C.POSTURE] = { "posture" },
  [C.ADVANCED] = {
    "initialTiltAngle", "stationaryTiltAngle", "tiltAngleDeviation",
    "peakTiltAngle", "vibrationDuration", "movementDuration"
  },
  [C.CONFIGURATION] = {
    "operatingMode", "observedMode", "modeEvidence", "modeConflict",
    "configurationStatus", "calibrationGuidance"
  },
  [C.DIAGNOSTICS] = {
    "lastWriteStatus", "lastWriteResponse", "lastReportingResponse", "lastModeReadStatus",
    "accelerationStatus", "resetExperimentStatus",
    "lastReport", "lastReportAt", "lastApplicationReportAt",
    "lastSensorEvent", "lastSensorEventAt", "telemetryStatus",
    "lastTelemetryReportAt", "applicationVersion", "stackVersion",
    "hardwareVersion", "manufacturerName", "modelIdentifier",
    "dateCode", "softwareBuildId"
  }
}

function M.reset_published_state(device)
  for id, attributes in pairs(PUBLISHED_ATTRIBUTES) do
    local prefix = "aqara_p100_published_" .. id:gsub("[^%w]", "_") .. "_"
    for _, attribute in ipairs(attributes) do
      device:set_field(prefix .. attribute, nil)
    end
  end
end

local function emit_standard(device, id, make_event)
  if not supports(device, id) then return false end
  local ok, err = pcall(function() device:emit_event(make_event()) end)
  if not ok then
    log.warn("Aqara P100 standard capability event failed: " .. tostring(err))
    return false
  end
  return true
end

local function emit_custom(device, id, attribute, value, options, only_if_changed)
  if not supports(device, id) then return false end
  local field = "aqara_p100_published_" .. id:gsub("[^%w]", "_")
      .. "_" .. attribute
  if only_if_changed and device:get_field(field) == value then return true end

  local ok, err = pcall(function()
    local capability = capabilities[id]
    if type(capability) ~= "table" then
      error("custom capability unavailable: " .. id)
    end
    local constructor = capability[attribute]
    if constructor == nil then
      error("custom attribute unavailable: " .. id .. "." .. attribute)
    end
    local event = constructor(value, options)
    device:emit_event(event)
  end)
  if not ok then
    log.warn("Aqara P100 custom capability event failed: " .. tostring(err))
    return false
  end
  if only_if_changed then device:set_field(field, value) end
  return true
end

local function emit_observation(device, item)
  local kind = item.kind
  if kind == "battery" then
    return emit_standard(device, capabilities.battery.ID, function()
      return capabilities.battery.battery(item.value)
    end)
  elseif kind == "batteryVoltage" then
    return emit_standard(device, capabilities.voltageMeasurement.ID, function()
      return capabilities.voltageMeasurement.voltage({
        value = item.value / 1000,
        unit = "V"
      })
    end)
  elseif kind == "contact" then
    return emit_standard(device, capabilities.contactSensor.ID, function()
      if item.value == "open" then
        return capabilities.contactSensor.contact.open()
      end
      return capabilities.contactSensor.contact.closed()
    end)
  elseif kind == "acceleration" then
    if item.value ~= "active" and item.value ~= "inactive" then return false end
    return emit_standard(device, capabilities.accelerationSensor.ID, function()
      return capabilities.accelerationSensor.acceleration[item.value]()
    end)
  elseif kind == "button" then
    return emit_standard(device, capabilities.button.ID, function()
      return capabilities.button.button.pushed({ state_change = true })
    end)
  elseif kind == "action" then
    return emit_custom(device, C.ACTION, "lastAction", item.value,
      item.state_change and { state_change = true } or nil, false)
  elseif kind == "orientation" then
    return emit_custom(device, C.ORIENTATION, "orientation", item.value, nil, true)
  elseif kind == "posture" then
    return emit_custom(device, C.POSTURE, "posture", item.value, nil, true)
  elseif kind == "initialTiltAngle" or kind == "stationaryTiltAngle"
      or kind == "tiltAngleDeviation" or kind == "peakTiltAngle"
      or kind == "vibrationDuration" or kind == "movementDuration" then
    return emit_custom(device, C.ADVANCED, kind, item.value, nil, true)
  end
  return false
end

function M.emit_observations(device, observations)
  local emitted = 0
  for _, item in ipairs(observations or {}) do
    if emit_observation(device, item) then emitted = emitted + 1 end
  end
  return emitted
end

-- Instruction, not an observed calibration state or a command. No radio
-- operation can be initiated by displaying this read-only guidance.
function M.initialize(device)
  if supports(device, capabilities.button.ID) then
    emit_standard(device, capabilities.button.ID, function()
      return capabilities.button.supportedButtonValues(
        { "pushed" }, QUIET)
    end)
    emit_standard(device, capabilities.button.ID, function()
      return capabilities.button.numberOfButtons(1, QUIET)
    end)
  end
  emit_custom(device, C.CONFIGURATION, "calibrationGuidance",
    "Physical button only: keep the sensor still at the intended reference posture (door/window fully closed in door/window mode, or a stable vertical/horizontal reference in object mode). Press the top button three times. Check the LED and actual sensor reports. Remote calibration is unavailable.", QUIET, true)
end

local function mode_name(value)
  if value == 3 then return "doorWindow" end
  if value == 5 then return "object" end
  return "unknown"
end

function M.publish_mode(device, engine_state, force_operating_mode)
  local state = engine.snapshot(engine_state).mode
  local evidence = state.source or "unknown"
  if state.conflict then
    evidence = "conflict"
  elseif state.transition then
    -- A settled hardware mode request still requires explicit recommissioning.
    evidence = "transition"
  elseif evidence == "user-declared" then
    evidence = "userDeclared"
  elseif evidence == "inferred-live-report" then
    evidence = "inferredLiveReport"
  elseif state.observed ~= nil and evidence == "unknown" then
    evidence = "directObservation"
  else
    evidence = "unknown"
  end
  emit_custom(device, C.CONFIGURATION, "operatingMode",
    mode_name(state.mode),
    force_operating_mode and { state_change = true } or nil,
    force_operating_mode ~= true)
  emit_custom(device, C.CONFIGURATION, "observedMode",
    mode_name(state.observed), QUIET, true)
  emit_custom(device, C.CONFIGURATION, "modeEvidence", evidence, QUIET, true)
  emit_custom(device, C.CONFIGURATION, "modeConflict",
    state.conflict == true, QUIET, true)
end

function M.republish_operating_mode(device, engine_state)
  local state = engine.snapshot(engine_state).mode
  return emit_custom(device, C.CONFIGURATION, "operatingMode",
    mode_name(state.mode), nil, false)
end

local function configuration_summary(engine_state, preference_issues, reporting_state)
  local snapshot = engine.snapshot(engine_state)
  local rows = {}
  for _, name in ipairs(settings.order) do
    local status, reason = engine.status(engine_state, name)
    if status ~= "unmanaged" then
      local entry = snapshot.config.entries[name]
      local detail = status == "failed" and entry and entry.last_error or reason
      local row = name .. ": " .. status
      if detail and detail ~= "" then row = row .. " (" .. tostring(detail) .. ")" end
      rows[#rows + 1] = row
    end
  end
  local outstanding = engine.outstanding(engine_state)
  if outstanding then
    local represented = false
    for _, name in ipairs(settings.order) do
      if name == outstanding.name then
        local status = engine.status(engine_state, name)
        represented = status == "outstanding"
        break
      end
    end
    if not represented then
      rows[#rows + 1] = string.format(
        "In-flight write: %s (attempt %s)", outstanding.name, outstanding.attempt)
    end
  end
  -- Mode-dependent events stay suppressed until explicit recommissioning.
  local mode_state = snapshot.mode or {}
  if mode_state.conflict then
    rows[#rows + 1] = "Mode conflict: use Confirm operating mode to resume mode-dependent events"
  elseif mode_state.transition and mode_state.transition.resolved then
    rows[#rows + 1] = "Mode change settled: recalibrate, then use Confirm operating mode to resume mode-dependent events"
  end
  for _, issue in ipairs(preference_issues or {}) do
    rows[#rows + 1] = "Preference rejected: " .. tostring(issue.name)
      .. " (" .. tostring(issue.reason) .. ")"
  end
  for _, target in ipairs({ "contact", "action" }) do
    local result = reporting_state and (reporting_state.target == target
        and reporting_state or reporting_state.results and reporting_state.results[target])
    if result and result.status and result.status ~= "not_started" then
      local row = "H34 " .. target .. ": " .. result.status
      if type(result.response_status) == "number" then
        row = row .. string.format(" (Configure Reporting ZCL status 0x%02X)", result.response_status)
      elseif result.last_error then
        row = row .. " (" .. tostring(result.last_error) .. ")"
      end
      if type(result.bind_status) == "number" then
        row = row .. string.format("; Bind ZDO status 0x%02X", result.bind_status)
      end
      rows[#rows + 1] = row
    end
  end
  if #rows == 0 then rows[1] = "No settings requested" end
  local value = table.concat(rows, "; ")
  if #value > 512 then value = value:sub(1, 509) .. "..." end
  return value
end

function M.publish_configuration(device, engine_state, preference_issues, reporting_state)
  return emit_custom(device, C.CONFIGURATION, "configurationStatus",
    configuration_summary(engine_state, preference_issues, reporting_state), QUIET, true)
end

local function timestamp(value)
  if type(value) ~= "number" or value ~= value or value < 0
      or value == math.huge then return nil end
  return os.date("!%Y-%m-%dT%H:%M:%SZ", math.floor(value))
end

local cluster_names = {
  [0x0000] = "Basic",
  [0x0006] = "On/Off",
  [0x000C] = "Analog Input",
  [0x0101] = "Door Lock",
  [0xFCC0] = "Lumi"
}
local command_names = {
  [0x01] = "Read Attributes Response",
  [0x04] = "Write Attributes Response",
  [0x0A] = "Report Attributes",
  [0x0B] = "Default Response"
}

function M.publish_diagnostics(device, state)
  local reset_status = reset_experiment.describe(state.reset_experiment,
    state.reset_request_count, state.last_reset_request_at, state.previous_reset_request_at)
  if reset_status then
    emit_custom(device, C.DIAGNOSTICS, "resetExperimentStatus", reset_status, VISIBLE, true)
  end
  local acceleration_status = acceleration.describe(state.acceleration)
  if acceleration_status then
    emit_custom(device, C.DIAGNOSTICS, "accelerationStatus", acceleration_status, QUIET, true)
  end
  local read_status = mode_read.describe(state.mode_read)
  if read_status then emit_custom(device, C.DIAGNOSTICS, "lastModeReadStatus", read_status, VISIBLE, true) end
  local write = state.last_write
  if write then
    local status = string.format("%s attempt %s: %s; matching responses=%s; unmatched same-signature responses=%s",
      tostring(write.name), tostring(write.attempt), tostring(write.status or write.result or "unknown"),
      tostring(write.matching_response_count or 0),
      tostring(write.unmatched_same_signature_count or 0))
    emit_custom(device, C.DIAGNOSTICS, "lastWriteStatus", status, VISIBLE, true)
  end

  local response = state.last_response
  if response then
    local zcl_status = type(response.zcl_status) == "number"
      and math.tointeger(response.zcl_status) ~= nil
      and string.format("0x%02X", response.zcl_status)
      or tostring(response.zcl_status or "unknown")
    local status = string.format("matched=%s; result=%s; ZCL status=%s; response sequence=%s; request sequence hint=%s; sequence hint match=%s",
      tostring(response.matched == true), tostring(response.result or "unknown"),
      zcl_status,
      tostring(response.response_sequence or "unknown"),
      tostring(response.request_sequence_hint or "unknown"),
      tostring(response.sequence_hint_match))
    emit_custom(device, C.DIAGNOSTICS, "lastWriteResponse", status, QUIET, true)
  end

  local reporting_response = state.last_reporting_response
  local bind_response = state.last_bind_response
  local rendered
  local join = state.join_reporting
  if join then
    local parts = {}
    for _, target in ipairs({ "contact", "action" }) do
      local target_state = join[target]
      if target_state then
        for _, operation in ipairs({ "bind", "configure" }) do
          local item = target_state[operation]
          if item then
            local value = tostring(item.status or "unknown")
            if type(item.response_status) == "number" then
              value = value .. string.format("/0x%02X", item.response_status)
            end
            parts[#parts + 1] = target .. " " .. operation .. "=" .. value
          end
        end
      end
    end
    if #parts > 0 then rendered = "Pairing setup: " .. table.concat(parts, "; ") end
  end
  if reporting_response then
    local status = type(reporting_response.status) == "number"
        and math.tointeger(reporting_response.status) ~= nil
        and string.format("0x%02X", reporting_response.status)
        or tostring(reporting_response.status or "unknown")
    local latest = string.format(
      "matched=%s; result=%s; ZCL status=%s; cluster=0x%04X; attribute=%s; sequence=%s",
      tostring(reporting_response.matched == true),
      tostring(reporting_response.result or "unknown"),
      status,
      reporting_response.cluster or 0,
      reporting_response.attribute and string.format("0x%04X", reporting_response.attribute) or "unknown",
      tostring(reporting_response.sequence or "unknown"))
    rendered = rendered and (rendered .. "; " .. latest) or latest
  end
  if bind_response then
    local bind = string.format("last Bind response: status=0x%02X; sequence=%s; matched=%s",
      bind_response.status, tostring(bind_response.sequence or "unknown"),
      tostring(bind_response.matched == true))
    rendered = rendered and (rendered .. "; " .. bind) or bind
  end
  if rendered then
    emit_custom(device, C.DIAGNOSTICS, "lastReportingResponse", rendered, VISIBLE, true)
  end

  -- Last report is the newest of: a report, the sensor's Time request, or an
  -- unhandled message. On equal or unknown times the earlier entry wins.
  local latest
  local record = state.last_record
  if record and record.command == constants.COMMAND.REPORT_ATTRIBUTES then
    local cluster = cluster_names[record.cluster] or "Unknown cluster"
    local command = command_names[record.command] or "ZCL message"
    local classification = record.classification or "unclassified"
    latest = { at = record.at, options = QUIET,
      text = cluster .. " / " .. command .. " / " .. classification }
  end
  local time_read = state.last_time_read
  if time_read then
    local ids = {}
    for _, id in ipairs(time_read.attributes or {}) do
      ids[#ids + 1] = string.format("0x%04X", id)
    end
    local candidate = { at = time_read.at, options = VISIBLE,
      text = string.format("Time request from sensor: %s (attributes %s; count %d)",
        tostring(time_read.result or "unknown"),
        #ids > 0 and table.concat(ids, ", ") or "none", time_read.count or 0) }
    if not latest or (type(candidate.at) == "number" and type(latest.at) == "number"
        and candidate.at > latest.at) then
      latest = candidate
    end
  end
  local unhandled = state.last_unhandled_message
  if unhandled then
    local candidate = { at = unhandled.at, options = VISIBLE,
      text = string.format("Unhandled Zigbee message: cluster 0x%04X / command 0x%02X (count %d)",
        unhandled.cluster or 0, unhandled.command or 0, unhandled.count or 0) }
    if not latest or (type(candidate.at) == "number" and type(latest.at) == "number"
        and candidate.at > latest.at) then
      latest = candidate
    end
  end
  if latest then
    emit_custom(device, C.DIAGNOSTICS, "lastReport", latest.text, latest.options, true)
    emit_custom(device, C.DIAGNOSTICS, "lastReportAt",
      timestamp(latest.at) or "time unavailable", QUIET, true)
  end

  if state.last_application_report_at then
    emit_custom(device, C.DIAGNOSTICS, "lastApplicationReportAt",
      timestamp(state.last_application_report_at), QUIET, true)
  end
  if state.last_application_event then
    local item = state.last_application_event
    emit_custom(device, C.DIAGNOSTICS, "lastSensorEvent",
      tostring(item.kind) .. ": " .. tostring(item.value), QUIET, true)
    emit_custom(device, C.DIAGNOSTICS, "lastSensorEventAt",
      timestamp(item.at) or "time unavailable", QUIET, true)
  end
  if state.last_telemetry then
    emit_custom(device, C.DIAGNOSTICS, "telemetryStatus",
      state.last_telemetry.status or "invalid", QUIET, true)
  end
  if state.last_telemetry_report_at then
    emit_custom(device, C.DIAGNOSTICS, "lastTelemetryReportAt",
      timestamp(state.last_telemetry_report_at), QUIET, true)
  end

  local firmware = state.firmware or {}
  local firmware_attributes = {
    { "application_version", "applicationVersion" },
    { "stack_version", "stackVersion" },
    { "hardware_version", "hardwareVersion" },
    { "manufacturer_name", "manufacturerName" },
    { "model_identifier", "modelIdentifier" },
    { "date_code", "dateCode" },
    { "software_build_id", "softwareBuildId" }
  }
  for _, pair in ipairs(firmware_attributes) do
    local value = firmware[pair[1]]
    if value ~= nil then
      emit_custom(device, C.DIAGNOSTICS, pair[2], value, QUIET, true)
    end
  end
end

return M
