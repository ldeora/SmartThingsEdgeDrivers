-- Pure classification of SDK-decoded ZCL attribute records.
-- Input: endpoint, cluster, command, attribute, dtype, value, manufacturer
-- (false if absent), direction, and status (required for read response).
-- The SDK adapter must supply these fields; never infer command from a value.
local settings = require "aqara_p100.settings"
local telemetry = require "aqara_p100.telemetry"
local M = {}
local REPORT, READ = 0x0A, 0x01
local rules = {
  [0x0006] = { [0x0000] = {kind="contact", dtype=0x10, mode=3, infer=true} },
  [0x0101] = { [0x0055] = {kind="action", dtype=0x21, mode=5, infer=true, report_only=true} },
  [0xFCC0] = {
    [0x01F1] = {kind="orientation", dtype=0x20, mode=5},
    [0x01F3] = {kind="static", dtype=0x10, mode=5, report_only=true},
    [0x01EE] = {kind="posture", dtype=0x20},
    [0x01F2] = {kind="initialTiltAngle", dtype=0x39, unit="degrees", advanced=true},
    [0x01F5] = {kind="stationaryTiltAngle", dtype=0x39, unit="degrees", advanced=true},
    [0x01F6] = {kind="tiltAngleDeviation", dtype=0x39, unit="degrees", advanced=true},
    [0x01F7] = {kind="peakTiltAngle", dtype=0x39, unit="degrees", advanced=true},
    [0x01FC] = {kind="vibrationDuration", dtype=0x21, unit="s", advanced=true},
    [0x01FE] = {kind="movementDuration", dtype=0x21, unit="s", advanced=true},
  },
}
local actions = {[0]="tripleTap",[1]="movement",[2]="vibration",[3]="orientation",[4]="fall"}
local orientations = {[0]="unknown",[1]="faceUp",[2]="faceDown",[3]="vertical",[4]="tilted"}
local postures = {[0]="unknown",[1]="normal",[2]="abnormal"}
local function reject(reason) return {kind="ignored", reason=reason} end
local function boolean(v)
  if v == true or v == 1 then return true end
  if v == false or v == 0 then return false end
end
local function integer(v)
  if type(v) == "number" then return math.tointeger(v) end
end
local function finite(v)
  return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

function M.classify(r)
  if type(r) ~= "table" or r.endpoint ~= 1 or r.direction ~= "server_to_client" then
    return reject("endpoint/direction")
  end
  if r.command ~= REPORT and r.command ~= READ then return reject("command") end
  if r.command == READ and r.status ~= 0 then return reject("read not successful") end
  if r.manufacturer ~= false and r.manufacturer ~= 0x115F then return reject("manufacturer") end
  local report = r.command == REPORT
  if r.cluster == 0xFCC0 then
    if r.attribute == 0x00F7 then
      if (r.dtype ~= 0x41 and r.dtype ~= 0x42 and r.dtype ~= 0x43 and r.dtype ~= 0x44)
          or type(r.value) ~= "string" then return reject("telemetry representation") end
      return {kind="telemetry", telemetry=telemetry.decode(r.value), report=report}
    end
    local observed, known = settings.observation(r.attribute, r.dtype, r.value)
    if known then
      if not observed then return reject("setting value/type") end
      return {kind="setting", setting=observed, report=report}
    end
  end
  if r.cluster == 0 and r.attribute == 0xFFF0 then
    -- Classify only; Step E may answer an explicitly armed, exact live request.
    return {kind="resetRequest", matched=report and r.dtype == 0x41
      and type(r.value) == "string" and r.value:sub(1,5) == string.char(0xAA,0x10,0x05,0x41,0x87),
      report=report}
  end
  local rule = rules[r.cluster] and rules[r.cluster][r.attribute]
  if not rule then return reject("unknown attribute") end
  if r.dtype ~= rule.dtype then return reject("type") end
  if rule.report_only and not report then return reject("sticky read") end
  local v = r.value
  if rule.dtype == 0x10 then v = boolean(v)
  elseif rule.dtype == 0x39 then
    if not finite(v) then return reject("nonfinite angle") end
  else
    v = integer(v)
    if v == nil or v < 0 or v >= (rule.dtype == 0x20 and 255 or 65535) then
      return reject("integer range/null")
    end
  end
  if v == nil then return reject("invalid Boolean") end
  local out = {kind=rule.kind, value=v, report=report, mode=rule.mode,
    infer=rule.infer and report or false, provisional=rule.advanced or false, unit=rule.unit}
  if rule.kind == "contact" then out.value = v and "open" or "closed"
  elseif rule.kind == "action" then out.value = actions[v]; out.state_change = true
  elseif rule.kind == "orientation" then out.value = orientations[v]
  elseif rule.kind == "posture" then out.value = postures[v]
  elseif rule.kind == "static" then
    -- False is a diagnostic observation, never a momentary action.
    if v then out.value="static"; out.kind="action"; out.state_change=true
    else out.kind="staticFalse" end
  end
  if out.value == nil then return reject("unknown enum") end
  return out
end

-- Eligible traffic is a recognized, valid unsolicited report. The adapter
-- aggregates this flag across records and invokes wake once per message.
function M.wake_eligible(obs)
  if obs.report ~= true or obs.kind=="ignored" then return false end
  if obs.kind=="telemetry" then return obs.telemetry.status=="complete" end
  if obs.kind=="resetRequest" then return obs.matched==true end
  return true
end

-- Optional wider wake evidence for SDK-decoded, unsolicited attribute reports.
-- Do not turn malformed known values, security/reset traffic, or unknown
-- manufacturer/direction/endpoint metadata into a reason to transmit.
-- Endpoint 2 Analog Input is diagnostic-only for event projection.
function M.experimental_wake_eligible(r, obs)
  if type(r) ~= "table" or type(obs) ~= "table" or obs.kind ~= "ignored"
      or r.command ~= REPORT or r.direction ~= "server_to_client"
      or r.status ~= 0 or (r.manufacturer ~= false and r.manufacturer ~= 0x115F)
      or not (r.endpoint == 1 or (r.endpoint == 2 and r.cluster == 0x000C)) then return false end
  if r.cluster ~= 0 and r.cluster ~= 0x0006 and r.cluster ~= 0x000C
      and r.cluster ~= 0x0101 and r.cluster ~= 0xFCC0 then return false end
  if obs.reason ~= "unknown attribute"
      and not (r.endpoint == 2 and r.cluster == 0x000C and obs.reason == "endpoint/direction") then return false end
  local attr, dtype = integer(r.attribute), integer(r.dtype)
  if not attr or attr < 0 or attr >= 0xFFFF or not dtype or dtype <= 0 or dtype >= 0xFF
      or (r.cluster == 0 and attr == 0xFFF0)
      or (r.cluster == 0xFCC0 and attr == 0x00FC) then return false end
  -- Scalar values only; undecoded tables and absent/null values are not
  -- sufficient evidence. Semantic interpretation remains in classify().
  return finite(r.value) or type(r.value) == "boolean" or type(r.value) == "string"
end

-- Map one classified observation to semantic emission descriptors, NOT SDK events.
-- Caller obtains permission from the per-device mode manager first.
function M.emissions(obs, allowed)
  if not allowed then return {} end
  local k = obs.kind
  if k == "telemetry" then
    local d, out = obs.telemetry, {}
    if d.percent ~= nil then out[#out+1]={kind="battery", value=d.percent} end
    if d.millivolts ~= nil then out[#out+1]={kind="batteryVoltage", value=d.millivolts, unit="mV"} end
    return out
  end
  if k == "action" then
    local out = {{kind="action",value=obs.value,state_change=true}}
    if obs.value == "tripleTap" then out[#out+1]={kind="button",value="pushed",state_change=true} end
    return out
  end
  if k == "contact" or k == "orientation" or k == "posture" or obs.provisional then
    return {{kind=k,value=obs.value,unit=obs.unit,provisional=obs.provisional}}
  end
  return {}
end
return M
