-- Explicit global handlers and capability projections for the Aqara P100.
-- No generic Zigbee defaults, startup reads, binding or reporting configuration.
local capabilities = require "st.capabilities"
local cosock = require "cosock"
local log = require "log"
local constants = require "aqara_p100.constants"
local lifecycle = require "aqara_p100.lifecycle"
local zigbee = require "aqara_p100.zigbee"
local engine = require "aqara_p100.engine"
local events = require "aqara_p100.event_adapter"
local reporting_experiment = require "aqara_p100.reporting_experiment"
local diagnostics = require "aqara_p100.diagnostics"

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
  if diagnostics.has_application_report(runtime.diagnostics, target) then
    log.warn("Aqara P100 H34 is not applicable: native " .. target .. " report already observed")
    events.publish_configuration(device, runtime.engine, runtime.preference_issues, runtime.reporting_experiment)
    return
  end
  local queued, reason = reporting_experiment.request(
    runtime.reporting_experiment, target, cosock.socket.gettime())
  if queued then
    lifecycle.persist(device, runtime)
    log.info("Aqara P100 H34 queued once for target: " .. target)
  else
    log.warn("Aqara P100 H34 request rejected: " .. tostring(reason))
  end
  events.publish_configuration(device, runtime.engine, runtime.preference_issues, runtime.reporting_experiment)
end

local function start_contact_reporting_experiment(driver, device, command)
  start_reporting_experiment(driver, device, "contact")
end

local function start_action_reporting_experiment(driver, device, command)
  start_reporting_experiment(driver, device, "action")
end

local function request_mode_read(driver, device, command)
  local ok, reason = zigbee.request_mode_read(device, lifecycle.get_state(device), cosock.socket.gettime())
  log.info("Aqara P100 explicit diagnostic mode read: " .. tostring(reason))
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
    zdo = { [0x8021] = zigbee.handle_bind_response }
  },
  lifecycle_handlers = {
    init = lifecycle.init,
    added = lifecycle.added,
    doConfigure = lifecycle.do_configure,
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
  -- Generic Zigbee defaults can bind clusters and configure reporting. The
  -- P100 is sleepy; passive startup is required.
  health_check = false
}
