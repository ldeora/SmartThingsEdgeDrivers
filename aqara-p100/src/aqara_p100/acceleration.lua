-- Experimental native acceleration state pairing. Only genuine accepted
-- movement and static-true reports can produce a binary state. The pairing
-- is session-local; the last published value is retained solely as evidence.
local M = {}

local function object_mode(mode)
  return mode and mode.mode == 5 and not mode.conflict and not mode.transition
    and (mode.source == "user-declared" or mode.source == "inferred-live-report")
end

function M.sync(state, enabled, mode, reset)
  enabled = enabled == true
  -- With the default-off preference and no previous experiment there is no
  -- native state or diagnostic observation to initialize.
  if not state and not enabled then return nil end
  state = state or {}
  local eligible = enabled and object_mode(mode) == true
  if reset or state.enabled ~= enabled or state.eligible ~= eligible then
    state.phase = nil
  end
  state.enabled, state.eligible = enabled, eligible
  return state
end

-- Returns a candidate native state, but does not commit it until the SDK
-- adapter confirms successful emission. Exact action events are independent.
function M.candidate(state, observation)
  if not state or not state.eligible or type(observation) ~= "table"
      or observation.report ~= true or observation.kind ~= "action"
      or observation.mode ~= 5 then return nil end
  if observation.value == "movement" and state.phase ~= "active" then
    return "active"
  end
  if observation.value == "static" and state.phase == "active" then
    return "inactive"
  end
end

function M.commit(state, value)
  if not state or not state.eligible then return false end
  if value ~= "active" and value ~= "inactive" then return false end
  state.phase, state.last_value = value, value
  return true
end

function M.describe(state)
  if not state then return nil end
  local stale = state.last_value and
    ("; last native value " .. state.last_value .. " may be stale") or ""
  if not state.enabled then return "Disabled" .. stale end
  if not state.eligible then return "Waiting for object-mode evidence" .. stale end
  if state.phase == "active" then return "Experimental: active; awaiting genuine static-true report" end
  if state.phase == "inactive" then return "Experimental: inactive; movement/static pair observed" end
  return "Experimental: waiting for fresh movement report" .. stale
end

return M
