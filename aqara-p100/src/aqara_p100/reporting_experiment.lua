-- One-shot, explicitly requested H34 reporting experiment.
-- The request is durable but never replayed after restart/driver switch.
local M = { RESPONSE_TIMEOUT = 10 }

local TARGETS = {
  contact = {
    name = "contact",
    cluster = 0x0006,
    attribute = 0x0000,
    data_type = 0x10,
    reportable_change = nil
  },
  action = {
    name = "action",
    cluster = 0x0101,
    attribute = 0x0055,
    data_type = 0x21,
    reportable_change = 0
  }
}

local ACTIVE = {
  queued = true,
  reserved = true,
  awaiting_response = true,
  send_uncertain = true
}

local function copy(value)
  if type(value) ~= "table" then return value end
  local out = {}
  for key, child in pairs(value) do out[key] = copy(child) end
  return out
end

local function valid_time(value)
  return type(value) == "number" and value == value
    and value >= 0 and value < math.huge
end

function M.new(saved)
  local state = saved and copy(saved) or {}
  state.status = state.status or "not_started"
  state.attempt_id = state.attempt_id or 0
  return state
end

function M.snapshot(state)
  return copy(state)
end

function M.target(name)
  local target = TARGETS[name]
  return target and copy(target) or nil
end

function M.request(state, name, now)
  if state.status ~= "not_started" then
    return nil, "H34 is one-shot and has already been requested"
  end
  local target = TARGETS[name]
  if not target then return nil, "unsupported H34 target" end
  if not valid_time(now) then return nil, "invalid request time" end
  state.target = name
  state.status = "queued"
  state.requested_at = now
  return true
end

function M.status(state)
  return state.status or "not_started"
end

function M.is_busy(state)
  return ACTIVE[M.status(state)] == true
end

function M.reserve(state, now)
  if M.status(state) ~= "queued" then return nil, "H34 not queued" end
  if not valid_time(now) then return nil, "invalid reservation time" end
  local target = TARGETS[state.target]
  if not target then return nil, "invalid H34 target" end
  state.attempt_id = (state.attempt_id or 0) + 1
  state.status = "reserved"
  state.attempted_at = now
  state.deadline = now + M.RESPONSE_TIMEOUT
  return {
    attempt_id = state.attempt_id,
    target = copy(target),
    deadline = state.deadline
  }
end

local function matches(state, token)
  return type(token) == "table" and token.attempt_id == state.attempt_id
end

function M.rollback_reservation(state, token)
  if not matches(state, token) or state.status ~= "reserved" then
    return nil, "stale H34 reservation"
  end
  state.status = "queued"
  state.attempted_at = nil
  state.deadline = nil
  return true
end

function M.mark_sent(state, token, now)
  if not matches(state, token) or state.status ~= "reserved" then
    return nil, "stale H34 reservation"
  end
  if not valid_time(now) then return nil, "invalid send time" end
  state.status = "awaiting_response"
  state.sent_at = now
  return true
end

function M.mark_uncertain(state, token, now, reason)
  if not matches(state, token) or state.status ~= "reserved" then
    return nil, "stale H34 reservation"
  end
  state.status = "send_uncertain"
  state.sent_at = valid_time(now) and now or state.attempted_at
  state.last_error = tostring(reason or "local send uncertain")
  return true
end

function M.response(state, response, now)
  if not M.is_busy(state)
      or (state.status ~= "awaiting_response" and state.status ~= "send_uncertain") then
    return nil, "H34 is not awaiting a response"
  end
  local target = TARGETS[state.target]
  if type(response) ~= "table"
      or response.endpoint ~= 1
      or response.cluster ~= target.cluster
      or response.command ~= 0x07
      or response.direction ~= "server_to_client"
      or response.manufacturer ~= false then
    return nil, "H34 response metadata mismatch"
  end
  if not valid_time(now) then return nil, "invalid response time" end

  local status, attribute
  if response.global_status ~= nil then
    status = response.global_status
  elseif type(response.records) == "table" then
    for _, record in ipairs(response.records) do
      if record.attribute == target.attribute and record.direction == 0 then
        status = record.status
        attribute = record.attribute
        break
      end
    end
  end
  if type(status) ~= "number" or math.tointeger(status) == nil then
    state.status = "failed"
    state.last_error = "malformed Configure Reporting response"
    state.response_at = now
    return false, state.last_error
  end

  state.response_at = now
  state.response_status = status
  state.response_attribute = attribute or target.attribute
  state.response_sequence = response.sequence
  state.status = status == 0 and "acknowledged" or "failed"
  state.last_error = status == 0 and nil
    or string.format("Configure Reporting ZCL status 0x%02X", status)
  state.deadline = nil
  return state.status == "acknowledged", state.status
end

function M.expire(state, now, expected)
  if not M.is_busy(state)
      or (state.status ~= "awaiting_response" and state.status ~= "send_uncertain") then
    return nil, "H34 not awaiting response"
  end
  if expected and not matches(state, expected) then return nil, "stale H34 timeout" end
  if not valid_time(now) then return nil, "invalid timeout time" end
  if now < (state.sent_at or state.attempted_at or now) then
    state.status = "timeout"
    state.last_error = "clock rollback while awaiting Configure Reporting response"
    state.deadline = nil
    return true, "clock rollback"
  end
  if now < (state.deadline or math.huge) then return nil, "not expired" end
  local uncertain = state.status == "send_uncertain"
  state.status = "timeout"
  state.last_error = uncertain
    and "response timeout after uncertain local send"
    or "Configure Reporting response timeout"
  state.deadline = nil
  return true, "timeout"
end

function M.interrupt(state)
  if M.is_busy(state) then
    state.status = "interrupted"
    state.last_error = "not replayed after restart or driver switch"
    state.deadline = nil
    return true
  end
  return false
end

return M
