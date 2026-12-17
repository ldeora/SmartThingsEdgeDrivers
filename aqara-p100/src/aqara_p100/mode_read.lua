-- Explicit, bounded connectivity probes (mode read, Basic read, Identify). No polling, write,
-- trusted verification, or automatic replay. Durable state is evidence and
-- a cooldown; queued/awaiting states are interrupted at runtime reset.
local configuration = require "aqara_p100.configuration"
local M = { REQUEST_TTL = 60, RESPONSE_TIMEOUT = configuration.RESPONSE_TIMEOUT,
  GUARD = configuration.RESPONSE_TIMEOUT + configuration.LATE_GUARD }

local function valid_time(now)
  return type(now) == "number" and now == now and now >= 0 and now < math.huge
end

function M.awaiting(state)
  return state ~= nil and state.status == "awaiting_response"
end

function M.queued(state)
  return state ~= nil and state.status == "queued"
end

function M.expire(state, now, id, phase)
  if not state or not valid_time(now) then return false end
  if id and (state.id ~= id or state.status ~= phase) then return false end
  if not M.queued(state) and not M.awaiting(state) then return false end
  if now < state.phase_at then
    if state.guard_until then
      state.guard_started_at, state.guard_until = now, now + M.GUARD
    end
    state.status, state.deadline = "clock_rollback", nil
    return true
  end
  if now < state.deadline then return false end
  state.status = M.queued(state) and "request_expired" or "response_timeout"
  state.deadline = nil
  return true
end

function M.request(previous, now, kind)
  kind = kind or "mode"
  if kind ~= "mode" and kind ~= "basic" and kind ~= "identify" then return nil, "invalid probe" end
  if not valid_time(now) then return nil, "invalid clock" end
  M.expire(previous, now)
  if M.queued(previous) or M.awaiting(previous) then return nil, "read already active" end
  if previous and previous.guard_started_at and now < previous.guard_started_at then
    previous.guard_started_at, previous.guard_until = now, now + M.GUARD
  end
  if previous and previous.guard_until and now < previous.guard_until then
    return nil, "waiting for late response guard"
  end
  return { id = (previous and previous.id or 0) + 1, kind = kind, status = "queued",
    phase_at = now, deadline = now + M.REQUEST_TTL }
end

function M.reserve(state, now)
  M.expire(state, now)
  if not M.queued(state) or not valid_time(now) then return false end
  state.status, state.phase_at, state.deadline = "awaiting_response", now, now + M.RESPONSE_TIMEOUT
  state.guard_started_at, state.guard_until = now, now + M.GUARD
  return true
end

function M.interrupt(state)
  if M.queued(state) or M.awaiting(state) then
    state.status, state.deadline = "interrupted", nil
    return true
  end
  return false
end

function M.response(state, record, now)
  if not M.awaiting(state) or M.expire(state, now) or not valid_time(now) then return false end
  local kind = state.kind or "mode"
  if kind == "identify" then return false end
  local cluster, attribute = 0xFCC0, 0x0116
  if kind == "basic" then cluster, attribute = 0x0000, 0x0001 end
  if type(record) ~= "table" or record.command ~= 0x01
      or record.endpoint ~= 1 or record.cluster ~= cluster or record.attribute ~= attribute
      or record.direction ~= "server_to_client"
      or (record.manufacturer ~= false and not (kind == "mode" and record.manufacturer == 0x115F))
      or type(record.status) ~= "number" or math.tointeger(record.status) == nil
      or record.status < 0 or record.status > 255 then return false end
  state.response_status, state.response_at = record.status, now
  if record.status ~= 0 then
    state.status = "read_error"
  elseif kind == "basic" and record.dtype == 0x20 and type(record.value) == "number"
      and math.tointeger(record.value) and record.value >= 0 and record.value < 255 then
    state.status, state.observed = "observed", record.value
  elseif kind == "mode" and record.dtype == 0x20 and (record.value == 3 or record.value == 5) then
    state.status, state.observed = "observed", record.value
  else
    state.status = "invalid_value"
  end
  state.deadline = nil
  return true
end

-- A Default Response to the probe is communication evidence, never readback
-- or proof of a physical Identify indication. No write response is accepted.
function M.default_response(state, record, now)
  if not M.awaiting(state) or M.expire(state, now) or not valid_time(now) then return false end
  local kind = state.kind or "mode"
  local cluster = kind == "identify" and 0x0003 or kind == "basic" and 0x0000 or 0xFCC0
  if type(record) ~= "table" or record.command ~= 0x0B or record.original_command ~= 0x00
      or record.endpoint ~= 1 or record.cluster ~= cluster
      or record.direction ~= "server_to_client"
      or (record.manufacturer ~= false and not (kind == "mode" and record.manufacturer == 0x115F))
      or type(record.status) ~= "number" or math.tointeger(record.status) == nil
      or record.status < 0 or record.status > 255 then return false end
  -- A success Default Response to Read Attributes is not the read response.
  -- Keep the slot open for the real value or error.
  state.response_status, state.response_at = record.status, now
  if kind ~= "identify" and record.status == 0 then
    state.default_success = true
    return true
  end
  state.status, state.deadline = "default_response", nil
  return true
end

-- Record the evidence at the time of this matched read. The live conflict
-- remains owned by the mode engine; a later confirmation does not rewrite
-- the historical read outcome.
function M.observe_mode_effect(state, previous_mode, previous_source, current_mode)
  if (state.kind and state.kind ~= "mode") or state.status ~= "observed" or not current_mode.conflict
      or (previous_mode ~= 3 and previous_mode ~= 5)
      or previous_mode == state.observed then return end
  if previous_source == "user-declared" or previous_source == "inferred-live-report" then
    state.conflicted_mode = previous_mode
    state.conflicted_source = previous_source
  end
end

function M.describe(state)
  if not state then return nil end
  local kind = state.kind or "mode"
  if kind == "basic" and state.status == "observed" then
    return "Basic OK: application version " .. tostring(state.observed)
  end
  if state.status == "default_response" then
    return string.format("ZCL 0x%02X | %s probe response; not physical confirmation", state.response_status, kind)
  end
  if kind ~= "mode" then
    local label = kind == "identify" and "Identify" or "Basic"
    if state.status == "read_error" then
      return string.format("ZCL 0x%02X | %s read rejected", state.response_status, label)
    end
    return label .. ": " .. tostring(state.status)
      .. (state.send_uncertain and " (local send uncertain)" or "")
      .. (state.default_success and "; Default Response success, no read value" or "")
      .. (kind == "identify" and "; check physical LED; timeout inconclusive" or "")
  end
  if state.status == "observed" then
    local value = "Mode setting observed: " .. (state.observed == 3 and "door/window" or "object")
    if state.conflicted_mode then
      local source = state.conflicted_source == "user-declared" and "declared" or "inferred"
      return value .. "; conflicted with " .. source .. " "
        .. (state.conflicted_mode == 3 and "door/window" or "object")
        .. " at read time; confirm actual mode before mode-dependent writes"
    end
    return value .. " (not active-mode verification)"
  end
  if state.status == "read_error" then
    return string.format("Mode read: ZCL status 0x%02X", state.response_status)
  end
  return "Mode read: " .. tostring(state.status)
    .. (state.send_uncertain and " (local send uncertain)" or "")
    .. (state.default_success and "; Default Response success, no read value" or "")
end

return M
