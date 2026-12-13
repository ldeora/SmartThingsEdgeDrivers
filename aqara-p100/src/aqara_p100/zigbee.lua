-- SmartThings Edge SDK boundary. Pure protocol semantics remain in events/engine.
-- Incoming global messages are normalized from the actual SDK ZCL objects.
local cluster_base = require "st.zigbee.cluster_base"
local data_types = require "st.zigbee.data_types"
local cosock = require "cosock"
local log = require "log"

local constants = require "aqara_p100.constants"
local engine = require "aqara_p100.engine"
local lifecycle = require "aqara_p100.lifecycle"
local diagnostics = require "aqara_p100.diagnostics"
local settings = require "aqara_p100.settings"
local event_adapter = require "aqara_p100.event_adapter"

local M = {}
local socket = cosock.socket

local function scalar(value)
  for _ = 1, 3 do
    if type(value) == "table" and value.value ~= nil then
      value = value.value
    else
      break
    end
  end
  return value
end

local function zcl_parts(zb_rx)
  local envelope = type(zb_rx) == "table" and zb_rx.body or nil
  local header = (type(zb_rx) == "table" and zb_rx.zcl_header)
      or (type(envelope) == "table" and envelope.zcl_header)
  local body = type(envelope) == "table" and (envelope.zcl_body or envelope) or nil
  return header, body
end

local function message_meta(zb_rx)
  local address = type(zb_rx) == "table" and zb_rx.address_header or nil
  local zcl_header = zcl_parts(zb_rx)
  if type(address) ~= "table" or type(zcl_header) ~= "table" then return nil end

  local frame_ctrl = zcl_header.frame_ctrl
  local manufacturer
  local manufacturer_flag
  if type(frame_ctrl) == "table" and type(frame_ctrl.is_mfg_specific_set) == "function" then
    if frame_ctrl:is_mfg_specific_set() then
      manufacturer_flag = true
      manufacturer = scalar(zcl_header.mfg_code)
    else
      manufacturer_flag = false
      manufacturer = false
    end
  end

  local direction
  if type(frame_ctrl) == "table" and type(frame_ctrl.get_direction) == "function" then
    -- APIv22 returns the masked bit value (0x00 or 0x08), not a Boolean/1.
    local direction_value = scalar(frame_ctrl:get_direction())
    if type(direction_value) == "number" then
      direction = direction_value ~= 0 and "server_to_client" or "client_to_server"
    end
  end

  local meta = {
    endpoint = scalar(address.src_endpoint),
    cluster = scalar(address.cluster),
    command = scalar(zcl_header.cmd),
    sequence = scalar(zcl_header.seqno),
    direction = direction,
    manufacturer = manufacturer,
    manufacturer_flag = manufacturer_flag
  }
  if type(meta.endpoint) ~= "number" or type(meta.cluster) ~= "number"
      or type(meta.command) ~= "number" or type(meta.sequence) ~= "number"
      or meta.direction == nil then return nil end
  return meta
end

local function normalize_attribute(meta, command, record)
  if type(record) ~= "table" then return nil end
  local status = 0
  if command == constants.COMMAND.READ_ATTRIBUTES_RESPONSE then
    -- Missing status is not success; the classifier requires an explicit
    -- successful Read Attributes Response record before using its value.
    status = scalar(record.status)
  end
  local value
  if status == 0 then value = scalar(record.data) end
  return {
    endpoint = meta.endpoint,
    cluster = meta.cluster,
    command = command,
    attribute = scalar(record.attr_id),
    dtype = scalar(record.data_type),
    value = value,
    status = status,
    direction = meta.direction,
    manufacturer = meta.manufacturer
  }
end

function M.normalize_response(zb_rx)
  local meta = message_meta(zb_rx)
  local _, body = zcl_parts(zb_rx)
  if not meta or type(body) ~= "table" then return nil, "missing ZCL metadata" end

  if meta.command == constants.COMMAND.WRITE_ATTRIBUTES_RESPONSE then
    local records = {}
    local global_status = scalar(body.global_status)
    if global_status ~= nil then
      records[1] = { status = global_status }
    elseif type(body.attr_records) == "table" then
      for _, record in ipairs(body.attr_records) do
        records[#records + 1] = {
          status = scalar(record.status),
          attribute = scalar(record.attr_id)
        }
      end
    end
    return {
      endpoint = meta.endpoint,
      cluster = meta.cluster,
      manufacturer = meta.manufacturer,
      sequence = meta.sequence,
      direction = meta.direction,
      command = meta.command,
      records = records
    }
  elseif meta.command == constants.COMMAND.DEFAULT_RESPONSE then
    return {
      endpoint = meta.endpoint,
      cluster = meta.cluster,
      manufacturer = meta.manufacturer,
      sequence = meta.sequence,
      direction = meta.direction,
      command = meta.command,
      original_command = scalar(body.cmd),
      status = scalar(body.status)
    }
  end
  return nil, "not a configuration response"
end

local function handle_attribute_message(device, runtime, zb_rx, meta, body, now)
  local records = type(body.attr_records) == "table" and body.attr_records or {}
  diagnostics.observe_message(runtime.diagnostics, meta, now, #records)
  local wake_eligible = false

  for _, sdk_record in ipairs(records) do
    local record = normalize_attribute(meta, meta.command, sdk_record)
    if record and record.attribute ~= nil then
      local emissions, observation, eligible = engine.ingest(runtime.engine, record, false)
      event_adapter.emit_observations(device, emissions)
      diagnostics.observe_record(runtime.diagnostics, meta, record.attribute,
        record.dtype, record.status, observation)
      diagnostics.observe_observation(runtime.diagnostics, observation, now)
      if observation.kind == "telemetry" then
        diagnostics.observe_telemetry(runtime.diagnostics, observation.telemetry, now, observation.report)
      end
      if eligible then diagnostics.observe_valid_application(runtime.diagnostics, now) end
      if meta.cluster == 0x0000 then
        diagnostics.observe_firmware(runtime.diagnostics, record.attribute,
          record.dtype, record.value, record.status)
      end
      wake_eligible = wake_eligible or eligible
    end
  end

  if wake_eligible then
    local opened = engine.wake(runtime.engine, now)
    if not opened then
      runtime.diagnostics.clock_deferred_frames =
        (runtime.diagnostics.clock_deferred_frames or 0) + 1
    elseif constants.WRITE_SENDER_ENABLED then
      -- Only eligible unsolicited application traffic opens a send opportunity.
      -- Preference changes, reads, and write responses never trigger a write.
      M.send_pending(device, runtime, now)
    end
  end
  event_adapter.publish_mode(device, runtime.engine)
  event_adapter.publish_configuration(device, runtime.engine, constants.WRITE_SENDER_ENABLED)
  event_adapter.publish_diagnostics(device, runtime.diagnostics)
  lifecycle.persist(device, runtime)
end

function M.handle_global(driver, device, zb_rx, expected_command)
  local meta = message_meta(zb_rx)
  local _, body = zcl_parts(zb_rx)
  if not meta or meta.command ~= expected_command or type(body) ~= "table" then return end

  local now = socket.gettime()
  local runtime = lifecycle.get_state(device)
  if meta.command == constants.COMMAND.REPORT_ATTRIBUTES
      or meta.command == constants.COMMAND.READ_ATTRIBUTES_RESPONSE then
    handle_attribute_message(device, runtime, zb_rx, meta, body, now)
  elseif meta.command == constants.COMMAND.WRITE_ATTRIBUTES_RESPONSE
      or meta.command == constants.COMMAND.DEFAULT_RESPONSE then
    diagnostics.observe_message(runtime.diagnostics, meta, now, 0)
    local response, reason = M.normalize_response(zb_rx)
    if response then
      local tx, status = engine.response(runtime.engine, response, now)
      diagnostics.observe_response(runtime.diagnostics, response, status, tx)
      if tx then
        local elapsed = tx.sent_at and (now - tx.sent_at) or nil
        log.info(string.format(
          "Aqara P100 setting response: name=%s attempt=%s result=%s elapsed=%s response_sequence=%s",
          tostring(tx.name), tostring(tx.attempt), tostring(status),
          elapsed and string.format("%.3f", elapsed) or "unknown",
          tostring(response.sequence)))
      end
    else
      runtime.diagnostics.last_response_issue = reason
    end
    event_adapter.publish_mode(device, runtime.engine)
    event_adapter.publish_configuration(device, runtime.engine, constants.WRITE_SENDER_ENABLED)
    event_adapter.publish_diagnostics(device, runtime.diagnostics)
    lifecycle.persist(device, runtime)
  end
end

local sdk_types = {
  [0x10] = data_types.Boolean,
  [0x20] = data_types.Uint8,
  [0x21] = data_types.Uint16,
  [0x23] = data_types.Uint32
}

-- Construct only; the caller must reserve and persist the transaction before
-- device:send(). This helper never sends anything itself.
function M.build_write(device, setting)
  if type(setting) ~= "table" then return nil, "invalid setting candidate" end
  local canonical, reason = settings.encode(setting.name, setting.value)
  if not canonical then return nil, reason end
  if setting.endpoint ~= canonical.endpoint or setting.cluster ~= canonical.cluster
      or setting.manufacturer ~= canonical.manufacturer or setting.attr ~= canonical.attr
      or setting.dtype ~= canonical.dtype or setting.value ~= canonical.value then
    return nil, "non-canonical setting candidate"
  end
  local sdk_type = sdk_types[canonical.dtype]
  if not sdk_type then return nil, "unsupported setting wire type" end
  local message = cluster_base.write_manufacturer_specific_attribute(
    device, setting.cluster, setting.attr, setting.manufacturer, sdk_type, setting.value)
  if type(message.to_endpoint) == "function" then
    message:to_endpoint(setting.endpoint)
  end
  return message
end

function M.build_read(device, cluster, attribute, manufacturer, endpoint)
  local message = cluster_base.read_manufacturer_specific_attribute(
    device, cluster, attribute, manufacturer)
  if endpoint and type(message.to_endpoint) == "function" then
    message:to_endpoint(endpoint)
  end
  return message
end

function M.sequence(message)
  local header = message and (message.zcl_header
      or (message.body and message.body.zcl_header))
  return header and scalar(header.seqno) or nil
end

-- One bounded send from one eligible wake opportunity. The production gate is
-- intentionally closed until physical duplicate/late-response qualification.
-- A reservation and its response guard are persisted before device:send().
function M.send_pending(device, runtime, now)
  if constants.WRITE_SENDER_ENABLED ~= true then return nil, "writes disabled" end
  if not (device.thread and type(device.thread.call_with_delay) == "function") then
    return nil, "timeout timer unavailable"
  end

  local item, reason = engine.next(runtime.engine, now)
  if not item then return nil, reason end
  local message, build_error = M.build_write(device, item)
  if not message then
    log.warn("Aqara P100 setting frame construction failed: " .. tostring(build_error))
    return nil, build_error
  end

  local before_engine = engine.snapshot(runtime.engine)
  local before_diagnostics = diagnostics.snapshot(runtime.diagnostics)
  local previous_persisted = device:get_field(constants.FIELD.PERSISTED)
  local tx, reserve_error = engine.reserve(runtime.engine, item, M.sequence(message), now)
  if not tx then return nil, reserve_error end
  diagnostics.observe_write(runtime.diagnostics, tx, now, "reserved")

  local persisted, persist_error = pcall(lifecycle.persist, device, runtime)
  if not persisted then
    -- No radio send has occurred. Restore the in-memory and, where possible,
    -- persisted pre-reservation snapshot.
    runtime.engine = engine.new(before_engine)
    runtime.diagnostics = diagnostics.new(before_diagnostics)
    local restored = pcall(lifecycle.persist, device, runtime)
    if not restored then
      pcall(function()
        device:set_field(constants.FIELD.PERSISTED, previous_persisted, { persist = true })
        device:set_field(constants.FIELD.RUNTIME, runtime)
      end)
    end
    log.warn("Aqara P100 setting write not sent; reservation persistence failed: "
      .. tostring(persist_error))
    return nil, "reservation persistence failed"
  end

  local scheduled, schedule_error = pcall(function()
    device.thread:call_with_delay(engine.RESPONSE_TIMEOUT, function()
      local callback_now = socket.gettime()
      local current = lifecycle.get_state(device)
      local expired, expire_reason = engine.expire(current.engine, callback_now, tx)
      if expired or expire_reason == "clock rollback" then
        diagnostics.observe_timeout(current.diagnostics, tx, callback_now,
          expired and "timeout" or "clock rollback")
        event_adapter.publish_configuration(
          device, current.engine, constants.WRITE_SENDER_ENABLED)
        local saved, save_error = pcall(lifecycle.persist, device, current)
        if not saved then
          log.warn("Aqara P100 timeout persistence failed: " .. tostring(save_error))
        end
        if expired then
          log.warn(string.format(
            "Aqara P100 setting write timed out: name=%s attempt=%s",
            tostring(expired.name), tostring(expired.attempt)))
        else
          log.warn("Aqara P100 outstanding write settled after a wall-clock rollback")
        end
      end
    end)
  end)
  if not scheduled then
    runtime.engine = engine.new(before_engine)
    runtime.diagnostics = diagnostics.new(before_diagnostics)
    local restored, restore_error = pcall(lifecycle.persist, device, runtime)
    if not restored then
      log.warn("Aqara P100 timer-failure rollback persistence failed: "
        .. tostring(restore_error))
    end
    log.warn("Aqara P100 setting write not sent; timeout scheduling failed: "
      .. tostring(schedule_error))
    return nil, "timeout timer unavailable"
  end

  local sent, send_error = pcall(function() device:send(message) end)
  if not sent then
    engine.send_failed(runtime.engine, tx, now)
    diagnostics.observe_write(runtime.diagnostics, tx, now, "local send uncertain")
    event_adapter.publish_configuration(
      device, runtime.engine, constants.WRITE_SENDER_ENABLED)
    local saved, save_error = pcall(lifecycle.persist, device, runtime)
    if not saved then
      log.warn("Aqara P100 local-send failure persistence failed: " .. tostring(save_error))
    end
    log.warn("Aqara P100 setting send is uncertain: " .. tostring(send_error))
    return nil, "local send uncertain"
  end

  diagnostics.observe_write(runtime.diagnostics, tx, now, "sent")
  event_adapter.publish_configuration(device, runtime.engine, constants.WRITE_SENDER_ENABLED)
  local saved, save_error = pcall(lifecycle.persist, device, runtime)
  if not saved then
    log.warn("Aqara P100 post-send diagnostic persistence failed: " .. tostring(save_error))
  end
  log.info(string.format(
    "Aqara P100 setting write sent: name=%s attempt=%s at=%.3f sequence_hint=%s",
    tostring(tx.name), tostring(tx.attempt), now, tostring(tx.seq)))
  return tx, "sent"
end

M.message_meta = message_meta
M.normalize_attribute = normalize_attribute
return M
