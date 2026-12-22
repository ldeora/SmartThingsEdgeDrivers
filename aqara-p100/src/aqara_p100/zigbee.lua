-- SmartThings Edge SDK boundary. Pure protocol semantics remain in events/engine.
-- Incoming global messages are normalized from the actual SDK ZCL objects.
local cluster_base = require "st.zigbee.cluster_base"
local device_management = require "st.zigbee.device_management"
local zdo_messages = require "st.zigbee.zdo"
local data_types = require "st.zigbee.data_types"
local cosock = require "cosock"
local log = require "log"

local constants = require "aqara_p100.constants"
local engine = require "aqara_p100.engine"
local lifecycle = require "aqara_p100.lifecycle"
local diagnostics = require "aqara_p100.diagnostics"
local settings = require "aqara_p100.settings"
local reporting_experiment = require "aqara_p100.reporting_experiment"
local join_reporting = require "aqara_p100.join_reporting"
local event_adapter = require "aqara_p100.event_adapter"
local mode_read = require "aqara_p100.mode_read"
local acceleration = require "aqara_p100.acceleration"
local reset_experiment = require "aqara_p100.reset_experiment"
local time_service = require "aqara_p100.time_service"
local report_events = require "aqara_p100.events"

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

function M.normalize_reporting_response(zb_rx)
  local meta = message_meta(zb_rx)
  local _, body = zcl_parts(zb_rx)
  if not meta or meta.command ~= constants.COMMAND.CONFIGURE_REPORTING_RESPONSE
      or type(body) ~= "table" then
    return nil, "missing Configure Reporting response"
  end
  local records = {}
  for _, record in ipairs(type(body.config_records) == "table" and body.config_records or {}) do
    records[#records + 1] = {
      status = scalar(record.status),
      direction = scalar(record.direction),
      attribute = scalar(record.attr_id)
    }
  end
  return {
    endpoint = meta.endpoint,
    cluster = meta.cluster,
    manufacturer = meta.manufacturer,
    sequence = meta.sequence,
    direction = meta.direction,
    command = meta.command,
    global_status = scalar(body.global_status),
    records = records
  }
end

function M.build_reporting_experiment(device, hub_eui, target_name, bind_sequence)
  local target = reporting_experiment.target(target_name)
  if not target then return nil, "unsupported H34 target" end
  if type(hub_eui) ~= "string" or #hub_eui == 0 then
    return nil, "hub Zigbee EUI unavailable"
  end
  local bind = device_management.build_bind_request(
    device, target.cluster, hub_eui, constants.ENDPOINT)
  if bind_sequence ~= nil then
    if type(bind_sequence) ~= "number" or math.tointeger(bind_sequence) == nil
        or bind_sequence < 0 or bind_sequence > 0xFF then
      return nil, "invalid ZDO Bind sequence"
    end
    bind.body.zdo_header = zdo_messages.ZdoHeader(bind_sequence)
  end
  local configure = cluster_base.configure_reporting(
    device, data_types.ClusterId(target.cluster), target.attribute, target.data_type,
    0, 0, target.reportable_change)
  if type(configure.to_endpoint) == "function" then
    configure:to_endpoint(constants.ENDPOINT)
  end
  return { bind = bind, configure = configure, target = target }
end

local function zdo_sequence(message)
  local envelope = type(message) == "table" and message.body or nil
  local header = type(envelope) == "table" and envelope.zdo_header or nil
  return header and scalar(header.seqno) or nil
end

M.zdo_sequence = zdo_sequence

function M.handle_bind_response(driver, device, zb_rx)
  local envelope = type(zb_rx) == "table" and zb_rx.body or nil
  local body = type(envelope) == "table" and envelope.zdo_body or nil
  local status = body and scalar(body.status)
  if type(status) ~= "number" then return end
  local runtime = lifecycle.get_state(device)
  local now, sequence = socket.gettime(), zdo_sequence(zb_rx)
  local pairing_match, target, pairing_result = join_reporting.match_bind(
    runtime.join_reporting, sequence, status, now)
  if pairing_match then
    diagnostics.observe_join_reporting(runtime.diagnostics, target, "bind",
      pairing_result, now, status)
    diagnostics.observe_bind_response(runtime.diagnostics, sequence, status, now, true)
    log.info(string.format("Aqara P100 pairing Bind response: target=%s status=0x%02X sequence=%s",
      target, status, tostring(sequence)))
  elseif pairing_result == "ambiguous Bind sequence"
      or pairing_result == "duplicate pairing Bind response" then
    -- Do not let an ambiguous or duplicate pairing response settle H34.
    diagnostics.observe_bind_response(runtime.diagnostics, sequence, status, now, false)
    log.warn("Aqara P100 pairing Bind response left unmatched: " .. pairing_result)
  else
    local matched = reporting_experiment.bind_response(
      runtime.reporting_experiment, sequence, status, now)
    diagnostics.observe_bind_response(runtime.diagnostics, sequence, status, now, matched)
  end
  event_adapter.publish_configuration(device, runtime.engine,
    runtime.preference_issues, runtime.reporting_experiment)
  event_adapter.publish_diagnostics(device, runtime.diagnostics, "reporting")
  lifecycle.persist(device, runtime)
end

function M.send_reporting_experiment(driver, device, runtime, now)
  if reset_experiment.awaiting(runtime.diagnostics.reset_experiment)
      or reset_experiment.armed(runtime.diagnostics.reset_experiment) then
    return nil, "reset experiment active"
  end
  if mode_read.awaiting(runtime.diagnostics.mode_read) then return nil, "diagnostic read outstanding" end
  local state = runtime.reporting_experiment
  if reporting_experiment.status(state) ~= "queued" then
    return nil, "H34 not queued"
  end
  -- Explicit H34 may be used for unreliable reporting after an initial report.
  local ready, wait_reason = reporting_experiment.ready(state, now)
  if not ready then return nil, wait_reason end
  if engine.outstanding(runtime.engine) then
    return nil, "setting write outstanding"
  end
  if not (device.thread and type(device.thread.call_with_delay) == "function") then
    return nil, "timeout timer unavailable"
  end
  local hub_eui = driver and driver.environment_info
      and driver.environment_info.hub_zigbee_eui
  local built, messages, build_error = pcall(M.build_reporting_experiment,
    device, hub_eui, state.target)
  if not built or not messages then
    state.status = "failed"
    state.last_error = "H34 frame construction failed"
    log.warn("Aqara P100 H34 builder failed: " .. tostring(built and build_error or messages))
    lifecycle.persist(device, runtime)
    event_adapter.publish_configuration(device, runtime.engine, runtime.preference_issues, state)
    return nil, state.last_error
  end

  local before = reporting_experiment.snapshot(state)
  local previous_persisted = device:get_field(constants.FIELD.PERSISTED)
  local token, reserve_error = reporting_experiment.reserve(state, now)
  if not token then return nil, reserve_error end
  state.bind_sequence = zdo_sequence(messages.bind)
  local persisted, persist_error = pcall(lifecycle.persist, device, runtime)
  if not persisted then
    runtime.reporting_experiment = reporting_experiment.new(before)
    pcall(function()
      device:set_field(constants.FIELD.PERSISTED, previous_persisted, { persist = true })
      device:set_field(constants.FIELD.RUNTIME, runtime)
    end)
    log.warn("Aqara P100 H34 not sent; reservation persistence failed: "
      .. tostring(persist_error))
    return nil, "reservation persistence failed"
  end

  local scheduled, schedule_error = pcall(function()
    device.thread:call_with_delay(reporting_experiment.RESPONSE_TIMEOUT, function()
      local callback_now = socket.gettime()
      local current = lifecycle.get_state(device)
      local expired, expire_reason = reporting_experiment.expire(
        current.reporting_experiment, callback_now, token)
      if expired then
        event_adapter.publish_configuration(
          device, current.engine, current.preference_issues, current.reporting_experiment)
        local saved, save_error = pcall(lifecycle.persist, device, current)
        if not saved then
          log.warn("Aqara P100 H34 timeout persistence failed: " .. tostring(save_error))
        end
        log.warn("Aqara P100 H34 reporting experiment ended: "
          .. tostring(expire_reason))
      end
    end)
  end)
  if not scheduled then
    reporting_experiment.rollback_reservation(state, token)
    pcall(lifecycle.persist, device, runtime)
    log.warn("Aqara P100 H34 not sent; timeout scheduling failed: "
      .. tostring(schedule_error))
    return nil, "timeout timer unavailable"
  end

  local bind_ok, bind_error = pcall(device.send, device, messages.bind)
  if not bind_ok or bind_error == false then
    reporting_experiment.mark_uncertain(state, token, now, "bind send: " .. tostring(bind_error))
    pcall(lifecycle.persist, device, runtime)
    event_adapter.publish_configuration(device, runtime.engine, runtime.preference_issues, runtime.reporting_experiment)
    log.warn("Aqara P100 H34 bind send uncertain: " .. tostring(bind_error))
    return nil, "bind send uncertain"
  end

  local configure_ok, configure_error = pcall(device.send, device, messages.configure)
  if not configure_ok or configure_error == false then
    reporting_experiment.mark_uncertain(
      state, token, now, "Configure Reporting send: " .. tostring(configure_error))
    pcall(lifecycle.persist, device, runtime)
    event_adapter.publish_configuration(device, runtime.engine, runtime.preference_issues, runtime.reporting_experiment)
    log.warn("Aqara P100 H34 Configure Reporting send uncertain: "
      .. tostring(configure_error))
    return nil, "Configure Reporting send uncertain"
  end

  reporting_experiment.mark_sent(state, token, now)
  event_adapter.publish_configuration(device, runtime.engine, runtime.preference_issues, runtime.reporting_experiment)
  local saved, save_error = pcall(lifecycle.persist, device, runtime)
  if not saved then
    log.warn("Aqara P100 H34 post-send persistence failed: " .. tostring(save_error))
  end
  log.info(string.format("Aqara P100 H34 sent: target=%s cluster=0x%04X attribute=0x%04X endpoint=1 min=0 max=0x0000",
    tostring(messages.target.name), messages.target.cluster, messages.target.attribute))
  return true, "sent"
end

local send_reset_reply

local function handle_attribute_message(driver, device, runtime, zb_rx, meta, body, now)
  local records = type(body.attr_records) == "table" and body.attr_records or {}
  diagnostics.observe_message(runtime.diagnostics, meta, now, #records)
  local wake_eligible, reset_match, extra_report_wake = false, false, false
  local identity_observed, observed_build = false, nil
  local checkin = false
  reset_experiment.expire(runtime.diagnostics.reset_experiment, now)
  lifecycle.sync_acceleration(device, runtime)
  local verbose = device.preferences and device.preferences.verboseDiagnostics == true
  mode_read.expire(runtime.diagnostics.mode_read, now)
  if verbose then
    log.info(diagnostics.verbose_message(meta, #records))
  end

  for index, sdk_record in ipairs(records) do
    local record = normalize_attribute(meta, meta.command, sdk_record)
    if record and record.attribute ~= nil then
      local previous_mode, previous_source = runtime.engine.mode.mode, runtime.engine.mode.source
      local emissions, observation, eligible = engine.ingest(runtime.engine, record, false)
      local _, submitted = event_adapter.emit_observations(device, emissions)
      diagnostics.observe_projection(runtime.diagnostics, observation, emissions, submitted, now)
      lifecycle.sync_acceleration(device, runtime)
      -- Only a mode-authorized semantic action can be a candidate.
      -- Use the classifier's original report evidence; don't infer from reads.
      local action_allowed = false
      for _, item in ipairs(emissions) do
        if item.kind == "action" then action_allowed = true end
      end
      if action_allowed then
        local state = runtime.diagnostics.acceleration
        local candidate = acceleration.candidate(state, observation)
        if candidate and event_adapter.emit_observations(device,
            { { kind = "acceleration", value = candidate } }) == 1 then
          acceleration.commit(state, candidate, now)
        end
      end
      diagnostics.observe_record(runtime.diagnostics, meta, record.attribute,
        record.dtype, record.status, observation)
      diagnostics.observe_observation(runtime.diagnostics, observation, now)
      if observation.kind == "resetRequest" and observation.matched then reset_match = true end
      if mode_read.response(runtime.diagnostics.mode_read, record, now) then
        mode_read.observe_mode_effect(runtime.diagnostics.mode_read,
          previous_mode, previous_source, runtime.engine.mode)
      end
      if verbose and index <= diagnostics.VERBOSE_RECORD_LIMIT then
        log.info(diagnostics.verbose_record(record, observation))
      end
      if observation.kind == "telemetry" then
        diagnostics.observe_telemetry(runtime.diagnostics, observation.telemetry, now, observation.report)
        checkin = checkin or runtime.diagnostics.last_telemetry_report_at == now
      end
      if eligible then diagnostics.observe_valid_application(runtime.diagnostics, now) end
      if meta.cluster == 0x0000 and meta.endpoint == 1 and meta.direction == "server_to_client"
          and meta.manufacturer == false then
        diagnostics.observe_firmware(runtime.diagnostics, record.attribute,
          record.dtype, record.value, record.status)
        local observed, value = diagnostics.observe_identity_record(runtime.diagnostics, record, now)
        if observed then
          identity_observed = true
          if record.attribute == constants.BASIC_ATTRIBUTE.SOFTWARE_BUILD_ID then
            observed_build = value
          end
        end
      end
      wake_eligible = wake_eligible or eligible
      if device.preferences and device.preferences.experimentalRequestWake == true
          and report_events.experimental_wake_eligible(record, observation) then
        extra_report_wake = true
      end
    end
  end

  if checkin then
    log.info("Aqara P100 check-in: " .. (diagnostics.describe_silence(runtime.diagnostics)
      or "open/close or action reported within the last hour"))
  end
  if extra_report_wake and not wake_eligible
      and not reset_experiment.armed(runtime.diagnostics.reset_experiment) then
    -- Extra evidence is about a possible wake only, never a classified event.
    runtime.diagnostics.experimental_report_wake_count =
      (runtime.diagnostics.experimental_report_wake_count or 0) + 1
    log.info("Aqara P100 experimental unsolicited report wake")
    wake_eligible = true
  end
  if wake_eligible then
    reporting_experiment.expire(runtime.reporting_experiment, now)
    local opened = engine.wake(runtime.engine, now)
    if not opened then
      runtime.diagnostics.clock_deferred_frames =
        (runtime.diagnostics.clock_deferred_frames or 0) + 1
    else
      -- Only explicit H32 replies and explicit setting preferences can use
      -- an application wake. H34 and the 0116 diagnostic read are send-now
      -- commands and are never queued or replayed from this report path.
      if reset_experiment.awaiting(runtime.diagnostics.reset_experiment) then
        -- A reset transaction occupies the live slot.
      elseif reset_match and reset_experiment.armed(runtime.diagnostics.reset_experiment) then
        -- Exact request only: do not queue a response for a later wake.
        local sent, reason = send_reset_reply(device, runtime, now)
        if not sent and reset_experiment.armed(runtime.diagnostics.reset_experiment) then
          runtime.diagnostics.reset_experiment.last_skipped = reason
        end
      elseif mode_read.awaiting(runtime.diagnostics.mode_read) then
        -- An explicit diagnostic read occupies the live slot.
      elseif reporting_experiment.is_busy(runtime.reporting_experiment) then
        -- An explicit H34 transaction occupies the live slot.
      else
        M.send_pending(device, runtime, now)
      end
    end
  end
  -- A setting reservation can start a mode transition during this wake.
  lifecycle.sync_acceleration(device, runtime)
  event_adapter.publish_mode(device, runtime.engine)
  event_adapter.publish_configuration(device, runtime.engine, runtime.preference_issues, runtime.reporting_experiment)
  local source = "report"
  if runtime.diagnostics.mode_read and runtime.diagnostics.mode_read.response_at == now then source = "probe" end
  if reset_match then source = "reset" end
  if identity_observed and source == "report" then source = "identity" end
  event_adapter.publish_diagnostics(device, runtime.diagnostics, source, observed_build)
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
    handle_attribute_message(driver, device, runtime, zb_rx, meta, body, now)
  elseif meta.command == constants.COMMAND.CONFIGURE_REPORTING_RESPONSE then
    diagnostics.observe_message(runtime.diagnostics, meta, now, 0)
    local response, reason = M.normalize_reporting_response(zb_rx)
    if response then
      local pairing_match, target, pairing_status, pairing_result =
        join_reporting.match_reporting_response(runtime.join_reporting, response, now)
      local status, matched
      if pairing_match then
        status = "pairing_" .. tostring(pairing_result)
        matched = true
        diagnostics.observe_join_reporting(runtime.diagnostics, target,
          "configure", pairing_result, now, pairing_status)
        log.info(string.format(
          "Aqara P100 pairing Configure Reporting response: target=%s status=0x%02X",
          target, pairing_status))
      elseif pairing_result then
        -- Duplicate/malformed pairing responses are not eligible to settle H34.
        status = pairing_result
        matched = false
        log.warn("Aqara P100 Configure Reporting response left unmatched: "
          .. tostring(pairing_result))
      else
        local _, h34_status = reporting_experiment.response(
          runtime.reporting_experiment, response, now)
        status = h34_status
        matched = status == "acknowledged" or status == "failed"
      end
      diagnostics.observe_reporting_response(
        runtime.diagnostics, response, status, matched)
    else
      runtime.diagnostics.last_reporting_response_issue = reason
    end
    event_adapter.publish_configuration(device, runtime.engine, runtime.preference_issues, runtime.reporting_experiment)
    event_adapter.publish_diagnostics(device, runtime.diagnostics, "reporting")
    lifecycle.persist(device, runtime)
  elseif meta.command == constants.COMMAND.WRITE_ATTRIBUTES_RESPONSE
      or meta.command == constants.COMMAND.DEFAULT_RESPONSE then
    diagnostics.observe_message(runtime.diagnostics, meta, now, 0)
    local response, reason = M.normalize_response(zb_rx)
    local source = "setting"
    if response then
      if mode_read.default_response(runtime.diagnostics.mode_read, response, now) then
        source = "probe"
        log.info("Aqara P100 connectivity probe Default Response status=" .. tostring(response.status))
      elseif response.cluster == 0 then
        source = "reset"
        -- Basic is not a setting-write signature. Retain the reset outcome
        -- independently, including unexpected/late responses on its signature.
        reset_experiment.observe_response(runtime.diagnostics.reset_experiment, response, now)
      else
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
      end
    else
      runtime.diagnostics.last_response_issue = reason
    end
    event_adapter.publish_mode(device, runtime.engine)
    event_adapter.publish_configuration(device, runtime.engine, runtime.preference_issues, runtime.reporting_experiment)
    event_adapter.publish_diagnostics(device, runtime.diagnostics, source)
    lifecycle.persist(device, runtime)
  end
end

-- The SDK dispatcher invokes this only when no registered handler
-- matches. It is intentionally diagnostic-only: no sensor events, wake
-- accounting, queued work or Zigbee sends.
local function unhandled_meta(zb_rx)
  local meta = message_meta(zb_rx)
  if meta then return meta end
  local address = type(zb_rx) == "table" and zb_rx.address_header or nil
  local header = zcl_parts(zb_rx)
  if type(address) ~= "table" or type(header) ~= "table" then return nil end
  local cluster, command = scalar(address.cluster), scalar(header.cmd)
  if type(cluster) ~= "number" or type(command) ~= "number" then return nil end
  local frame_ctrl = header.frame_ctrl
  local direction = "unknown"
  if type(frame_ctrl) == "table" and type(frame_ctrl.get_direction) == "function" then
    local value = scalar(frame_ctrl:get_direction())
    if type(value) == "number" then
      direction = value ~= 0 and "server_to_client" or "client_to_server"
    end
  end
  local manufacturer, manufacturer_flag
  if type(frame_ctrl) == "table" and type(frame_ctrl.is_mfg_specific_set) == "function" then
    if frame_ctrl:is_mfg_specific_set() then
      manufacturer_flag = true
      manufacturer = scalar(header.mfg_code)
    else
      manufacturer_flag, manufacturer = false, false
    end
  end
  return {
    endpoint = scalar(address.src_endpoint),
    cluster = cluster,
    command = command,
    sequence = scalar(header.seqno),
    direction = direction,
    manufacturer = manufacturer,
    manufacturer_flag = manufacturer_flag
  }
end

function M.handle_unhandled(driver, device, zb_rx)
  local meta = unhandled_meta(zb_rx)
  if not meta then
    log.warn("Aqara P100 unhandled Zigbee message: cluster/command metadata unavailable")
    return
  end
  local now = socket.gettime()
  local runtime = lifecycle.get_state(device)
  local count = diagnostics.observe_unhandled_message(runtime.diagnostics, meta, now)
  if count == 1 or count % 25 == 0 then
    log.info(string.format(
      "Aqara P100 unhandled Zigbee traffic: cluster=0x%04X command=0x%02X direction=%s count=%d",
      meta.cluster, meta.command, tostring(meta.direction), count))
  end
  -- Persist metadata only. Publish Diagnostics on the first occurrence of
  -- each distinct pair so Last report becomes visible; repeated frames do not
  -- cause repeated UI updates. No sensor event, wake opportunity or response.
  lifecycle.persist(device, runtime)
  local verbose = device.preferences and device.preferences.verboseDiagnostics == true
  local last = device:get_field("aqara_p100_unhandled_published_at")
  local due = type(last) ~= "number" or now < last or now - last >= 5
  if count == 1 or (verbose and due) then
    device:set_field("aqara_p100_unhandled_published_at", now)
    local published, publish_error = pcall(
      event_adapter.publish_diagnostics, device, runtime.diagnostics, "unhandled")
    if not published then
      log.warn("Aqara P100 unhandled Diagnostics publication failed: "
        .. tostring(publish_error))
    end
  end
end

-- Incoming device-initiated Time read, not a sensor attribute report. Observe
-- by default; an explicit timezone policy enables a standards-shaped reply.
local function time_request(zb_rx)
  local meta = message_meta(zb_rx)
  local header, body = zcl_parts(zb_rx)
  local address = type(zb_rx) == "table" and zb_rx.address_header
  if not meta or type(address) ~= "table" or type(body) ~= "table" then return nil, {} end
  meta.source_address = scalar(address.src_addr)
  meta.destination_address = scalar(address.dest_addr)
  meta.destination_endpoint = scalar(address.dest_endpoint)
  meta.profile = scalar(address.profile)
  if type(header.frame_ctrl.get_frame_type) == "function" then
    meta.frame_type = scalar(header.frame_ctrl:get_frame_type())
  end
  local ids = {}
  if type(body.attr_ids) == "table" and #body.attr_ids <= time_service.MAX_ATTRIBUTES then
    for _, item in ipairs(body.attr_ids) do
      local id = scalar(item)
      if type(id) ~= "number" then return meta, {} end
      ids[#ids+1] = id
    end
  end
  return meta, ids
end

function M.build_time_response(meta, ids, policy, now)
  if not time_service.valid_request(meta, ids) then return nil end
  local payload = time_service.response_body(ids, policy, now)
  if not payload then return nil end
  local messages = require "st.zigbee.messages"
  local zcl = require "st.zigbee.zcl"
  local buf = require "st.buf"
  local response = require "st.zigbee.zcl.global_commands.read_attribute_response"
  -- Global, server-to-client, disable default response, original TSN.
  local header = zcl.ZclHeader.deserialize(buf.Reader(string.char(0x18, meta.sequence, 0x01)))
  local body = response.ReadAttributeResponse.deserialize(buf.Reader(payload))
  return messages.ZigbeeMessageTx({
    address_header = messages.AddressHeader(meta.destination_address, meta.destination_endpoint,
      meta.source_address, meta.endpoint, meta.profile, 0x000A),
    body = zcl.ZclMessageBody({ zcl_header = header, zcl_body = body })
  })
end

-- Use the civil-time clock for UTC; the transaction clock is also virtualized
-- in SDK tests. Reject an invalid epoch rather than inventing time.
function M.time_now() return os.time() end

function M.handle_time_read(driver, device, zb_rx)
  local meta, ids = time_request(zb_rx)
  local runtime = lifecycle.get_state(device)
  local now = socket.gettime()
  local state = runtime.diagnostics
  local prior = state.last_time_request
  local valid = time_service.valid_request(meta, ids)
  local prefs = device.preferences or {}
  local policy = prefs.timeResponsePolicy
  local replying = policy == "utc" or policy == "centralEurope"
  local outcome = valid and "observed" or "invalid"
  local attrs = {}
  if valid then for _, id in ipairs(ids) do attrs[#attrs+1] = string.format("%04X", id) end end
  local signature = table.concat(attrs, ",")
  state.time_request_count = (state.time_request_count or 0) + 1
  state.last_time_request = { at = now, count = state.time_request_count,
    endpoint = meta and meta.endpoint, sequence = meta and meta.sequence,
    attributes = signature, outcome = outcome, valid = valid }
  local evidence = state.last_time_request
  if valid and replying then
    -- Response gets priority over a setting, even if a pending write exists.
    -- Consume this burst's wake budget; never chain a write after the reply.
    local opened = engine.wake(runtime.engine, now)
    if opened then engine.consume_wake(runtime.engine, now) end
    local duplicate = prior and prior.sequence == meta.sequence and prior.endpoint == meta.endpoint
      and prior.attributes == signature and type(prior.at) == "number"
      and now >= prior.at and now - prior.at < 3 and prior.outcome ~= "observed"
    if duplicate then
      evidence.outcome = "duplicate"
    else
      local clock_ok, civil_now = pcall(M.time_now)
      local valid_clock = clock_ok and time_service.valid_clock(civil_now)
      local ok, tx
      if valid_clock then
        ok, tx = pcall(M.build_time_response, meta, ids, policy, civil_now)
      end
      if not valid_clock then
        evidence.outcome = "invalid_clock"
      elseif ok and tx then
        evidence.outcome = "reserved"
        if pcall(lifecycle.persist, device, runtime) then
          local submitted, result = pcall(device.send, device, tx)
          evidence.outcome = submitted and result ~= false and "submitted" or "send_uncertain"
        else evidence.outcome = "persist_failed" end
      else evidence.outcome = "build_failed" end
    end
  elseif valid and prefs.experimentalRequestWake == true then
    -- A positively identified device-initiated read, not a response or
    -- generic unknown frame. Ordinary setting authorization still applies.
    local opened = engine.wake(runtime.engine, now)
    if opened and not reset_experiment.armed(state.reset_experiment) then
      local sent, reason = M.send_pending(device, runtime, now)
      evidence = runtime.diagnostics.last_time_request
      evidence.outcome = sent and "setting_submitted" or "wake_observed"
      evidence.wake_result = sent and "submitted" or tostring(reason or "no eligible setting")
    end
  end
  log.info(string.format("Aqara P100 Time request #%d attrs=%s outcome=%s",
    evidence.count, signature, evidence.outcome))
  lifecycle.persist(device, runtime)
  event_adapter.publish_configuration(device, runtime.engine, runtime.preference_issues, runtime.reporting_experiment)
  event_adapter.publish_diagnostics(device, runtime.diagnostics, "time")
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

-- Fixed upstream protocol reply; no caller-supplied payload or address.
function M.build_reset_reply(device)
  local message = cluster_base.write_manufacturer_specific_attribute(
    device, 0x0000, 0xFFF0, 0x115F, data_types.OctetString,
    string.char(0xAA,0x10,0x05,0x41,0x47,0x01,0x01,0x10,0x01))
  if not message or type(message.to_endpoint) ~= "function" then return nil end
  message:to_endpoint(1)
  return message
end

local function schedule_reset_expiry(device,state,delay)
  if not (device.thread and type(device.thread.call_with_delay)=="function") then return false end
  local phase=state.status
  local ok,timer=pcall(device.thread.call_with_delay,device.thread,delay,function()
    local current=lifecycle.get_state(device)
    if current.diagnostics.reset_experiment==state and state.status==phase
        and reset_experiment.expire(state,socket.gettime()) then
      lifecycle.persist(device,current)
      event_adapter.publish_diagnostics(device,current.diagnostics)
    end
  end)
  return ok and timer~=false
end

function M.cancel_reset_experiment(device,runtime,now)
  local state=runtime.diagnostics.reset_experiment
  reset_experiment.expire(state,now)
  local cancelled=reset_experiment.cancel(state)
  lifecycle.persist(device,runtime)
  event_adapter.publish_diagnostics(device,runtime.diagnostics)
  return cancelled, cancelled and "cancelled" or "no unsent arm"
end

function M.arm_reset_experiment(device,runtime,now)
  local previous=runtime.diagnostics.reset_experiment
  local state,reason=reset_experiment.arm(previous,now,
    (runtime.diagnostics.reset_request_count or 0)>0)
  if not state then
    lifecycle.persist(device,runtime)
    event_adapter.publish_diagnostics(device,runtime.diagnostics)
    return nil,reason
  end
  runtime.diagnostics.reset_experiment=state
  if not schedule_reset_expiry(device,state,reset_experiment.ARM_TTL) then
    state.status,state.deadline="timer_unavailable",nil
  end
  if not pcall(lifecycle.persist,device,runtime) then
    runtime.diagnostics.reset_experiment=previous
    return nil,"arm persistence failed"
  end
  event_adapter.publish_diagnostics(device,runtime.diagnostics)
  return reset_experiment.armed(state),state.status
end

send_reset_reply = function(device,runtime,now)
  local state=runtime.diagnostics.reset_experiment
  reset_experiment.expire(state,now)
  if not reset_experiment.armed(state) then return nil,"not armed" end
  if engine.outstanding(runtime.engine) or mode_read.awaiting(runtime.diagnostics.mode_read)
      or reporting_experiment.is_busy(runtime.reporting_experiment) then
    return nil,"another transaction active"
  end
  local checkpoint=engine.checkpoint(runtime.engine)
  local used,reason=engine.consume_wake(runtime.engine,now)
  if not used then return nil,reason end
  local built,message=pcall(M.build_reset_reply,device)
  if not built or not message then
    runtime.engine=engine.restore(checkpoint)
    state.status,state.deadline="build_failed",nil
    return nil,state.status
  end
  if not reset_experiment.reserve(state,now,M.sequence(message)) then
    runtime.engine=engine.restore(checkpoint)
    return nil,"reservation rejected"
  end
  if not schedule_reset_expiry(device,state,reset_experiment.RESPONSE_TIMEOUT)
      or not pcall(lifecycle.persist,device,runtime) then
    runtime.engine=engine.restore(checkpoint)
    state.status,state.deadline="reservation_failed",nil
    state.guard_at,state.guard_until=nil,nil
    pcall(lifecycle.persist,device,runtime)
    return nil,state.status
  end
  local ok,result=pcall(device.send,device,message)
  if not ok or result==false then
    state.send_uncertain=true
    pcall(lifecycle.persist,device,runtime)
    return nil,"local send uncertain"
  end
  return true,state.status
end

-- One Basic Read Attributes frame for the firmware identity attributes
-- (software build ID, date code, stack and hardware version). Construct only.
function M.build_identity_read(device)
  local read_attribute = require "st.zigbee.zcl.global_commands.read_attribute"
  local ids = diagnostics.IDENTITY_ATTRIBUTES
  local message = cluster_base.read_attribute(device,
    data_types.ClusterId(0x0000), data_types.AttributeId(ids[1]))
  message.body.zcl_body = read_attribute.ReadAttribute(ids)
  if type(message.to_endpoint) == "function" then message:to_endpoint(1) end
  return message
end

-- Called from doConfigure only, under either commissioning policy. A read
-- changes no sensor setting or reporting configuration; it needs no live
-- transaction slot because its response is only observed, never matched to
-- a write. A duplicate lifecycle event inside the guard sends nothing.
function M.send_identity_read(device, runtime, now)
  local state = runtime.diagnostics
  if not diagnostics.identity_read_due(state, now) then
    return nil, "duplicate inside guard"
  end
  local built, message = pcall(M.build_identity_read, device)
  local outcome
  if not built or not message then
    outcome = "build_failed"
    log.warn("Aqara P100 identity read not built: " .. tostring(message))
  else
    local sent, result = pcall(device.send, device, message)
    outcome = (sent and result ~= false) and "submitted" or "send_uncertain"
  end
  diagnostics.begin_identity_read(state, now, outcome)
  local saved, save_error = pcall(lifecycle.persist, device, runtime)
  if not saved then
    log.warn("Aqara P100 identity read persistence failed: " .. tostring(save_error))
  end
  log.info("Aqara P100 identity read (Basic 4000,0006,0002,0003): " .. outcome)
  return outcome == "submitted", outcome
end

 function M.build_read(device, cluster, attribute, manufacturer, endpoint)
  local message = cluster_base.read_manufacturer_specific_attribute(
    device, cluster, attribute, manufacturer)
  if endpoint and type(message.to_endpoint) == "function" then
    message:to_endpoint(endpoint)
  end
  return message
end

-- One explicit button, with an explicit profile preference selecting the
-- probe. Identify is a fixed five-second command, not calibration.
function M.build_connectivity_probe(device, kind)
  if kind == "mode" then
    return M.build_read(device, 0xFCC0, 0x0116, constants.MANUFACTURER_CODE, 1)
  end
  local clusters = require "st.zigbee.zcl.clusters"
  local message
  if kind == "basic" then
    message = clusters.Basic.attributes.ApplicationVersion:read(device)
  elseif kind == "identify" then
    local identify = clusters.Identify
    local commands = identify.server and identify.server.commands or identify.commands
    message = commands.Identify(device, 5)
  else return nil end
  if not message or type(message.to_endpoint) ~= "function" then return nil end
  message:to_endpoint(1)
  return message
end

-- Expiry callbacks never send radio traffic and cannot expire a newer phase.
local function schedule_read_expiry(device, state, delay)
  if not (device.thread and type(device.thread.call_with_delay) == "function") then return false end
  local id, phase = state.id, state.status
  local ok, timer = pcall(device.thread.call_with_delay, device.thread, delay, function()
    local current = lifecycle.get_state(device)
    if current.diagnostics.mode_read == state
        and mode_read.expire(state, socket.gettime(), id, phase) then
      lifecycle.persist(device, current)
      event_adapter.publish_diagnostics(device, current.diagnostics, "probe")
    end
  end)
  return ok and timer ~= false
end

function M.request_mode_read(device, runtime, now)
  if reset_experiment.awaiting(runtime.diagnostics.reset_experiment)
      or reset_experiment.armed(runtime.diagnostics.reset_experiment) then
    return nil, "reset experiment active"
  end
  if engine.outstanding(runtime.engine)
      or reporting_experiment.is_busy(runtime.reporting_experiment) then
    return nil, "another transaction active"
  end
  local previous = runtime.diagnostics.mode_read
  local preference = device.preferences and device.preferences.connectivityProbe
  local kind = preference == "identify" and "identify"
    or preference == "basic" and "basic" or "mode"
  local state, reason = mode_read.request(previous, now, kind)
  if not state then
    lifecycle.persist(device, runtime)
    event_adapter.publish_diagnostics(device, runtime.diagnostics)
    return nil, reason
  end
  runtime.diagnostics.mode_read = state
  local sent, send_reason = M.send_mode_read(device, runtime, now)
  event_adapter.publish_diagnostics(device, runtime.diagnostics, "probe")
  return sent, send_reason or state.status
end

function M.send_mode_read(device, runtime, now)
  if reset_experiment.awaiting(runtime.diagnostics.reset_experiment)
      or reset_experiment.armed(runtime.diagnostics.reset_experiment) then
    return nil, "reset experiment active"
  end
  local state = runtime.diagnostics.mode_read
  mode_read.expire(state, now)
  if not mode_read.queued(state) then return nil, "no queued diagnostic read" end
  if engine.outstanding(runtime.engine)
      or reporting_experiment.is_busy(runtime.reporting_experiment) then
    return nil, "another transaction active"
  end
  if not (device.thread and type(device.thread.call_with_delay) == "function") then
    state.status, state.deadline = "timer_unavailable", nil
    pcall(lifecycle.persist, device, runtime)
    return nil, state.status
  end

  local built, message = pcall(M.build_connectivity_probe, device, state.kind or "mode")
  if not built or not message then
    state.status, state.deadline = "build_failed", nil
    pcall(lifecycle.persist, device, runtime)
    log.warn("Aqara P100 diagnostic mode read builder failed: " .. tostring(message))
    return nil, state.status
  end

  if not mode_read.reserve(state, now) then
    state.status, state.deadline = "reservation_failed", nil
    pcall(lifecycle.persist, device, runtime)
    return nil, state.status
  end
  if not schedule_read_expiry(device, state, mode_read.RESPONSE_TIMEOUT) then
    state.status, state.deadline = "timer_unavailable", nil
    state.guard_started_at, state.guard_until = nil, nil
    pcall(lifecycle.persist, device, runtime)
    return nil, state.status
  end

  local persisted, persist_error = pcall(lifecycle.persist, device, runtime)
  if not persisted then
    state.status, state.deadline = "reservation_failed", nil
    state.guard_started_at, state.guard_until = nil, nil
    pcall(lifecycle.persist, device, runtime)
    log.warn("Aqara P100 diagnostic mode read not sent; reservation persistence failed: "
      .. tostring(persist_error))
    return nil, state.status
  end

  local sent, send_error = pcall(device.send, device, message)
  if not sent or send_error == false then
    state.send_uncertain = true
    pcall(lifecycle.persist, device, runtime)
    log.warn("Aqara P100 diagnostic mode read send uncertain: " .. tostring(send_error))
    return nil, "local send uncertain"
  end
  log.info("Aqara P100 diagnostic connectivity probe submitted: " .. tostring(state.kind or "mode"))
  return true, state.status
end

function M.sequence(message)
  local header = message and (message.zcl_header
      or (message.body and message.body.zcl_header))
  return header and scalar(header.seqno) or nil
end

-- One bounded send from one eligible wake opportunity. Only explicit,
-- previously changed preferences can create pending intent; preserve defaults
-- never enter this sender. A reservation and response guard are persisted
-- before device:send().
function M.send_pending(device, runtime, now)
  if reset_experiment.awaiting(runtime.diagnostics.reset_experiment) then return nil, "reset reply outstanding" end
  if mode_read.awaiting(runtime.diagnostics.mode_read) then return nil, "diagnostic read outstanding" end
  if reporting_experiment.is_busy(runtime.reporting_experiment) then
    return nil, "H34 experiment active"
  end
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

  local before_engine = engine.checkpoint(runtime.engine)
  local before_diagnostics = diagnostics.snapshot(runtime.diagnostics)
  local previous_persisted = device:get_field(constants.FIELD.PERSISTED)
  local tx, reserve_error = engine.reserve(runtime.engine, item, M.sequence(message), now)
  if not tx then return nil, reserve_error end
  diagnostics.observe_write(runtime.diagnostics, tx, now, "reserved")

  local persisted, persist_error = pcall(lifecycle.persist, device, runtime)
  if not persisted then
    -- No radio send has occurred. Restore the in-memory and, where possible,
    -- persisted pre-reservation snapshot.
    runtime.engine = engine.restore(before_engine)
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
        event_adapter.publish_mode(device, current.engine)
        event_adapter.publish_configuration(
          device, current.engine, current.preference_issues, current.reporting_experiment)
        event_adapter.publish_diagnostics(device, current.diagnostics, "setting")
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
    runtime.engine = engine.restore(before_engine)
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

  local sent, send_error = pcall(device.send, device, message)
  if not sent or send_error == false then
    engine.send_failed(runtime.engine, tx, now)
    diagnostics.observe_write(runtime.diagnostics, tx, now, "local send uncertain")
    event_adapter.publish_configuration(
      device, runtime.engine, runtime.preference_issues, runtime.reporting_experiment)
    local saved, save_error = pcall(lifecycle.persist, device, runtime)
    if not saved then
      log.warn("Aqara P100 local-send failure persistence failed: " .. tostring(save_error))
    end
    log.warn("Aqara P100 setting send is uncertain: " .. tostring(send_error))
    return nil, "local send uncertain"
  end

  diagnostics.observe_write(runtime.diagnostics, tx, now, "sent")
  event_adapter.publish_configuration(device, runtime.engine, runtime.preference_issues, runtime.reporting_experiment)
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
