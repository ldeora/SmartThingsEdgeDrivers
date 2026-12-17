-- Persisted commissioning-cycle Bind + Configure Reporting state.
-- Each operation is attempted once per cycle; a new cycle requires a later
-- doConfigure after all four response windows have settled.
-- Responses are correlated separately from the explicit H34 experiment.
local configuration = require "aqara_p100.configuration"
local constants = require "aqara_p100.constants"

local M = {
  RESPONSE_WINDOW = configuration.RESPONSE_TIMEOUT + configuration.LATE_GUARD
}

local TARGETS = {
  contact = { cluster = 0x0006, attribute = 0x0000 },
  action = { cluster = 0x0101, attribute = 0x0055 }
}
local ORDER = { "contact", "action" }
local OPERATIONS = { "bind", "configure" }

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

local function valid_status(value)
  return type(value) == "number" and math.tointeger(value) ~= nil
    and value >= 0 and value <= 0xFF
end

function M.new(saved)
  local state = saved and copy(saved) or {}
  state.version = 1
  if type(state.targets) ~= "table" then state.targets = {} end
  return state
end

function M.snapshot(state)
  return copy(state)
end

function M.target(name)
  return TARGETS[name] and copy(TARGETS[name]) or nil
end

local function cycle_settled(state, now)
  if not valid_time(now) or not valid_time(state.started_at) then return false end
  local latest_attempt = state.started_at
  for _, target in ipairs(ORDER) do
    local target_state = type(state.targets) == "table" and state.targets[target] or nil
    for _, operation in ipairs(OPERATIONS) do
      local record = type(target_state) == "table" and target_state[operation] or nil
      if type(record) ~= "table" or record.status == "reserved"
          or not valid_time(record.attempted_at) then
        return false
      end
      if record.attempted_at > latest_attempt then
        latest_attempt = record.attempted_at
      end
    end
  end
  return now >= latest_attempt + M.RESPONSE_WINDOW
end

function M.settled(state, now)
  return cycle_settled(state, now)
end

-- Keep the two Bind requests distinguishable even though the SDK builder
-- defaults every ZDO sequence to zero. The cycle number survives restart.
function M.bind_sequence(state, target)
  local offset = target == "contact" and 0 or target == "action" and 1 or nil
  if offset == nil or not valid_time(state.started_at) then return nil end
  local cycle = math.tointeger(state.cycle) or 1
  if cycle < 1 then cycle = 1 end
  local seed = (math.floor(state.started_at * 1000) + cycle * 2) % 254 + 1
  return seed + offset
end

function M.begin(state, now)
  if not valid_time(now) then return nil, "invalid pairing time" end
  local previous_cycle = math.tointeger(state.cycle) or 0
  if previous_cycle < 0 then previous_cycle = 0 end
  if state.started_at ~= nil then
    if not cycle_settled(state, now) then return false, "already started" end
    state.targets = {}
  end
  state.cycle = previous_cycle + 1
  state.started_at = now
  state.status = "attempting"
  return true
end

function M.operation(state, target, operation)
  local target_state = type(state.targets) == "table" and state.targets[target] or nil
  if type(target_state) ~= "table" then return nil end
  local record = target_state[operation]
  return type(record) == "table" and record or nil
end

function M.attempted(state, target, operation)
  return M.operation(state, target, operation) ~= nil
end

-- Reserve exactly one operation per commissioning cycle. The caller must
-- persist it before device:send(); it is not replayed within the active cycle.
-- M.begin clears the old records only after all four response windows settle.
function M.reserve(state, target, operation, now, sequence)
  if not TARGETS[target] then return nil, "unsupported pairing target" end
  if operation ~= "bind" and operation ~= "configure" then
    return nil, "unsupported pairing operation"
  end
  if not valid_time(now) then return nil, "invalid pairing attempt time" end
  if operation == "bind" and sequence ~= nil
      and (type(sequence) ~= "number" or math.tointeger(sequence) == nil
        or sequence < 0 or sequence > 0xFF) then
    return nil, "invalid Bind sequence"
  end
  if type(state.targets[target]) ~= "table" then state.targets[target] = {} end
  if state.targets[target][operation] then return nil, "already attempted" end
  local record = {
    status = "reserved",
    attempted_at = now,
    sequence = operation == "bind" and sequence or nil
  }
  state.targets[target][operation] = record
  return copy(record)
end

function M.mark(state, target, operation, status, now, reason)
  local record = M.operation(state, target, operation)
  if not record then return nil, "pairing operation was not reserved" end
  if status ~= "sent" and status ~= "send_uncertain"
      and status ~= "build_failed" then
    return nil, "invalid pairing operation status"
  end
  if not valid_time(now) then return nil, "invalid pairing result time" end
  record.status = status
  record.completed_at = now
  if status == "sent" or status == "send_uncertain" then
    record.sent_at = now
  end
  record.last_error = reason and tostring(reason) or nil
  return true
end

function M.interrupt(state)
  local changed = false
  for _, target in ipairs(ORDER) do
    local target_state = type(state.targets) == "table" and state.targets[target] or nil
    for _, operation in ipairs(OPERATIONS) do
      local record = type(target_state) == "table" and target_state[operation] or nil
      if record and record.status == "reserved" then
        record.status = "send_uncertain"
        record.sent_at = record.attempted_at
        record.last_error = "driver restarted after reservation; not replayed"
        changed = true
      end
    end
  end
  return changed
end

local function response_window(record, now)
  return record and (record.status == "reserved" or record.status == "sent"
      or record.status == "send_uncertain")
    and valid_time(record.attempted_at) and valid_time(now)
    and now >= record.attempted_at
    and now <= record.attempted_at + M.RESPONSE_WINDOW
end

function M.match_bind(state, sequence, status, now)
  if type(sequence) ~= "number" or math.tointeger(sequence) == nil
      or not valid_status(status) or not valid_time(now) then
    return false, nil, "invalid Bind response"
  end
  local candidates = {}
  for _, target in ipairs(ORDER) do
    local record = M.operation(state, target, "bind")
    if record and record.sequence == sequence and response_window(record, now) then
      candidates[#candidates + 1] = { target = target, record = record }
    end
  end
  if #candidates > 1 then return false, nil, "ambiguous Bind sequence" end
  local candidate = candidates[1]
  if not candidate then return false end
  if candidate.record.response_status ~= nil then
    return false, nil, "duplicate pairing Bind response"
  end
  candidate.record.response_status = status
  candidate.record.response_at = now
  candidate.record.response_result = status == 0 and "acknowledged" or "failed"
  return true, candidate.target, candidate.record.response_result
end

local function reporting_status(response, target)
  if response.global_status ~= nil then
    if valid_status(response.global_status) then return response.global_status end
    return nil
  end
  for _, record in ipairs(response.records or {}) do
    if record.attribute == target.attribute and record.direction == 0
        and valid_status(record.status) then
      return record.status
    end
  end
  return nil
end

function M.match_reporting_response(state, response, now)
  if type(response) ~= "table" or response.endpoint ~= 1
      or response.command ~= 0x07
      or response.direction ~= "server_to_client"
      or (response.manufacturer ~= false
        and response.manufacturer ~= constants.MANUFACTURER_CODE)
      or not valid_time(now) then
    return false, nil, nil, "reporting response metadata mismatch"
  end
  local target_name
  for _, name in ipairs(ORDER) do
    if TARGETS[name].cluster == response.cluster then
      target_name = name
      break
    end
  end
  if not target_name then return false end
  local record = M.operation(state, target_name, "configure")
  if not record or not response_window(record, now) then return false end
  if record.response_status ~= nil then
    return false, target_name, nil, "duplicate pairing Configure Reporting response"
  end
  local status = reporting_status(response, TARGETS[target_name])
  if not valid_status(status) then
    return false, target_name, nil, "malformed pairing Configure Reporting response"
  end
  record.response_status = status
  record.response_at = now
  record.response_sequence = response.sequence
  record.response_result = status == 0 and "acknowledged" or "failed"
  return true, target_name, status, record.response_result
end

return M
