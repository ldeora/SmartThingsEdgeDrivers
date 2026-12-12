-- Lifecycle and persistence boundary. Startup/restart is passive: no radio sends.
local engine = require "aqara_p100.engine"
local diagnostics = require "aqara_p100.diagnostics"
local constants = require "aqara_p100.constants"

local M = {}

function M.get_state(device)
  local runtime = device:get_field(constants.FIELD.RUNTIME)
  if runtime then return runtime end

  local saved = device:get_field(constants.FIELD.PERSISTED)
  runtime = {
    engine = engine.new(saved and saved.engine),
    diagnostics = diagnostics.new(saved and saved.diagnostics)
  }
  device:set_field(constants.FIELD.RUNTIME, runtime)
  return runtime
end

function M.persist(device, runtime)
  local saved = {
    version = 1,
    engine = engine.snapshot(runtime.engine),
    diagnostics = diagnostics.snapshot(runtime.diagnostics)
  }
  device:set_field(constants.FIELD.PERSISTED, saved, { persist = true })
  device:set_field(constants.FIELD.RUNTIME, runtime)
end

function M.init(driver, device)
  -- Drop ephemeral outstanding transaction/wake state; engine.new restores only
  -- durable intent, attempt budgets, sequence quarantine and commissioning.
  device:set_field(constants.FIELD.RUNTIME, nil)
  local runtime = M.get_state(device)
  M.persist(device, runtime)
end

function M.added(driver, device)
  M.get_state(device)
  -- Deliberately no default writes, binding, reporting, reads or capability defaults.
end

function M.do_configure(driver, device)
  M.get_state(device)
  -- Complete local provisioning without radio traffic. Override the generic
  -- Zigbee configure path: no binds, reporting, reads or default writes.
  device:try_update_metadata({ provisioning_state = "PROVISIONED" })
end

function M.info_changed(driver, device, event, args)
  M.get_state(device)
  -- Preferences and apply/retry commands are introduced in step D.
end

function M.driver_switched(driver, device, event, args)
  M.init(driver, device)
  -- A driver switch is a local migration boundary. Do not fall through to
  -- ZigbeeDriver's capability-matching default, which is not appropriate for
  -- this passive driver skeleton.
  device:try_update_metadata({ provisioning_state = "PROVISIONED" })
end

function M.removed(driver, device, event, args)
  device:set_field(constants.FIELD.RUNTIME, nil)
end

return M
