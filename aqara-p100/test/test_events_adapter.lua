package.path = "src/?.lua;src/?/init.lua;" .. package.path

package.preload["log"] = function()
  return { warn = function() end, info = function() end }
end

local function event(id, attribute, value, options)
  return { capability = id, attribute = attribute, value = value, options = options }
end
local function callable(id, attribute)
  return setmetatable({}, {
    __call = function(_, value, options)
      return event(id, attribute, value, options)
    end
  })
end

local capabilities = {
  battery = { ID = "battery", battery = callable("battery", "battery") },
  voltageMeasurement = { ID = "voltageMeasurement", voltage = callable("voltageMeasurement", "voltage") },
  contactSensor = {
    ID = "contactSensor",
    contact = {
      open = callable("contactSensor", "contact.open"),
      closed = callable("contactSensor", "contact.closed")
    }
  },
  accelerationSensor = {
    ID = "accelerationSensor",
    acceleration = {
      active = callable("accelerationSensor", "acceleration.active"),
      inactive = callable("accelerationSensor", "acceleration.inactive")
    }
  },
  button = {
    ID = "button",
    button = {
      pushed = setmetatable({}, {
        __call = function(_, options)
          return event("button", "button.pushed", "pushed", options)
        end
      })
    },
    supportedButtonValues = callable("button", "supportedButtonValues"),
    numberOfButtons = callable("button", "numberOfButtons")
  }
}
local custom = {}
local constants = require "aqara_p100.constants"
local function custom_capability(id, attributes)
  local result = {}
  for _, attribute in ipairs(attributes) do
    result[attribute] = callable(id, attribute)
  end
  return result
end
custom[constants.CAPABILITY.ACTION] = custom_capability(
  constants.CAPABILITY.ACTION, { "lastAction" })
custom[constants.CAPABILITY.ORIENTATION] = custom_capability(
  constants.CAPABILITY.ORIENTATION, { "orientation" })
custom[constants.CAPABILITY.POSTURE] = custom_capability(
  constants.CAPABILITY.POSTURE, { "posture" })
custom[constants.CAPABILITY.ADVANCED] = custom_capability(
  constants.CAPABILITY.ADVANCED, {
    "initialTiltAngle", "stationaryTiltAngle", "tiltAngleDeviation",
    "peakTiltAngle", "vibrationDuration", "movementDuration"
  })
custom[constants.CAPABILITY.CONFIGURATION] = custom_capability(
  constants.CAPABILITY.CONFIGURATION, {
    "operatingMode", "observedMode", "modeEvidence", "modeConflict",
    "configurationStatus", "calibrationGuidance"
  })
custom[constants.CAPABILITY.DIAGNOSTICS] = custom_capability(
  constants.CAPABILITY.DIAGNOSTICS, {
    "lastWriteStatus", "lastWriteResponse", "lastReportingResponse", "lastModeReadStatus",
    "accelerationStatus", "resetExperimentStatus",
    "lastReport", "lastReportAt", "lastApplicationReportAt",
    "lastSensorEvent", "lastSensorEventAt", "lastTelemetryReportAt",
    "telemetryStatus", "applicationVersion", "stackVersion", "hardwareVersion",
    "manufacturerName", "modelIdentifier", "dateCode", "softwareBuildId"
  })
setmetatable(capabilities, {
  __index = function(_, key) return custom[key] end
})
package.preload["st.capabilities"] = function() return capabilities end

local adapter = require "aqara_p100.event_adapter"
local engine = require "aqara_p100.engine"

local supported = {
  battery = true,
  voltageMeasurement = true,
  contactSensor = true,
  accelerationSensor = true,
  button = true
}
for _, id in ipairs(constants.CUSTOM_CAPABILITIES) do supported[id] = true end
local device = { events = {}, fields = {} }
function device:supports_capability_by_id(id, component)
  return component == "main" and supported[id] == true
end
function device:emit_event(value)
  self.events[#self.events + 1] = value
end
function device:get_field(key) return self.fields[key] end
function device:set_field(key, value) self.fields[key] = value end

adapter.initialize(device)
adapter.emit_observations(device, {
  { kind = "battery", value = 0 },
  { kind = "batteryVoltage", value = 2822 },
  { kind = "contact", value = "closed" },
  { kind = "action", value = "tripleTap", state_change = true },
  { kind = "action", value = "tripleTap", state_change = true },
  { kind = "button", value = "pushed", state_change = true },
  { kind = "orientation", value = "faceUp" },
  { kind = "posture", value = "normal" },
  { kind = "initialTiltAngle", value = 12.5, provisional = true },
  { kind = "vibrationDuration", value = 2 }
})

local function find(id, attribute, value)
  for _, item in ipairs(device.events) do
    if item.capability == id and item.attribute == attribute
        and (value == nil or item.value == value) then return item end
  end
  return nil
end

assert(find("battery", "battery", 0), "0% battery must be emitted")
local voltage = find("voltageMeasurement", "voltage")
assert(voltage and voltage.value.value == 2.822 and voltage.value.unit == "V")
assert(find("contactSensor", "contact.closed"))
local action = find(constants.CAPABILITY.ACTION, "lastAction", "tripleTap")
assert(action and action.options.state_change == true)
local action_count = 0
for _, item in ipairs(device.events) do
  if item.capability == constants.CAPABILITY.ACTION
      and item.attribute == "lastAction" and item.value == "tripleTap"
      and item.options and item.options.state_change == true then
    action_count = action_count + 1
  end
end
assert(action_count == 2, "repeated action values must both be state changes")
local button = find("button", "button.pushed")
assert(button and button.options.state_change == true)
assert(find("button", "numberOfButtons", 1))
assert(find("button", "supportedButtonValues"))
assert(find(constants.CAPABILITY.ORIENTATION, "orientation", "faceUp"))
assert(find(constants.CAPABILITY.POSTURE, "posture", "normal"))
assert(find(constants.CAPABILITY.ADVANCED, "initialTiltAngle", 12.5))
assert(find(constants.CAPABILITY.ADVANCED, "vibrationDuration", 2))

local runtime = engine.new()
adapter.publish_mode(device, runtime)
assert(find(constants.CAPABILITY.CONFIGURATION, "operatingMode", "unknown"))
assert(find(constants.CAPABILITY.CONFIGURATION, "observedMode", "unknown"))
assert(find(constants.CAPABILITY.CONFIGURATION, "modeEvidence", "unknown"))
assert(find(constants.CAPABILITY.CONFIGURATION, "modeConflict", false))
adapter.publish_configuration(device, runtime)
local configuration_status = find(constants.CAPABILITY.CONFIGURATION, "configurationStatus")
assert(configuration_status and configuration_status.value == "No settings requested")
assert(configuration_status.options.visibility.displayed == false)

local before_rejection = #device.events
adapter.publish_configuration(device, runtime, {
  { name = "reportInterval", reason = "expected 0 (preserve) or an integer from 5 through 300" }
})
assert(#device.events == before_rejection + 1)
local rejected_preference = device.events[#device.events]
assert(rejected_preference.attribute == "configurationStatus")
assert(rejected_preference.value:find("Preference rejected: reportInterval", 1, true))
assert(rejected_preference.value:find("integer from 5 through 300", 1, true))

local before_combined = #device.events
adapter.publish_configuration(device, runtime, {
  { name = "reportInterval", reason = "invalid interval" }
}, { target = "contact", status = "queued",
  results = { action = { status = "acknowledged", response_status = 0, bind_status = 0x84 } } })
assert(#device.events == before_combined + 1)
local combined_status = device.events[#device.events].value
assert(combined_status:find("Preference rejected: reportInterval", 1, true))
assert(combined_status:find("H34 contact: queued", 1, true))
assert(combined_status:find("H34 action: acknowledged", 1, true))
assert(combined_status:find("Bind ZDO status 0x84", 1, true))

local in_flight = engine.new()
assert(engine.request(in_flight, "sensitivity", 5))
assert(engine.wake(in_flight, 0))
local sent = assert(engine.reserve(in_flight, assert(engine.next(in_flight, 0)), 1, 0))
assert(sent.name == "sensitivity")
assert(engine.request(in_flight, "sensitivity", "preserve"))
assert(engine.status(in_flight, "sensitivity") == "unmanaged")
local before_in_flight = #device.events
adapter.publish_configuration(device, in_flight)
assert(#device.events == before_in_flight + 1)
local in_flight_status = device.events[#device.events]
assert(in_flight_status.attribute == "configurationStatus")
assert(in_flight_status.value:find("In%-flight write: sensitivity %(attempt 1%)"),
  "Preserve must not hide an already-reserved write")

for _, attribute in ipairs({ "observedMode", "modeEvidence", "modeConflict", "configurationStatus" }) do
  local item = find(constants.CAPABILITY.CONFIGURATION, attribute)
  assert(item and item.options.visibility.displayed == false,
    attribute .. " must be hidden from device History")
end

local before_force = #device.events
adapter.publish_mode(device, runtime, true)
assert(#device.events == before_force + 1)
local forced_mode = device.events[#device.events]
assert(forced_mode.attribute == "operatingMode")
assert(forced_mode.options.state_change == true)

local before_republish = #device.events
adapter.republish_operating_mode(device, runtime)
assert(#device.events == before_republish + 1)
local restored_mode = device.events[#device.events]
assert(restored_mode.attribute == "operatingMode")
assert(restored_mode.value == "unknown")
assert(restored_mode.options == nil)

adapter.publish_diagnostics(device, {
  mode_read = { status = "observed", observed = 5 },
  last_write = {
    at = 99, name = "sensitivity", attempt = 1, status = "acknowledged",
    matching_response_count = 1, unmatched_same_signature_count = 0
  },
  last_response = {
    matched = true, result = "acknowledged", zcl_status = 0,
    response_sequence = 0xA7, request_sequence_hint = 0x42,
    sequence_hint_match = false
  },
  last_reporting_response = {
    matched = true, result = "acknowledged", status = 0,
    endpoint = 1, cluster = 0x0006, attribute = 0x0000, sequence = 0x55
  },
  last_record = {
    at = 100, cluster = 0x0006, command = 0x0A, classification = "contact"
  },
  last_application_report_at = 100,
  last_application_event = { at = 100, kind = "contact", value = "closed" },
  last_telemetry = { at = 101, status = "complete" },
  last_telemetry_report_at = 101,
  firmware = { application_version = 21, model_identifier = "lumi.vibration.agl002" }
})
assert(find(constants.CAPABILITY.DIAGNOSTICS, "lastModeReadStatus",
  "Mode setting observed: object (not active-mode verification)"))
adapter.publish_diagnostics(device, {
  mode_read = { status = "observed", observed = 5, conflicted_mode = 3,
    conflicted_source = "user-declared" }
})
assert(find(constants.CAPABILITY.DIAGNOSTICS, "lastModeReadStatus",
  "Mode setting observed: object; conflicted with declared door/window at read time; confirm actual mode before mode-dependent writes"))
assert(find(constants.CAPABILITY.DIAGNOSTICS, "lastWriteStatus",
  "sensitivity attempt 1: acknowledged; matching responses=1; unmatched same-signature responses=0"))
assert(find(constants.CAPABILITY.DIAGNOSTICS, "lastWriteResponse",
  "matched=true; result=acknowledged; ZCL status=0x00; response sequence=167; request sequence hint=66; sequence hint match=false"))
assert(find(constants.CAPABILITY.DIAGNOSTICS, "lastReportingResponse",
  "matched=true; result=acknowledged; ZCL status=0x00; cluster=0x0006; attribute=0x0000; sequence=85"))
assert(find(constants.CAPABILITY.DIAGNOSTICS, "lastReport"))
assert(find(constants.CAPABILITY.DIAGNOSTICS, "lastApplicationReportAt"))
assert(find(constants.CAPABILITY.DIAGNOSTICS, "lastSensorEvent", "contact: closed"))
assert(find(constants.CAPABILITY.DIAGNOSTICS, "telemetryStatus", "complete"))
assert(find(constants.CAPABILITY.DIAGNOSTICS, "applicationVersion", 21))
assert(find(constants.CAPABILITY.DIAGNOSTICS, "modelIdentifier", "lumi.vibration.agl002"))
-- Key troubleshooting results appear in History (full text); a Last report
-- for a classified report and all other diagnostics stay hidden.
local HISTORY = { lastWriteStatus = true, lastReportingResponse = true,
  lastModeReadStatus = true, resetExperimentStatus = true }
for _, item in ipairs(device.events) do
  if item.capability == constants.CAPABILITY.DIAGNOSTICS then
    if HISTORY[item.attribute] then
      assert(item.options == nil, item.attribute .. " must be shown in device History")
    else
      assert(item.options and item.options.visibility.displayed == false,
        item.attribute .. " diagnostic events must be hidden from device History")
    end
  end
end

-- Last report: the newest of report, Time request and unhandled message.
-- Time requests and unhandled messages are shown in History.
local function last_report()
  for i = #device.events, 1, -1 do
    local item = device.events[i]
    if item.capability == constants.CAPABILITY.DIAGNOSTICS
        and item.attribute == "lastReport" then return item end
  end
end
adapter.publish_diagnostics(device, {
  last_record = { at = 200, cluster = 0x0006, command = 0x0A, classification = "contact" },
  last_time_read = { at = 201, result = "answered", attributes = { 0x0000, 0x0002, 0x0005 }, count = 2 }
})
local shown = last_report()
assert(shown.value == "Time request from sensor: answered (attributes 0x0000, 0x0002, 0x0005; count 2)",
  tostring(shown.value))
assert(shown.options == nil)
adapter.publish_diagnostics(device, {
  last_record = { at = 210, cluster = 0x0006, command = 0x0A, classification = "contact" },
  last_time_read = { at = 201, result = "answered", attributes = { 0x0000 }, count = 2 },
  last_unhandled_message = { at = 205, cluster = 0x0019, command = 0x01, count = 1 }
})
shown = last_report()
assert(shown.value == "On/Off / Report Attributes / contact")
assert(shown.options.visibility.displayed == false)
adapter.publish_diagnostics(device, {
  last_record = { at = 210, cluster = 0x0006, command = 0x0A, classification = "contact" },
  last_time_read = { at = 201, result = "answered", attributes = { 0x0000 }, count = 2 },
  last_unhandled_message = { at = 215, cluster = 0x0019, command = 0x01, count = 1 }
})
shown = last_report()
assert(shown.value == "Unhandled Zigbee message: cluster 0x0019 / command 0x01 (count 1)")
assert(shown.options == nil)

local before_reset = #device.events
adapter.reset_published_state(device)
adapter.publish_mode(device, runtime)
assert(#device.events > before_reset,
  "initial mode state must be republished after an init/restart cache reset")

-- Mode changes and conflicts must explain why mode-dependent events are quiet.
local function last_value(attribute)
  for i = #device.events, 1, -1 do
    local item = device.events[i]
    if item.capability == constants.CAPABILITY.CONFIGURATION
        and item.attribute == attribute then return item.value end
  end
end
local SETTLED = "Mode change settled: recalibrate, then use Confirm operating mode"
local function reserve_mode_change(state, now)
  assert(engine.request(state, "deviceMode", 5))
  assert(engine.wake(state, now))
  local tx = assert(engine.reserve(state, assert(engine.next(state, now)), nil, now))
  assert(tx.name == "deviceMode")
  adapter.publish_mode(device, state)
  adapter.publish_configuration(device, state)
  assert(last_value("modeEvidence") == "transition")
  assert(not last_value("configurationStatus"):find(SETTLED, 1, true),
    "an outstanding mode write is not yet settled")
  return tx
end
local function mode_response(state, tx, now, status)
  local record = { status = status }
  if status ~= 0 then record.attribute = 0x0116 end
  return engine.response(state, {
    endpoint = 1, cluster = 0xFCC0, manufacturer = 0x115F,
    direction = "server_to_client", command = 0x04,
    records = { record }
  }, now)
end

-- Acknowledgment does not prove active mode and must leave the app guidance visible.
local changed = engine.new()
local mode_tx = reserve_mode_change(changed, 100)
local _, acknowledged = mode_response(changed, mode_tx, 101, 0)
assert(acknowledged == "acknowledged")
adapter.publish_mode(device, changed)
adapter.publish_configuration(device, changed)
assert(last_value("operatingMode") == "unknown")
assert(last_value("modeEvidence") == "transition")
assert(last_value("configurationStatus"):find(SETTLED, 1, true))
assert(engine.declare(changed, 5))
adapter.publish_mode(device, changed)
adapter.publish_configuration(device, changed)
assert(last_value("modeEvidence") == "userDeclared")
assert(not last_value("configurationStatus"):find("Confirm operating mode", 1, true))

-- A terminal ZCL failure has the same recommissioning requirement.
local failed = engine.new()
local failed_tx = reserve_mode_change(failed, 200)
local _, failure = mode_response(failed, failed_tx, 201, 0x84)
assert(failure == "error")
adapter.publish_mode(device, failed)
adapter.publish_configuration(device, failed)
assert(last_value("modeEvidence") == "transition")
assert(last_value("configurationStatus"):find(SETTLED, 1, true))

-- Preserve cancels later intent, but only after the possible send settles.
local cancelled = engine.new()
local cancelled_tx = reserve_mode_change(cancelled, 300)
assert(engine.request(cancelled, "deviceMode", "preserve"))
assert(engine.declare(cancelled, 3) == false)
local _, cancel_settled = mode_response(cancelled, cancelled_tx, 301, 0)
assert(cancel_settled == "acknowledged")
adapter.publish_mode(device, cancelled)
adapter.publish_configuration(device, cancelled)
assert(last_value("modeEvidence") == "transition")
assert(last_value("configurationStatus"):find(SETTLED, 1, true))
assert(engine.declare(cancelled, 3))
adapter.publish_mode(device, cancelled)
adapter.publish_configuration(device, cancelled)
assert(last_value("modeEvidence") == "userDeclared")
assert(not last_value("configurationStatus"):find("Confirm operating mode", 1, true))

-- An inferred-mode conflict also explains the required local confirmation.
local contrary = engine.new()
local function report(cluster, attribute, dtype, value)
  return { endpoint = 1, cluster = cluster, command = 0x0A, attribute = attribute,
    dtype = dtype, value = value, direction = "server_to_client", manufacturer = false }
end
engine.ingest(contrary, report(0x0006, 0x0000, 0x10, true), false)
engine.ingest(contrary, report(0x0101, 0x0055, 0x21, 2), false)
adapter.publish_mode(device, contrary)
adapter.publish_configuration(device, contrary)
assert(last_value("modeEvidence") == "conflict")
assert(last_value("configurationStatus"):find(
  "Mode conflict: use Confirm operating mode", 1, true))

-- Native state projection rejects invalid values and unsupported profiles.
local n = #device.events
assert(adapter.emit_observations(device, {{kind="acceleration",value="active"}}) == 1)
assert(adapter.emit_observations(device, {{kind="acceleration",value="inactive"}}) == 1)
assert(find("accelerationSensor","acceleration.active"))
assert(find("accelerationSensor","acceleration.inactive"))
assert(adapter.emit_observations(device, {{kind="acceleration",value="unknown"}}) == 0)
supported.accelerationSensor = false
assert(adapter.emit_observations(device, {{kind="acceleration",value="active"}}) == 0)
assert(#device.events == n + 2)
adapter.publish_diagnostics(device, {acceleration={enabled=true,eligible=true,
  phase="active",active_since="2026-12-13T12:00:00Z"}})
assert(find(constants.CAPABILITY.DIAGNOSTICS,"accelerationStatus",
  "Experimental: active since 2026-12-13T12:00:00Z; awaiting genuine static-true report"))
adapter.publish_diagnostics(device, {acceleration={enabled=false,last_value="active"}})
assert(find(constants.CAPABILITY.DIAGNOSTICS,"accelerationStatus",
  "Disabled; last native value active may be stale"))

adapter.publish_diagnostics(device, {reset_request_count=1,last_reset_request_at=0})
assert(find(constants.CAPABILITY.DIAGNOSTICS,"resetExperimentStatus",
  "Matching requests: 1; last 1970-01-01T00:00:00Z; passive observation only"))
adapter.publish_diagnostics(device, {reset_request_count=2,reset_experiment={
  status="acknowledged",response_status=0}})
assert(find(constants.CAPABILITY.DIAGNOSTICS,"resetExperimentStatus",
  "Matching requests: 2; acknowledged (ZCL 0x00)"))

adapter.publish_diagnostics(device, {reset_request_count=2,last_reset_request_at=60,
  previous_reset_request_at=0,reset_experiment={status="awaiting_response",default_success_count=1}})
assert(find(constants.CAPABILITY.DIAGNOSTICS,"resetExperimentStatus",
  "Matching requests: 2; last 1970-01-01T00:01:00Z; previous 1970-01-01T00:00:00Z; observed interval 60.0 s; awaiting_response; Default Response success (not acknowledgment): 1"))

-- Pairing commissioning results and unhandled traffic reuse existing
-- Diagnostics attributes; no account-level capability schema changes.
adapter.publish_diagnostics(device, {
  join_reporting = {
    contact = {
      bind = { status = "acknowledged", response_status = 0 },
      configure = { status = "sent" }
    },
    action = {
      bind = { status = "send_uncertain" },
      configure = { status = "failed", response_status = 0x86 }
    }
  },
  last_unhandled_message = {
    at = 200, cluster = 0x0019, command = 0x01, count = 2
  }
})
assert(find(constants.CAPABILITY.DIAGNOSTICS, "lastReportingResponse",
  "Pairing setup: contact bind=acknowledged/0x00; contact configure=sent; action bind=send_uncertain; action configure=failed/0x86"))
assert(find(constants.CAPABILITY.DIAGNOSTICS, "lastReport",
  "Unhandled Zigbee message: cluster 0x0019 / command 0x01 (count 2)"))
assert(find(constants.CAPABILITY.DIAGNOSTICS, "lastReportAt"))

local guidance = assert(find(constants.CAPABILITY.CONFIGURATION, "calibrationGuidance"))
assert(guidance.value:find("Physical button only",1,true))
assert(guidance.value:find("door/window fully closed in door/window mode",1,true))
assert(guidance.value:find("a stable vertical/horizontal reference in object mode",1,true))
assert(guidance.value:find("Remote calibration is unavailable.",1,true))
assert(guidance.options.visibility.displayed == false)
local function guidance_count()
  local n=0
  for _,ev in ipairs(device.events) do
    if ev.capability==constants.CAPABILITY.CONFIGURATION and ev.attribute=="calibrationGuidance" then n=n+1 end
  end
  return n
end
local before=guidance_count()
adapter.initialize(device)
assert(guidance_count()==before or guidance_count()==before+1)
local once=guidance_count()
adapter.initialize(device)
assert(guidance_count()==once)
adapter.reset_published_state(device)
adapter.initialize(device)
assert(guidance_count()==once+1)

print("Aqara P100 capability projection tests passed")
