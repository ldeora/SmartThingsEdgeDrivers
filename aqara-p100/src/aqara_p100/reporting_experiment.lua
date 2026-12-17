-- One-shot, explicitly requested H34 reporting experiment.
-- The request is durable but never replayed after restart/driver switch.
local configuration = require "aqara_p100.configuration"
local constants = require "aqara_p100.constants"
local M = { RESPONSE_TIMEOUT = configuration.RESPONSE_TIMEOUT,
  LATE_GUARD = configuration.LATE_GUARD }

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
  state.results = state.results or {}
  return state
end

function M.snapshot(state)
  return copy(state)
end

function M.target(name)
  local target = TARGETS[name]
  return target and copy(target) or nil
end

-- A terminal result belongs to one target, not the whole experiment.
-- Keep at most one latest result per target and one active request per device.
function M.result(state, name)
  if not state then return nil end
  if state.target == name then return state end
  return state.results and state.results[name]
end

local function guard_ready(state, now)
  if state.guard_started_at and now < state.guard_started_at then
    -- A wall-clock rollback must not shorten protection for a possible send.
    state.guard_started_at = now
    state.guard_until = now + M.RESPONSE_TIMEOUT + M.LATE_GUARD
  end
  if state.guard_until and now < state.guard_until then
    return nil, "H34 waiting for late response guard"
  end
  return true
end

-- Pairing-time configuration is a separate, one-shot operation. Its responses
-- must settle before H34 is allowed to use the same response signatures.
function M.start_guard(state, now)
  if not valid_time(now) then return nil, "invalid guard time" end
  if state.guard_started_at and now < state.guard_started_at then
    state.guard_started_at = now
    state.guard_until = now + M.RESPONSE_TIMEOUT + M.LATE_GUARD
  elseif not state.guard_started_at or now > state.guard_started_at then
    state.guard_started_at = now
    state.guard_until = now + M.RESPONSE_TIMEOUT + M.LATE_GUARD
  end
  return true
end

local function terminal(result)
  -- Acknowledged and ZCL-failed operations may be repeated explicitly after
  -- the guard: Bind and Configure Reporting are idempotent. Native reporting
  -- observed before transmission remains not-applicable.
  return result and result.status == "not_applicable"
end

function M.request(state, name, now)
  if not TARGETS[name] then return nil, "unsupported H34 target" end
  if not valid_time(now) then return nil, "invalid request time" end
  if M.is_busy(state) then return nil, "H34 experiment already active" end
  local ready, guard_reason = guard_ready(state, now)
  if not ready then return nil, guard_reason end
  if terminal(M.result(state, name)) then
    return nil, "H34 target already has native reporting"
  end
  local results = state.results or {}
  if state.target then
    local previous = {}
    for key, value in pairs(state) do
      if key ~= "results" then previous[key] = copy(value) end
    end
    results[state.target] = previous
  end
  local attempt_id = state.attempt_id
  local guard_until = state.guard_until
  local guard_started_at = state.guard_started_at
  for key in pairs(state) do state[key] = nil end
  state.results = results
  state.attempt_id = attempt_id
  state.guard_until = guard_until
  state.guard_started_at = guard_started_at
  state.target = name
  state.status = "queued"
  state.requested_at = now
  return true
end

function M.cancel_if_observed(state)
  if state.status ~= "queued" then return false end
  state.status = "not_applicable"
  state.last_error = "native report arrived before transmission"
  return true
end

function M.ready(state, now)
  if state.status ~= "queued" then return nil, "H34 not queued" end
  if not valid_time(now) then return nil, "invalid reservation time" end
  return guard_ready(state, now)
end

function M.status(state)
  return state.status or "not_started"
end

function M.is_busy(state)
  return ACTIVE[M.status(state)] == true
end

function M.reserve(state, now)
  local ready, reason = M.ready(state, now)
  if not ready then return nil, reason end
  local target = TARGETS[state.target]
  if not target then return nil, "invalid H34 target" end
  state.attempt_id = (state.attempt_id or 0) + 1
  state.status = "reserved"
  state.attempted_at = now
  state.deadline = now + M.RESPONSE_TIMEOUT
  state.guard_started_at = now
  state.guard_until = state.deadline + M.LATE_GUARD
  return {
    attempt_id = state.attempt_id,
    target = copy(target),
    deadline = state.deadline
  }
end

local function matches(state, token)
  return type(token) == "table" and token.attempt_id == state.attempt_id
    and token.target and token.target.name == state.target
    and token.deadline == state.deadline
end

function M.rollback_reservation(state, token)
  if not matches(state, token) or state.status ~= "reserved" then
    return nil, "stale H34 reservation"
  end
  state.status = "queued"
  state.attempted_at = nil
  state.deadline = nil
  state.guard_started_at = nil
  state.guard_until = nil
  state.bind_sequence = nil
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
      or (response.manufacturer ~= false
        and response.manufacturer ~= constants.MANUFACTURER_CODE) then
    return nil, "H34 response metadata mismatch"
  end
  if not valid_time(now) then return nil, "invalid response time" end
  if now < state.attempted_at or now >= state.deadline then
    M.expire(state, now)
    return nil, "H34 response outside attempt window"
  end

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
    -- A malformed or unrelated attribute record is not a terminal ZCL result.
    return nil, "malformed or unrelated Configure Reporting response"
  end

  state.response_at = now
  state.response_status = status
  state.response_attribute = attribute or target.attribute
  state.response_sequence = response.sequence
  state.status = status == 0 and "acknowledged" or "failed"
  state.last_error = status ~= 0
    and string.format("Configure Reporting ZCL status 0x%02X", status) or nil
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
    state.guard_started_at = now
    state.guard_until = now + M.RESPONSE_TIMEOUT + M.LATE_GUARD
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

-- Bind Response has no target cluster in its payload. Attribute it only
-- with matching ZDO sequence evidence and a bounded observation window.
function M.bind_response(state, sequence, status, now)
  if not valid_time(now) or type(status) ~= "number"
      or type(sequence) ~= "number" or state.bind_sequence ~= sequence
      or not state.attempted_at or now < state.attempted_at
      or not state.guard_until or now >= state.guard_until
      or state.bind_status ~= nil then
    return false
  end
  state.bind_status = status
  state.bind_response_at = now
  return true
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
