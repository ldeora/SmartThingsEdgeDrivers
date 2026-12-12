-- Per-device provisional mode evidence. No SDK, migration or Zigbee sends.
local M = {}
local function valid(v) return v == 3 or v == 5 end
function M.new()
  return {mode=nil, source="unknown", observed=nil, conflict=false, transition=nil}
end
function M.begin_change(s, value, revision)
  assert((value==nil or valid(value)) and type(revision) == "number")
  s.mode, s.observed, s.conflict, s.contrary_report = nil, nil, false, nil
  s.source = "transition"
  s.transition = {value=value,revision=revision,resolved=false}
end
function M.finish_change(s, revision, outcome)
  local tr = s.transition
  if not tr or tr.revision ~= revision or tr.resolved then return false end
  tr.resolved, tr.outcome = true, outcome
  -- ACK, failure and cancellation are not active mode evidence.
  return true
end
function M.declare(s, value)
  if value ~= nil and not valid(value) then return false, "invalid mode" end
  if s.transition and not s.transition.resolved then return false, "mode change pending" end
  -- Explicit recommissioning invalidates earlier provisional observations.
  s.transition, s.conflict, s.observed, s.contrary_report = nil, false, nil, nil
  s.mode, s.source = value, value and "user-declared" or "unknown"
  return true
end
local function conflict(s)
  s.mode, s.source, s.conflict = nil, "conflict", true
end
function M.consume(s, obs)
  if obs.kind == "setting" and obs.setting.name == "deviceMode" then
    local value = obs.setting.value
    s.observed = value
    if not s.transition and s.mode and s.mode ~= value then conflict(s) end
    return false
  end
  if obs.kind == "telemetry" or obs.kind == "posture" then return true end
  if obs.kind == "ignored" or obs.kind == "setting" or obs.kind == "resetRequest"
      or obs.kind == "staticFalse" then return false end
  -- Conservative first alpha: after a requested change, explicit local
  -- recommissioning is required. Old reports cannot prove a new active mode.
  if s.transition or s.conflict then return false end
  if not obs.mode then return obs.provisional == true end
  -- A live contrary event is not proof that an explicit declaration is wrong.
  -- Keep the selected mode usable; retain a diagnostic, suppress only that event.
  if s.source == "user-declared" and obs.mode ~= s.mode then
    if obs.report then
      s.contrary_report = {mode=obs.mode, kind=obs.kind}
    end
    return false
  end
  if obs.infer then
    if (s.mode and s.mode ~= obs.mode) or (s.observed and s.observed ~= obs.mode) then
      conflict(s); return false
    end
    if not s.mode then s.mode,s.source = obs.mode,"inferred-live-report" end
  end
  return s.mode == obs.mode
end
function M.authorized_mode(s)
  if not s.conflict and not s.transition and s.source == "user-declared" then return s.mode end
end
return M
