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
local diagnostics = require "aqara_p100.diagnostics"

local M = {}
local C = constants.CAPABILITY
local QUIET = { visibility = { displayed = false } }
local VISIBLE = { visibility = { displayed = true } }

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

-- Standard capability, sent by the driver from the Basic build it has read.
-- The SDK exempts it from the supported-capability match, so it stays out of
-- the driver template and of the profile-currency requirement.
local FIRMWARE_UPDATE = "firmwareUpdate"

local PUBLISHED_ATTRIBUTES = {
  [FIRMWARE_UPDATE] = { "currentVersion" },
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
  local ok, err = pcall(function() return device:emit_event(make_event()) end)
  if not ok or err == false then
    log.warn("Aqara P100 standard capability event failed: " .. tostring(err))
    return false
  end
  return true
end

local function emit_custom(device, id, attribute, value, options, only_if_changed)
  if not supports(device, id) then return false end
  local field = "aqara_p100_published_" .. id:gsub("[^%w]", "_")
      .. "_" .. attribute
  if only_if_changed and not (options and options.state_change)
      and device:get_field(field) == value then return true end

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
    return device:emit_event(event)
  end)
  if not ok or err == false then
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
  local emitted, submitted = 0, {}
  for _, item in ipairs(observations or {}) do
    if emit_observation(device, item) then
      emitted = emitted + 1
      submitted[item.kind] = true
    end
  end
  return emitted, submitted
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

local function short_status(status)
  local names = {
    acknowledged = "ACK", awaiting_response = "Sent?", sent = "Sent",
    timeout = "Timeout", response_timeout = "Timeout", read_error = "ZCL error",
    observed = "Observed", failed = "Failed", default_response = "ZCL reply",
    send_uncertain = "Uncertain", ["local send uncertain"] = "Uncertain",
    ["clock rollback"] = "Clock err", interrupted = "Interrupted",
    reserved = "Reserved", queued = "Queued"
  }
  return names[status] or tostring(status or "unknown")
end

local function stamp(value)
  return timestamp(value) or "time unknown"
end

local function tile_time(value)
  local iso = timestamp(value)
  if not iso then return "time unknown" end
  return iso:sub(12,19) .. "Z " .. iso:sub(1,10)
end

local function hex(v, width)
  if type(v) ~= "number" or math.tointeger(v) == nil or v < 0 then return "?" end
  return string.format("%0" .. tostring(width) .. "X", v)
end

local function manufacturer(v)
  return v == false and "--" or hex(v, 4)
end

local function direction(v)
  return v == "client_to_server" and "C>S" or v == "server_to_client" and "S>C" or "?"
end

-- Compact first token survives app tile truncation. Full detail is the same
-- capability event, so no artificial double update or schema registration.
-- A visible snapshot is explicitly historical and only published on enabling
-- verbose diagnostics; ordinary init/migration replays are quiet.
function M.publish_diagnostics(device, state, source, observed_build)
  local verbose = device.preferences and device.preferences.verboseDiagnostics == true
  local function diagnostic(attribute, value, live, max, detail)
    if not value then return end
    local snapshot = source == "snapshot"
    local suffix = snapshot and " | saved snapshot (not new traffic)" or ""
    if detail then suffix = "; " .. detail .. suffix end
    if max and #value + #suffix > max then value = value:sub(1, max-#suffix-3) .. "..." end
    value = value .. suffix
    emit_custom(device, C.DIAGNOSTICS, attribute, value,
      verbose and (live or snapshot) and VISIBLE or QUIET, true)
  end
  local reset_status = reset_experiment.describe(state.reset_experiment,
    state.reset_request_count, state.last_reset_request_at, state.previous_reset_request_at)
  if reset_status then
    diagnostic("resetExperimentStatus", tostring(state.reset_request_count or 0) .. " req | " .. reset_status,
      source == "reset", 512)
  end
  local acceleration_status = acceleration.describe(state.acceleration)
  if acceleration_status then
    emit_custom(device, C.DIAGNOSTICS, "accelerationStatus", acceleration_status, QUIET, true)
  end
  local read_status = mode_read.describe(state.mode_read)
  if read_status then
    local read = state.mode_read
    diagnostic("lastModeReadStatus", short_status(read.status) .. " | " .. read_status
      .. " | " .. stamp(read.response_at or read.phase_at), source == "probe", 256)
  end
  local write = state.last_write
  if write then
    local status = string.format("%s | %s #%s; matching=%s; unmatched=%s; %s",
      short_status(write.status or write.result), tostring(write.name), tostring(write.attempt),
      tostring(write.matching_response_count or 0), tostring(write.unmatched_same_signature_count or 0),
      stamp(write.response_at or write.timeout_at or write.at))
    diagnostic("lastWriteStatus", status, source == "setting" or source == "report" or source == "time", 512)
  end
  local response = state.last_response
  if response then
    local status = string.format("ZCL %s | matched=%s; result=%s; seq=%s; hint=%s; hint match=%s; %s",
      hex(response.zcl_status,2), tostring(response.matched == true),
      tostring(response.result or "unknown"), tostring(response.response_sequence or "?"),
      tostring(response.request_sequence_hint or "?"), tostring(response.sequence_hint_match), stamp(response.at))
    diagnostic("lastWriteResponse", status, source == "setting", 512)
  end

  local reporting_response = state.last_reporting_response
  local bind_response = state.last_bind_response
  local rendered
  local policy = state.last_commissioning_policy
  local join = state.join_reporting
  if join then
    local parts, acknowledged = {}, 0
    for _, target in ipairs({ "contact", "action" }) do
      local target_state = join[target]
      for _, operation in ipairs({ "bind", "configure" }) do
        local item = target_state and target_state[operation]
        if item then
          local value = tostring(item.status or "unknown")
          if type(item.response_status) == "number" then
            value = value .. "/0x" .. hex(item.response_status,2)
            if item.response_status == 0 and item.status == "acknowledged" then
              acknowledged = acknowledged + 1
            end
          end
          parts[#parts+1] = target:sub(1,1):upper() .. "-" .. (operation == "bind" and "B" or "R")
            .. "=" .. value .. "@" .. stamp(item.at)
        end
      end
    end
    if #parts > 0 then
      rendered = tostring(acknowledged) .. "/4 OK | "
        .. (policy and policy.policy == "native" and "prior AD-05; " or "AD-05; ")
        .. table.concat(parts, "; ")
    end
  end
  if policy and policy.policy == "native" then
    rendered = "Native | no AD-05 on " .. stamp(policy.at)
      .. (rendered and "; " .. rendered or "")
  elseif policy and not rendered then
    rendered = "0/4 OK | AD-05 requested " .. stamp(policy.at) .. "; no operation recorded"
  end
  if reporting_response then
    local latest = string.format("Report ZCL %s matched=%s %s C%s A%s M%s seq=%s @%s",
      hex(reporting_response.status,2), tostring(reporting_response.matched == true),
      tostring(reporting_response.result or "?"), hex(reporting_response.cluster,4),
      hex(reporting_response.attribute,4), manufacturer(reporting_response.manufacturer),
      tostring(reporting_response.sequence or "?"), stamp(reporting_response.at))
    rendered = rendered and (rendered .. "; " .. latest) or latest
  end
  if bind_response then
    local bind = string.format("Bind ZDO %s seq=%s matched=%s @%s",
      hex(bind_response.status,2), tostring(bind_response.sequence or "?"),
      tostring(bind_response.matched == true), stamp(bind_response.at))
    rendered = rendered and (rendered .. "; " .. bind) or bind
  end
  -- Reserve room for the entire identity observation and snapshot label.
  -- Long AD-05 details may be shortened before this suffix.
  local identity = diagnostics.describe_identity_read(state, stamp)
  if not rendered then rendered, identity = identity, nil end
  if rendered then
    diagnostic("lastReportingResponse", rendered,
      source == "pairing" or source == "reporting" or source == "identity", 512, identity)
  end

  -- Choose the most recent *actual* decoded record/request/fallback. Include
  -- timestamps and count so repeated reports are distinguishable in History.
  local latest, kind = state.last_record, "record"
  local function consider(candidate, candidate_kind)
    if candidate and (not latest or (type(candidate.at) == "number"
      and (type(latest.at) ~= "number" or candidate.at >= latest.at))) then
      latest, kind = candidate, candidate_kind
    end
  end
  consider(state.last_unhandled_message, "unhandled")
  consider(state.last_time_request, "time")
  if latest then
    local value
    if kind == "time" then
      value = string.format("000A/00 | EP%s seq=%s attrs=%s #%s %s; %s%s",
        tostring(latest.endpoint or "?"), tostring(latest.sequence or "?"),
        tostring(latest.attributes or ""), tostring(latest.count or 0),
        tostring(latest.outcome or "?"), stamp(latest.at),
        latest.wake_result and ("; wake=" .. latest.wake_result) or "")
    else
      local mfg = latest.manufacturer
      if kind == "unhandled" then
        mfg = latest.manufacturer_code
        if latest.manufacturer_flag_known and latest.manufacturer_flag == false then mfg = false end
      end
      value = string.format("%s/%s | EP%s %s M%s #%s %s",
        hex(latest.cluster,4), hex(latest.command,2), tostring(latest.endpoint or "?"),
        direction(latest.direction), manufacturer(mfg), tostring(latest.count or "?"), kind == "unhandled" and "unhandled" or
          ("A" .. hex(latest.attribute,4) .. " T" .. hex(latest.data_type,2)
          .. " " .. tostring(latest.classification or "?") .. (latest.reason and (" (" .. latest.reason .. ")") or "")))
        .. " | " .. stamp(latest.at)
    end
    diagnostic("lastReport", value, (kind == "time" and source == "time")
      or (kind == "unhandled" and source == "unhandled")
      or (kind == "record" and (source == "report" or source == "probe" or source == "reset"
        or source == "identity")), 512)
    emit_custom(device, C.DIAGNOSTICS, "lastReportAt", tile_time(latest.at), QUIET, true)
  end

  if state.last_application_report_at then
    emit_custom(device, C.DIAGNOSTICS, "lastApplicationReportAt",
      tile_time(state.last_application_report_at), QUIET, true)
  end
  local item = state.last_projection or state.last_application_event
  if item then
    local value = tostring(item.value) .. " | " .. tostring(item.kind) .. " "
      .. (item.outcome or "classified; prior emission unknown") .. " @" .. stamp(item.at)
    if item.outcome ~= "submitted" and state.last_emitted_event then
      local prior = state.last_emitted_event
      value = value .. "; last submitted " .. tostring(prior.kind) .. ":" .. tostring(prior.value)
        .. " @" .. stamp(prior.at)
    end
    diagnostic("lastSensorEvent", value, source == "report", 512)
    emit_custom(device, C.DIAGNOSTICS, "lastSensorEventAt", tile_time(item.at), QUIET, true)
  end
  if state.last_telemetry then
    emit_custom(device, C.DIAGNOSTICS, "telemetryStatus",
      state.last_telemetry.status or "invalid", QUIET, true)
  end
  if state.last_telemetry_report_at then
    -- The valid-application-report time above also advances on check-ins, so
    -- only this line shows open/close and actions staying silent.
    local silence = diagnostics.describe_silence(state)
    local live = verbose and silence and source == "report" and state.last_message
      and state.last_message.at == state.last_telemetry_report_at
    emit_custom(device, C.DIAGNOSTICS, "lastTelemetryReportAt",
      tile_time(state.last_telemetry_report_at) .. (silence and (" | " .. silence) or ""),
      live and VISIBLE or QUIET, true)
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
      -- Only a validated build in this frame gets a live entry. Repeated
      -- versions are useful evidence after another join. Keep replays quiet.
      local live = verbose and pair[2] == "softwareBuildId" and observed_build == value
      emit_custom(device, C.DIAGNOSTICS, pair[2], value,
        live and { visibility = { displayed = true }, state_change = true } or QUIET, true)
    end
  end
  -- Version on the device's Information page; also fills in from a saved build
  -- after a driver update, without a new pairing.
  if firmware.software_build_id ~= nil then
    emit_custom(device, FIRMWARE_UPDATE, "currentVersion", firmware.software_build_id, nil, true)
  end
end

return M
