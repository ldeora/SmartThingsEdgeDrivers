-- Explicit global handlers and capability projections for the Aqara P100.
-- Native reporting is the new default; an explicit commissioning policy
-- enables AD-05 on doConfigure only. Every doConfigure also sends one Basic
-- identity read (firmware build). Init/restart/update remain passive.
local capabilities = require "st.capabilities"
local cosock = require "cosock"
local log = require "log"
local constants = require "aqara_p100.constants"
local lifecycle = require "aqara_p100.lifecycle"
local zigbee = require "aqara_p100.zigbee"
local engine = require "aqara_p100.engine"
local events = require "aqara_p100.event_adapter"
local reporting_experiment = require "aqara_p100.reporting_experiment"
local join_reporting = require "aqara_p100.join_reporting"
local diagnostics = require "aqara_p100.diagnostics"
local reset_experiment = require "aqara_p100.reset_experiment"

local global_handlers = {}
for _, cluster_id in ipairs(constants.CAPTURE_CLUSTERS) do
  global_handlers[cluster_id] = {}
  for _, command_id in ipairs(constants.GLOBAL_COMMANDS) do
    local captured_command = command_id
    global_handlers[cluster_id][captured_command] = function(driver, device, zb_rx)
      zigbee.handle_global(driver, device, zb_rx, captured_command)
    end
  end
end

global_handlers[0x000A] = { [0x00] = zigbee.handle_time_read }
global_handlers[0x0003] = { [0x0B] = function(driver, device, zb_rx)
  zigbee.handle_global(driver, device, zb_rx, 0x0B)
end }

local function confirm_operating_mode(driver, device, command)
  local runtime = lifecycle.get_state(device)
  local selected = command and command.args and command.args.mode
  local mode = selected == "doorWindow" and 3
      or selected == "object" and 5 or nil
  if mode == nil then
    log.warn("Aqara P100 Confirm operating mode rejected: invalid mode")
    events.republish_operating_mode(device, runtime.engine)
    return
  end

  local ok, reason = engine.declare(runtime.engine, mode)
  if not ok then
    log.warn("Aqara P100 Confirm operating mode rejected: " .. tostring(reason))
    events.republish_operating_mode(device, runtime.engine)
    return
  end
  lifecycle.sync_acceleration(device, runtime, true)
  lifecycle.persist(device, runtime)
  -- Re-selecting the same mode is an intentional confirmation event. The
  -- state_change option ensures the app's command selector settles and
  -- downstream observers can distinguish a new confirmation.
  events.publish_mode(device, runtime.engine, true)
  events.publish_configuration(device, runtime.engine, runtime.preference_issues, runtime.reporting_experiment)
  events.publish_diagnostics(device, runtime.diagnostics)
  -- This is local commissioning evidence only. It never writes attribute 0116.
end

local function retry_pending(driver, device, command)
  local runtime = lifecycle.get_state(device)
  local retried, result = engine.retry_pending(runtime.engine)
  if retried then
    lifecycle.persist(device, runtime)
    for _, name in ipairs(result) do
      if name == "deviceMode" then
        events.publish_mode(device, runtime.engine)
        break
      end
    end
    log.info("Aqara P100 explicit retry queued for: " .. table.concat(result, ", "))
  else
    log.info("Aqara P100 retryPending: " .. tostring(result))
  end
  events.publish_configuration(device, runtime.engine, runtime.preference_issues, runtime.reporting_experiment)
end

local function start_reporting_experiment(driver, device, target)
  local runtime = lifecycle.get_state(device)
  -- A historical report does not establish reliable ongoing reporting.
  if engine.outstanding(runtime.engine)
      or (runtime.diagnostics.mode_read
        and runtime.diagnostics.mode_read.status == "awaiting_response")
      or reset_experiment.armed(runtime.diagnostics.reset_experiment)
      or (runtime.diagnostics.reset_experiment
        and runtime.diagnostics.reset_experiment.status == "awaiting_response") then
    log.warn("Aqara P100 H34 request rejected: another transaction is outstanding")
    return
  end
  local now = cosock.socket.gettime()
  local requested, reason = reporting_experiment.request(
    runtime.reporting_experiment, target, now)
  if requested then
    local sent, send_reason = zigbee.send_reporting_experiment(
      driver, device, runtime, now)
    if not sent and reporting_experiment.status(runtime.reporting_experiment) == "queued" then
      runtime.reporting_experiment.status = "failed"
      runtime.reporting_experiment.last_error = tostring(send_reason)
      pcall(lifecycle.persist, device, runtime)
    end
    if sent then
      log.info("Aqara P100 H34 sent immediately for target: " .. target)
    else
      log.warn("Aqara P100 H34 send-now failed for " .. target .. ": " .. tostring(send_reason))
    end
  else
    log.warn("Aqara P100 H34 request rejected: " .. tostring(reason))
  end
  events.publish_configuration(device, runtime.engine, runtime.preference_issues, runtime.reporting_experiment)
  events.publish_diagnostics(device, runtime.diagnostics)
end

local function start_contact_reporting_experiment(driver, device, command)
  start_reporting_experiment(driver, device, "contact")
end

local function start_action_reporting_experiment(driver, device, command)
  start_reporting_experiment(driver, device, "action")
end

local function request_mode_read(driver, device, command)
  local ok, reason = zigbee.request_mode_read(
    device, lifecycle.get_state(device), cosock.socket.gettime())
  log.info("Aqara P100 explicit send-now diagnostic mode read: " .. tostring(reason))
end

local function persist_join_state(device, runtime, before_join, before_h34,
    before_diagnostics, previous_persisted)
  runtime.join_reporting = join_reporting.new(before_join)
  runtime.reporting_experiment = reporting_experiment.new(before_h34)
  runtime.diagnostics = diagnostics.new(before_diagnostics)
  pcall(function()
    device:set_field(constants.FIELD.PERSISTED, previous_persisted, { persist = true })
    device:set_field(constants.FIELD.RUNTIME, runtime)
  end)
end

local function send_join_operation(device, runtime, target, operation, message)
  local now = cosock.socket.gettime()
  local sequence = operation == "bind" and zigbee.zdo_sequence(message) or nil
  local before_join = join_reporting.snapshot(runtime.join_reporting)
  local before_h34 = reporting_experiment.snapshot(runtime.reporting_experiment)
  local before_diagnostics = diagnostics.snapshot(runtime.diagnostics)
  local previous_persisted = device:get_field(constants.FIELD.PERSISTED)

  local reservation, reason = join_reporting.reserve(
    runtime.join_reporting, target, operation, now, sequence)
  if not reservation then
    log.warn("Aqara P100 pairing " .. operation .. " not reserved for "
      .. target .. ": " .. tostring(reason))
    return nil
  end
  reporting_experiment.start_guard(runtime.reporting_experiment, now)
  diagnostics.observe_join_reporting(runtime.diagnostics, target, operation, "reserved", now)

  local persisted, persist_error = pcall(lifecycle.persist, device, runtime)
  if not persisted then
    persist_join_state(device, runtime, before_join, before_h34,
      before_diagnostics, previous_persisted)
    log.warn("Aqara P100 pairing " .. operation .. " not sent for " .. target
      .. "; reservation persistence failed: " .. tostring(persist_error))
    return nil
  end

  local ok, send_error = pcall(device.send, device, message)
  local sent = ok and send_error ~= false
  local result = sent and "sent" or "send_uncertain"
  join_reporting.mark(runtime.join_reporting, target, operation, result, now,
    not sent and tostring(send_error) or nil)
  diagnostics.observe_join_reporting(runtime.diagnostics, target, operation, result, now)
  local saved, save_error = pcall(lifecycle.persist, device, runtime)
  if not saved then
    log.warn("Aqara P100 pairing " .. operation .. " result persistence failed for "
      .. target .. ": " .. tostring(save_error))
  end
  if sent then
    log.info(string.format("Aqara P100 pairing setup: target=%s operation=%s sent",
      target, operation))
  else
    log.warn(string.format("Aqara P100 pairing setup uncertain: target=%s operation=%s error=%s",
      target, operation, tostring(send_error)))
  end
  return true
end

local function configure_pairing_reporting(driver, device)
  local runtime = lifecycle.get_state(device)
  local now = cosock.socket.gettime()
  -- The sensor is still polling right after a join or rejoin; read its
  -- firmware identity first, independent of the reporting policy.
  zigbee.send_identity_read(device, runtime, now)
  -- Default native baseline on a new association. The existing card and
  -- previous commissioning records are preserved across an ordinary update.
  local policy = device.preferences and device.preferences.commissioningPolicy
  if policy ~= "bindReport" then
    runtime.diagnostics.last_commissioning_policy = { policy = "native", at = now }
    lifecycle.persist(device, runtime)
    events.publish_diagnostics(device, runtime.diagnostics, "pairing")
    log.info("Aqara P100 commissioning: native reporting; no AD-05 sends")
    return
  end
  -- Never start a new four-frame commissioning burst over an active
  -- explicit transaction; a later doConfigure may be authorized.
  if engine.outstanding(runtime.engine)
      or reporting_experiment.is_busy(runtime.reporting_experiment)
      or (runtime.diagnostics.mode_read and runtime.diagnostics.mode_read.status == "awaiting_response")
      or reset_experiment.armed(runtime.diagnostics.reset_experiment)
      or (runtime.diagnostics.reset_experiment and runtime.diagnostics.reset_experiment.status == "awaiting_response") then
    log.warn("Aqara P100 commissioning deferred: explicit transaction active")
    return
  end
  local before_join = join_reporting.snapshot(runtime.join_reporting)
  local before_h34 = reporting_experiment.snapshot(runtime.reporting_experiment)
  local before_diagnostics = diagnostics.snapshot(runtime.diagnostics)
  local previous_persisted = device:get_field(constants.FIELD.PERSISTED)
  local began, begin_reason = join_reporting.begin(runtime.join_reporting, now)
  if began then
    runtime.diagnostics.last_commissioning_policy = { policy = "bindReport", at = now }
    runtime.diagnostics.join_reporting = nil
    local persisted, persist_error = pcall(lifecycle.persist, device, runtime)
    if not persisted then
      persist_join_state(device, runtime, before_join, before_h34,
        before_diagnostics, previous_persisted)
      log.warn("Aqara P100 commissioning cycle not started; persistence failed: "
        .. tostring(persist_error))
      return
    end
  elseif began == nil then
    log.warn("Aqara P100 pairing reporting setup skipped: " .. tostring(begin_reason))
    return
  end

  local hub_eui = driver and driver.environment_info
      and driver.environment_info.hub_zigbee_eui
  for _, target in ipairs({ "contact", "action" }) do
    local need_bind = not join_reporting.attempted(runtime.join_reporting, target, "bind")
    local need_configure = not join_reporting.attempted(runtime.join_reporting, target, "configure")
    if need_bind or need_configure then
      local bind_sequence = need_bind
        and join_reporting.bind_sequence(runtime.join_reporting, target) or nil
      local built, messages, build_error = pcall(
        zigbee.build_reporting_experiment, device, hub_eui, target, bind_sequence)
      if not built or not messages then
        log.warn("Aqara P100 pairing reporting frames not built for " .. target
          .. ": " .. tostring(built and build_error or messages))
      else
        if need_bind then
          if not send_join_operation(device, runtime, target, "bind", messages.bind) then return end
        end
        if need_configure then
          if not send_join_operation(device, runtime, target, "configure", messages.configure) then return end
        end
      end
    end
  end
  events.publish_diagnostics(device, runtime.diagnostics, "pairing")
end

local function do_configure(driver, device)
  lifecycle.do_configure(driver, device)
  configure_pairing_reporting(driver, device)
end

local function arm_reset_experiment(driver, device, command)
  local ok, reason = zigbee.arm_reset_experiment(device, lifecycle.get_state(device), cosock.socket.gettime())
  log.info("Aqara P100 explicit reset experiment: " .. tostring(reason))
end

local function cancel_reset_experiment(driver, device, command)
  local ok, reason = zigbee.cancel_reset_experiment(device, lifecycle.get_state(device), cosock.socket.gettime())
  log.info("Aqara P100 explicit reset experiment: " .. tostring(reason))
end

local supported_capabilities = {
  capabilities.battery,
  capabilities.voltageMeasurement,
  capabilities.contactSensor,
  capabilities.button,
  capabilities.accelerationSensor
}
for _, id in ipairs(constants.CUSTOM_CAPABILITIES) do
  local capability = capabilities[id]
  if type(capability) == "table" then
    supported_capabilities[#supported_capabilities + 1] = capability
  end
end

return {
  NAME = "Aqara Multi-State Sensor P100",
  supported_capabilities = supported_capabilities,
  zigbee_handlers = {
    global = global_handlers,
    zdo = { [0x8021] = zigbee.handle_bind_response },
    fallback = zigbee.handle_unhandled
  },
  lifecycle_handlers = {
    init = lifecycle.init,
    added = lifecycle.added,
    doConfigure = do_configure,
    infoChanged = lifecycle.info_changed,
    driverSwitched = lifecycle.driver_switched,
    removed = lifecycle.removed
  },
  capability_handlers = {
    [constants.CAPABILITY.CONFIGURATION] = {
      confirmOperatingMode = confirm_operating_mode,
      retryPending = retry_pending,
      requestModeRead = request_mode_read,
      armResetExperiment = arm_reset_experiment,
      cancelResetExperiment = cancel_reset_experiment,
      startContactReportingExperiment = start_contact_reporting_experiment,
      startActionReportingExperiment = start_action_reporting_experiment
    }
  },
  -- No generic Zigbee defaults. Each doConfigure attempts only operations
  -- not yet reserved in the persisted commissioning cycle. A new cycle is
  -- allowed only after all four attempts and the 130-second response window
  -- have settled; startup/restart/update/driverSwitched alone never send.
  health_check = false
}
