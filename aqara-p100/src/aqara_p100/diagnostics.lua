-- Read-only, bounded diagnostics. Never retain or format raw Zigbee frames.
-- Opaque TLV address/key records are redacted by ZCL data type, not tag.
local configuration = require "aqara_p100.configuration"
local M = { VERBOSE_RECORD_LIMIT = 16 }

local function copy(value)
  if type(value) ~= "table" then return value end
  local out = {}
  for key, child in pairs(value) do out[key] = copy(child) end
  return out
end

function M.new(saved)
  local state = saved and copy(saved) or {}
  state.message_count = state.message_count or 0
  state.record_counts = state.record_counts or {}
  state.cluster_command_counts = state.cluster_command_counts or {}
  state.unhandled_message_count = state.unhandled_message_count or 0
  state.unhandled_cluster_command_counts = state.unhandled_cluster_command_counts or {}
  return state
end

function M.snapshot(state)
  return copy(state)
end

function M.observe_unhandled_message(state, meta, now)
  state.unhandled_message_count = (state.unhandled_message_count or 0) + 1
  local key = string.format("%04X/%02X", meta.cluster, meta.command)
  state.unhandled_cluster_command_counts =
    state.unhandled_cluster_command_counts or {}
  state.unhandled_cluster_command_counts[key] =
    (state.unhandled_cluster_command_counts[key] or 0) + 1
  state.last_unhandled_message = {
    at = now,
    endpoint = meta.endpoint,
    cluster = meta.cluster,
    command = meta.command,
    direction = meta.direction,
    sequence = meta.sequence,
    manufacturer_flag_known = meta.manufacturer_flag ~= nil,
    manufacturer_flag = meta.manufacturer_flag,
    manufacturer_code = type(meta.manufacturer) == "number" and meta.manufacturer or nil,
    count = state.unhandled_cluster_command_counts[key]
  }
  return state.unhandled_cluster_command_counts[key]
end

function M.observe_join_reporting(state, target, operation, status, now, response_status)
  if type(state.join_reporting) ~= "table" then state.join_reporting = {} end
  if type(state.join_reporting[target]) ~= "table" then
    state.join_reporting[target] = {}
  end
  local record = type(state.join_reporting[target][operation]) == "table"
    and state.join_reporting[target][operation] or {}
  record.status = status
  record.at = now
  if response_status ~= nil then record.response_status = response_status end
  state.join_reporting[target][operation] = record
end

function M.observe_message(state, meta, now, record_count)
  state.message_count = state.message_count + 1
  local key = string.format("%04X/%02X", meta.cluster, meta.command)
  state.cluster_command_counts[key] = (state.cluster_command_counts[key] or 0) + 1
  local manufacturer_flag = meta.manufacturer_flag
  if manufacturer_flag == nil then
    if meta.manufacturer == false then manufacturer_flag = false
    elseif type(meta.manufacturer) == "number" then manufacturer_flag = true end
  end
  state.last_message = {
    at = now,
    endpoint = meta.endpoint,
    cluster = meta.cluster,
    command = meta.command,
    direction = meta.direction,
    sequence = meta.sequence,
    manufacturer_flag_known = manufacturer_flag ~= nil,
    manufacturer_flag = manufacturer_flag,
    manufacturer_code = type(meta.manufacturer) == "number" and meta.manufacturer or nil,
    record_count = record_count or 0
  }
end

function M.observe_record(state, meta, attr, dtype, status, observation)
  local key = string.format("%04X/%04X", meta.cluster, attr)
  state.record_counts[key] = (state.record_counts[key] or 0) + 1
  state.last_record = {
    at = state.last_message and state.last_message.at,
    endpoint = meta.endpoint,
    cluster = meta.cluster,
    command = meta.command,
    attribute = attr,
    data_type = dtype,
    status = status,
    classification = observation and observation.kind or "unavailable",
    reason = observation and observation.reason or nil,
    manufacturer = meta.manufacturer,
    direction = meta.direction,
    count = state.record_counts[key]
  }
end

function M.observe_valid_application(state, now)
  state.last_application_report_at = now
end

function M.observe_telemetry(state, telemetry, now, report)
  state.last_telemetry = {
    at = now,
    status = telemetry.status,
    percent = telemetry.percent,
    millivolts = telemetry.millivolts,
    issue_count = #(telemetry.issues or {})
  }
  if report == true and telemetry.status == "complete" then
    state.last_telemetry_report_at = now
  end
end

local function hours(from, to)
  return string.format("%d h", math.floor((to - from) / 3600))
end

-- Some hubs see a P100 stop its open/close and action reports about 24 h after
-- joining while its periodic check-ins (FCC0/00F7) continue. Describe how long
-- the last check-in found no such report. Ages refer to that check-in, not to
-- the current time, so a replay yields the same text. Silence alone is not a
-- fault: the door may simply not have moved.
-- Returns nil when there is no check-in, when a report arrived after it, or
-- when the last report was less than an hour old.
function M.describe_silence(state)
  local checkin = state.last_telemetry_report_at
  if type(checkin) ~= "number" then return nil end
  local last
  for _, kind in ipairs({ "contact", "action" }) do
    local at = state.application_report_at and state.application_report_at[kind]
    if type(at) == "number" and (not last or at > last) then last = at end
  end
  if last and checkin - last < 3600 then return nil end
  -- doConfigure time, recorded under either commissioning policy.
  local policy = state.last_commissioning_policy
  local paired = type(policy) == "table" and policy.at
  if type(paired) ~= "number" or paired > checkin then paired = nil end
  if last and not (paired and last < paired) then
    return "no open/close or action for " .. hours(last, checkin)
      .. (paired and ("; paired " .. hours(paired, checkin) .. " ago") or "")
  end
  if paired then
    return "no open/close or action since pairing " .. hours(paired, checkin) .. " ago"
  end
  return "no open/close or action recorded"
end

function M.observe_observation(state, observation, now)
  if observation and observation.report == true
      and (observation.kind == "contact" or observation.kind == "action") then
    state.application_report_at = state.application_report_at or {}
    state.application_report_at[observation.kind] = now
    state.last_application_event = {
      at = now,
      kind = observation.kind,
      value = observation.value
    }
  end
  if observation and observation.kind == "resetRequest" and observation.matched then
    state.reset_request_count = (state.reset_request_count or 0) + 1
    -- Keep only two distinct arrival times, not a purported periodicity.
    -- Multiple matching records in the same frame share a timestamp.
    if type(now)=="number" and now==now and now>=0 and now<math.huge then
      local last=state.last_reset_request_at
      if type(last)=="number" and last>=0 and last<now then
        state.previous_reset_request_at=last
      elseif last~=now then
        -- Clock rollback/unknown old time: no valid interval across it.
        state.previous_reset_request_at=nil
      end
      state.last_reset_request_at=now
    end
  end
end

-- Distinguish accepted wire classification from mode authorization and actual
-- primary capability submission (not UI/cloud delivery). Legacy snapshots
-- keep last_application_event as classified-report evidence only.
function M.observe_projection(state, observation, emissions, submitted, now)
  if not observation or observation.report ~= true
      or (observation.kind ~= "contact" and observation.kind ~= "action") then return end
  local authorized = false
  for _, item in ipairs(emissions or {}) do
    if item.kind == observation.kind then authorized = true end
  end
  local outcome = not authorized and "suppressed" or
    (submitted and submitted[observation.kind] == true and "submitted" or "emit_failed")
  state.last_projection = { at = now, kind = observation.kind, value = observation.value, outcome = outcome }
  if outcome == "submitted" then
    state.last_emitted_event = copy(state.last_projection)
  end
end

function M.has_application_report(state, target)
  return (state.application_report_at and state.application_report_at[target] ~= nil)
    or (state.last_application_event and state.last_application_event.kind == target)
    or false
end

function M.observe_write(state, tx, now, status)
  state.last_write = {
    at = now,
    name = tx.name,
    value = tx.value,
    revision = tx.revision,
    attempt = tx.attempt,
    endpoint = tx.endpoint,
    cluster = tx.cluster,
    manufacturer = tx.manufacturer,
    attribute = tx.attr,
    sequence_hint = tx.seq,
    matching_response_count = 0,
    unmatched_same_signature_count = 0,
    status = status or "reserved"
  }
end

function M.observe_timeout(state, tx, now, status)
  local last = state.last_write
  if last and last.name == tx.name and last.revision == tx.revision
      and last.attempt == tx.attempt then
    last.status = status or "timeout"
    last.timeout_at = now
  end
end

function M.observe_response(state, response, status, tx)
  local request_sequence_hint = tx and tx.seq or nil
  local sequence_hint_match
  if type(request_sequence_hint) == "number" and type(response.sequence) == "number" then
    sequence_hint_match = request_sequence_hint == response.sequence
  end
  local response_at = state.last_message and state.last_message.at
  state.last_response = {
    at = response_at,
    command = response.command,
    zcl_status = response.status or (response.records and response.records[1]
      and response.records[1].status),
    result = status,
    matched = tx ~= nil,
    manufacturer_unflagged = response.manufacturer == false,
    response_sequence = response.sequence,
    request_sequence_hint = request_sequence_hint,
    sequence_hint_match = sequence_hint_match
  }
  local last = state.last_write
  if tx and last and last.name == tx.name and last.revision == tx.revision
      and last.attempt == tx.attempt then
    last.response_at = response_at
    if type(response_at) == "number" and type(tx.sent_at) == "number" then
      last.response_delay_seconds = response_at - tx.sent_at
    end
    last.result = status
    last.status = status
    last.response_sequence = response.sequence
    last.matching_response_count = (last.matching_response_count or 0) + 1
  elseif not tx and last and response.endpoint == last.endpoint
      and response.cluster == last.cluster
      and (response.manufacturer == last.manufacturer or response.manufacturer == false)
      and type(response_at) == "number" and type(last.at) == "number"
      and response_at >= last.at and response_at <= last.at + configuration.RESPONSE_TIMEOUT
        + configuration.LATE_GUARD then
    -- It cannot be attributed to an earlier transaction with certainty, but
    -- it is an unmatched response on the last write's signature and should
    -- remain visible during the duplicate/late-response observation window.
    last.unmatched_same_signature_count =
      (last.unmatched_same_signature_count or 0) + 1
  end
end

function M.observe_bind_response(state, sequence, status, now, matched)
  state.last_bind_response = {
    at = now, sequence = sequence, status = status, matched = matched == true
  }
end

function M.observe_reporting_response(state, response, result, matched)
  local status = response.global_status
  local attribute
  if type(response.records) == "table" and response.records[1] then
    status = response.records[1].status
    attribute = response.records[1].attribute
  end
  state.last_reporting_response = {
    at = state.last_message and state.last_message.at,
    endpoint = response.endpoint,
    cluster = response.cluster,
    attribute = attribute,
    status = status,
    result = result,
    matched = matched == true,
    sequence = response.sequence,
    manufacturer = response.manufacturer
  }
end

local function firmware_key(attribute, dtype, value, status)
  if status ~= 0 then return nil end
  local numeric = {
    [0x0001] = "application_version",
    [0x0002] = "stack_version",
    [0x0003] = "hardware_version"
  }
  local strings = {
    [0x0004] = "manufacturer_name",
    [0x0005] = "model_identifier",
    [0x0006] = "date_code",
    [0x4000] = "software_build_id"
  }
  local key = numeric[attribute]
  if key and dtype == 0x20 and type(value) == "number"
      and math.tointeger(value) ~= nil and value >= 0 and value <= 255 then
    return key
  end
  key = strings[attribute]
  if key and dtype == 0x42 and type(value) == "string" and #value <= 64
      and value:find("%S") and not value:find("%c") and utf8.len(value) then
    return key
  end
end

function M.observe_firmware(state, attribute, dtype, value, status)
  local key = firmware_key(attribute, dtype, value, status)
  if not key then return false end
  state.firmware = state.firmware or {}
  state.firmware[key] = value
  return true
end

-- One Basic identity read per doConfigure, while a newly joined sleepy device
-- is still polling. 0x0001 is excluded so the explicit Basic connectivity
-- probe (which reads 0x0001) can never be satisfied by this read's response.
M.IDENTITY_ATTRIBUTES = { 0x4000, 0x0006, 0x0002, 0x0003 }
M.IDENTITY_GUARD = 30
M.IDENTITY_RESPONSE_WINDOW = 130
local IDENTITY_LABELS = {
  [0x4000] = "SW build", [0x0006] = "date", [0x0002] = "stack", [0x0003] = "HW"
}

local function identity_key(attribute) return string.format("%04X", attribute) end

-- Returns true when a new read may be sent now; a duplicate lifecycle event
-- inside the guard sends nothing.
function M.identity_read_due(state, now)
  local read = state.identity_read
  return type(now) == "number" and now >= 0 and now < math.huge
    and not (type(read) == "table" and type(read.at) == "number"
      and now >= read.at and now - read.at < M.IDENTITY_GUARD)
end

function M.begin_identity_read(state, now, outcome)
  local previous = type(state.identity_read) == "table" and state.identity_read or {}
  state.identity_read = { at = now, outcome = outcome, count = (previous.count or 0) + 1 }
  return state.identity_read
end

-- The hub may also read Basic. Record what was observed in the window
-- without claiming that our request caused it. Never borrow a cached value.
function M.observe_identity_record(state, record, now)
  local read = state.identity_read
  if type(read) ~= "table" or read.outcome ~= "submitted"
      or type(read.at) ~= "number" or type(now) ~= "number" or now ~= now
      or now < read.at or now - read.at > M.IDENTITY_RESPONSE_WINDOW
      or type(record) ~= "table" or record.cluster ~= 0x0000 or record.command ~= 0x01
      or record.endpoint ~= 1 or record.direction ~= "server_to_client"
      or record.manufacturer ~= false or not IDENTITY_LABELS[record.attribute]
      or type(record.status) ~= "number" or math.tointeger(record.status) == nil
      or record.status < 0 or record.status > 255 then return false end
  read.statuses = type(read.statuses) == "table" and read.statuses or {}
  read.values = type(read.values) == "table" and read.values or {}
  local key = identity_key(record.attribute)
  read.statuses[key] = record.status
  read.values[key] = firmware_key(record.attribute, record.dtype, record.value, record.status)
    and record.value or nil
  read.response_at = now
  return true, read.values[key]
end

function M.describe_identity_read(state, stamp)
  local read = state.identity_read
  if type(read) ~= "table" then return nil end
  stamp = stamp or tostring
  local text = string.format("ID read #%s %s @%s", tostring(read.count or "?"),
    tostring(read.outcome or "?"), stamp(read.at))
  if type(read.statuses) ~= "table" then
    if read.outcome == "submitted" then text = text .. ", no response observed" end
    return text
  end
  local values = read.values or {}
  local parts = {}
  for _, attribute in ipairs(M.IDENTITY_ATTRIBUTES) do
    local status = read.statuses[identity_key(attribute)]
    local value = values[identity_key(attribute)]
    local shown
    if status == 0 and value ~= nil then shown = tostring(value)
    elseif status == 0 then shown = "invalid"
    elseif status ~= nil then shown = string.format("ZCL 0x%02X", status)
    else shown = "-" end
    parts[#parts + 1] = IDENTITY_LABELS[attribute] .. "=" .. shown
  end
  return text .. ", last observed @" .. stamp(read.response_at) .. " | " .. table.concat(parts, " ")
end

-- Diagnostic rendering deliberately excludes raw bytes. Only already-decoded
-- scalar values are shown; strings and all other opaque payloads show length.
function M.format_tlv_records(records)
  local lines = {}
  for _, record in ipairs(records or {}) do
    local value
    if record.dtype == 0xF0 or record.dtype == 0xF1 then
      value = "<redacted>"
    elseif record.null then
      value = "<null>"
    elseif record.invalid then
      value = "<invalid>"
    elseif type(record.value) == "number" or type(record.value) == "boolean" then
      value = tostring(record.value)
    else
      value = string.format("<opaque:%d bytes>", record.length or 0)
    end
    lines[#lines + 1] = string.format("tag=%02X type=%02X length=%d value=%s",
      record.tag or 0, record.dtype or 0, record.length or 0, value)
  end
  return table.concat(lines, "\n")
end

-- Opt-in logcat diagnostics contain protocol metadata only. Never include a
-- raw message, decoded scalar/string value, identifier or opaque TLV payload.
local function hex(value, width)
  if type(value) ~= "number" or math.tointeger(value) == nil or value < 0
      or value > 0xFFFF then return "unknown" end
  return string.format("0x%0" .. width .. "X", value)
end

function M.verbose_message(meta, count)
  local manufacturer = meta.manufacturer == false and "absent" or hex(meta.manufacturer, 4)
  return string.format("P100 diagnostic frame: ep=%s cluster=%s command=%s sequence=%s manufacturer=%s records=%d",
    hex(meta.endpoint, 2), hex(meta.cluster, 4), hex(meta.command, 2),
    hex(meta.sequence, 2), manufacturer, count)
end

function M.verbose_record(record, observation)
  local line = string.format("P100 diagnostic record: attribute=%s type=%s status=%s class=%s",
    hex(record.attribute, 4), hex(record.dtype, 2), hex(record.status, 2), observation.kind)
  if observation.kind == "telemetry" then
    local tlvs = observation.telemetry.records or {}
    local tags = {}
    for i = 1, math.min(#tlvs, M.VERBOSE_RECORD_LIMIT) do
      local item = tlvs[i]
      tags[#tags + 1] = hex(item.tag, 2) .. "/" .. hex(item.dtype, 2)
    end
    line = line .. "; TLV tag/type=" .. table.concat(tags, ",")
      .. "; total=" .. tostring(#tlvs)
  end
  return line
end

function M.summary(state)
  return {
    message_count = state.message_count,
    last_message = copy(state.last_message),
    last_record = copy(state.last_record),
    last_response = copy(state.last_response),
    last_write = copy(state.last_write),
    last_reporting_response = copy(state.last_reporting_response),
    last_bind_response = copy(state.last_bind_response),
    mode_read = copy(state.mode_read),
    reset_experiment = copy(state.reset_experiment),
    acceleration = copy(state.acceleration),
    last_telemetry = copy(state.last_telemetry),
    last_telemetry_report_at = state.last_telemetry_report_at,
    last_application_event = copy(state.last_application_event),
    application_report_at = copy(state.application_report_at),
    last_application_report_at = state.last_application_report_at,
    firmware = copy(state.firmware),
    reset_request_count = state.reset_request_count or 0,
    last_reset_request_at = state.last_reset_request_at,
    previous_reset_request_at = state.previous_reset_request_at,
    clock_deferred_frames = state.clock_deferred_frames or 0,
    experimental_report_wake_count = state.experimental_report_wake_count or 0,
    join_reporting = copy(state.join_reporting),
    unhandled_message_count = state.unhandled_message_count or 0,
    unhandled_cluster_command_counts = copy(state.unhandled_cluster_command_counts),
    last_unhandled_message = copy(state.last_unhandled_message),
    last_projection = copy(state.last_projection),
    last_emitted_event = copy(state.last_emitted_event),
    last_time_request = copy(state.last_time_request),
    time_request_count = state.time_request_count or 0,
    last_commissioning_policy = copy(state.last_commissioning_policy),
    identity_read = copy(state.identity_read)
  }
end

return M
