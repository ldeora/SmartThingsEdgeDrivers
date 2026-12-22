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
  "Observed | Mode setting observed: object (not active-mode verification) | time unknown"))
adapter.publish_diagnostics(device, {
  mode_read = { status = "observed", observed = 5, conflicted_mode = 3,
    conflicted_source = "user-declared" }
})
assert(find(constants.CAPABILITY.DIAGNOSTICS, "lastModeReadStatus",
  "Observed | Mode setting observed: object; conflicted with declared door/window at read time; confirm actual mode before mode-dependent writes | time unknown"))
assert(find(constants.CAPABILITY.DIAGNOSTICS, "lastWriteStatus",
  "ACK | sensitivity #1; matching=1; unmatched=0; 1970-01-01T00:01:39Z"))
assert(find(constants.CAPABILITY.DIAGNOSTICS, "lastWriteResponse",
  "ZCL 00 | matched=true; result=acknowledged; seq=167; hint=66; hint match=false; time unknown"))
assert(find(constants.CAPABILITY.DIAGNOSTICS, "lastReportingResponse",
  "Report ZCL 00 matched=true acknowledged C0006 A0000 M? seq=85 @time unknown"))
assert(find(constants.CAPABILITY.DIAGNOSTICS, "lastReport"))
assert(find(constants.CAPABILITY.DIAGNOSTICS, "lastApplicationReportAt"))
assert(find(constants.CAPABILITY.DIAGNOSTICS, "lastSensorEvent", "closed | contact classified; prior emission unknown @1970-01-01T00:01:40Z"))
assert(find(constants.CAPABILITY.DIAGNOSTICS, "telemetryStatus", "complete"))
assert(find(constants.CAPABILITY.DIAGNOSTICS, "applicationVersion", 21))
assert(find(constants.CAPABILITY.DIAGNOSTICS, "modelIdentifier", "lumi.vibration.agl002"))
for _, item in ipairs(device.events) do
  if item.capability == constants.CAPABILITY.DIAGNOSTICS then
    assert(item.options and item.options.visibility.displayed == false,
      item.attribute .. " diagnostic events must be hidden from device History")
  end
end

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
  "1 req | Matching requests: 1; last 1970-01-01T00:00:00Z; passive observation only"))
adapter.publish_diagnostics(device, {reset_request_count=2,reset_experiment={
  status="acknowledged",response_status=0}})
assert(find(constants.CAPABILITY.DIAGNOSTICS,"resetExperimentStatus",
  "2 req | Matching requests: 2; acknowledged (ZCL 0x00)"))

adapter.publish_diagnostics(device, {reset_request_count=2,last_reset_request_at=60,
  previous_reset_request_at=0,reset_experiment={status="awaiting_response",default_success_count=1}})
assert(find(constants.CAPABILITY.DIAGNOSTICS,"resetExperimentStatus",
  "2 req | Matching requests: 2; last 1970-01-01T00:01:00Z; previous 1970-01-01T00:00:00Z; observed interval 60.0 s; awaiting_response; Default Response success (not acknowledgment): 1"))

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
  "1/4 OK | AD-05; C-B=acknowledged/0x00@time unknown; C-R=sent@time unknown; A-B=send_uncertain@time unknown; A-R=failed/0x86@time unknown"))
assert(find(constants.CAPABILITY.DIAGNOSTICS, "lastReport",
  "0019/01 | EP? ? M? #2 unhandled | 1970-01-01T00:03:20Z"))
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

-- Opt-in live History and explicit saved snapshots do not imply a new report.
device.preferences={verboseDiagnostics=true}
local state={
  last_time_request={at=300,count=1,endpoint=1,sequence=8,attributes="0000,0002,0005",outcome="observed"},
  last_projection={at=299,kind="contact",value="open",outcome="suppressed"}
}
adapter.reset_published_state(device)
adapter.publish_diagnostics(device,state)
local quiet=find(constants.CAPABILITY.DIAGNOSTICS,"lastReport",
  "000A/00 | EP1 seq=8 attrs=0000,0002,0005 #1 observed; 1970-01-01T00:05:00Z")
assert(quiet and quiet.options.visibility.displayed==false)
adapter.publish_diagnostics(device,state,"snapshot")
local snap=find(constants.CAPABILITY.DIAGNOSTICS,"lastReport",
  quiet.value.." | saved snapshot (not new traffic)")
assert(snap and snap.options.visibility.displayed==true)
state.last_time_request.count=2
state.last_time_request.at=305
adapter.publish_diagnostics(device,state,"time")
local live=find(constants.CAPABILITY.DIAGNOSTICS,"lastReport",
  "000A/00 | EP1 seq=8 attrs=0000,0002,0005 #2 observed; 1970-01-01T00:05:05Z")
assert(live and live.options.visibility.displayed==true)
assert(find(constants.CAPABILITY.DIAGNOSTICS,"lastSensorEvent",
  "open | contact suppressed @1970-01-01T00:04:59Z"))

-- The firmware identity read is appended to the commissioning line. It is
-- live in History at pairing and on observations, quiet on replay.
local id_state={
  last_commissioning_policy={policy="native",at=400},
  identity_read={at=400,count=1,outcome="submitted"}
}
adapter.reset_published_state(device)
adapter.publish_diagnostics(device,id_state,"pairing")
local id_pairing=find(constants.CAPABILITY.DIAGNOSTICS,"lastReportingResponse",
  "Native | no AD-05 on 1970-01-01T00:06:40Z; ID read #1 submitted @1970-01-01T00:06:40Z, no response observed")
assert(id_pairing and id_pairing.options.visibility.displayed==true)
id_state.identity_read.statuses={["4000"]=0,["0006"]=0x86,["0002"]=0}
id_state.identity_read.values={["4000"]="0.0.0_0025",["0002"]=2}
id_state.identity_read.response_at=410
id_state.firmware={software_build_id="0.0.0_0025",stack_version=2}
adapter.publish_diagnostics(device,id_state,"identity","0.0.0_0025")
local id_answer=find(constants.CAPABILITY.DIAGNOSTICS,"lastReportingResponse",
  "Native | no AD-05 on 1970-01-01T00:06:40Z; ID read #1 submitted @1970-01-01T00:06:40Z,"
  .." last observed @1970-01-01T00:06:50Z | SW build=0.0.0_0025 date=ZCL 0x86 stack=2 HW=-")
assert(id_answer and id_answer.options.visibility.displayed==true)
local build=find(constants.CAPABILITY.DIAGNOSTICS,"softwareBuildId","0.0.0_0025")
assert(build and build.options.visibility.displayed and build.options.state_change)
local before_repeat=#device.events
adapter.publish_diagnostics(device,id_state,"identity","0.0.0_0025")
assert(#device.events==before_repeat+1 and device.events[#device.events].attribute=="softwareBuildId")
adapter.publish_diagnostics(device,id_state,"identity")
assert(#device.events==before_repeat+1, "other identity attributes must not replay the build")
id_state.identity_read.count=2
adapter.publish_diagnostics(device,id_state,"report")
local id_quiet=device.events[#device.events]
for i=#device.events,1,-1 do
  if device.events[i].attribute=="lastReportingResponse" then id_quiet=device.events[i]; break end
end
assert(id_quiet.value:find("ID read #2",1,true) and id_quiet.options.visibility.displayed==false)
device.preferences=nil
id_state.identity_read.count=3
adapter.publish_diagnostics(device,id_state,"pairing")
local id_off=device.events[#device.events]
for i=#device.events,1,-1 do
  if device.events[i].attribute=="lastReportingResponse" then id_off=device.events[i]; break end
end
assert(id_off.value:find("ID read #3",1,true) and id_off.options.visibility.displayed==false,
  "without verbose diagnostics the line stays out of History")
adapter.reset_published_state(device)
adapter.publish_diagnostics(device,id_state,"identity","0.0.0_0025")
assert(device.events[#device.events].attribute=="softwareBuildId")
assert(device.events[#device.events].options.visibility.displayed==false)

-- A native rejoin can retain prior AD-05, reporting and Bind responses.
-- Both the live and saved lines must fit the schema with full identity data.
device.preferences={verboseDiagnostics=true}
id_state.join_reporting={}
for _,target in ipairs({"contact","action"}) do
  id_state.join_reporting[target]={}
  for _,operation in ipairs({"bind","configure"}) do
    id_state.join_reporting[target][operation]={status="acknowledged",response_status=0,at=400}
  end
end
id_state.last_reporting_response={status=0,matched=true,result="pairing_acknowledged",
  cluster=0x0101,manufacturer=0x115F,sequence=143,at=400}
id_state.last_bind_response={status=0,matched=true,sequence=144,at=400}
local long_build, long_date=string.rep("B",64),string.rep("D",64)
id_state.identity_read.values["4000"]=long_build
id_state.identity_read.values["0006"]=long_date
id_state.identity_read.statuses["0006"]=0
for _,source in ipairs({"identity","snapshot"}) do
  adapter.reset_published_state(device)
  local start=#device.events
  adapter.publish_diagnostics(device,id_state,source)
  local line
  for i=start+1,#device.events do
    local e=device.events[i]
    if e.attribute=="lastReportingResponse" then line=e.value end
    if e.attribute=="softwareBuildId" then assert(not e.options.visibility.displayed) end
  end
  assert(line and #line<=512 and line:match("^Native") and line:find("4/4 OK",1,true))
  assert(line:find("SW build="..long_build.." date="..long_date.." stack=2 HW=-",1,true),line)
  if source=="snapshot" then assert(line:find("saved snapshot (not new traffic)",1,true)) end
end
print("P100 compact and opt-in History tests passed")

-- Version on the Information page and the silence note on the check-in line.
local function newest(id,attribute)
  for i=#device.events,1,-1 do
    local e=device.events[i]
    if e.capability==id and e.attribute==attribute then return e,i end
  end
end
assert(not newest("firmwareUpdate","currentVersion"),"no version without the profile capability")
supported.firmwareUpdate=true
custom.firmwareUpdate=custom_capability("firmwareUpdate",{"currentVersion"})
local H=3600
local st={ firmware={application_version=25}, last_message={at=100*H},
  last_commissioning_policy={policy="native",at=67*H},
  application_report_at={contact=91*H}, last_telemetry={at=100*H,status="complete"},
  last_telemetry_report_at=100*H }
adapter.reset_published_state(device)
adapter.publish_diagnostics(device,st)
assert(not newest("firmwareUpdate","currentVersion"),"the application version is not the build")
local note=newest(constants.CAPABILITY.DIAGNOSTICS,"lastTelemetryReportAt")
assert(note.value=="04:00:00Z 1970-01-05 | no open/close or action for 9 h; paired 33 h ago",note.value)
assert(note.options.visibility.displayed==false,"a replay stays out of History")
assert(newest(constants.CAPABILITY.DIAGNOSTICS,"telemetryStatus").value=="complete")
st.firmware.software_build_id="0.0.0_0025"
adapter.publish_diagnostics(device,st)
local version,at=newest("firmwareUpdate","currentVersion")
assert(version.value=="0.0.0_0025")
adapter.publish_diagnostics(device,st)
assert(select(2,newest("firmwareUpdate","currentVersion"))==at,"an unchanged version is sent once")
st.firmware.software_build_id="0.0.0_0026"
adapter.publish_diagnostics(device,st)
assert(newest("firmwareUpdate","currentVersion").value=="0.0.0_0026")
adapter.reset_published_state(device)
adapter.publish_diagnostics(device,st)
assert(select(2,newest("firmwareUpdate","currentVersion"))>at+1,"a restart sends the version again")
-- Live check-in: visible with verbose diagnostics only.
for _,verbose in ipairs({true,false}) do
  device.preferences={verboseDiagnostics=verbose}
  adapter.reset_published_state(device)
  adapter.publish_diagnostics(device,st,"report")
  assert(newest(constants.CAPABILITY.DIAGNOSTICS,"lastTelemetryReportAt").options.visibility.displayed==verbose)
end
device.preferences={verboseDiagnostics=true}
st.last_message.at=101*H
st.application_report_at.contact=101*H
adapter.publish_diagnostics(device,st,"report")
note=newest(constants.CAPABILITY.DIAGNOSTICS,"lastTelemetryReportAt")
assert(note.value=="04:00:00Z 1970-01-05" and note.options.visibility.displayed==false)
print("P100 firmware version and silence line tests passed")
