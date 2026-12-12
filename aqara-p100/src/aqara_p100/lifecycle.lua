-- Lifecycle, profile migration and persistence boundary.
-- Startup/restart remains passive: no automatic Zigbee sends or preference apply.
local engine = require "aqara_p100.engine"
local diagnostics = require "aqara_p100.diagnostics"
local constants = require "aqara_p100.constants"
local events = require "aqara_p100.event_adapter"
local log = require "log"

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

local function supports(device, id)
  if type(device.supports_capability_by_id) == "function" then
    local ok, result = pcall(device.supports_capability_by_id, device, id, "main")
    if ok then return result == true end
  end
  local main = device.profile and device.profile.components
      and device.profile.components.main
  local listed = main and main.capabilities
  if type(listed) ~= "table" then return false end
  for key, capability in pairs(listed) do
    if key == id or capability == id
        or (type(capability) == "table"
          and (capability.id == id or capability.ID == id)) then
      return true
    end
  end
  return false
end

local function profile_is_current(device)
  local profile = device.profile
  if type(profile) == "table"
      and (profile.id == constants.PROFILE_NAME or profile.name == constants.PROFILE_NAME) then
    return true
  end
  -- Capability presence is the reliable fallback across SDK representations
  -- where profile.id is opaque or omitted. Older P100 profiles cannot contain
  -- these newly introduced account-level capabilities.
  for _, id in ipairs(constants.REQUIRED_PROFILE_CAPABILITIES) do
    if not supports(device, id) then return false end
  end
  return true
end

function M.ensure_profile(device, provisioning)
  if profile_is_current(device) then
    device:set_field(constants.PROFILE_UPDATE_FIELD, nil)
    if provisioning then
      local ok, err = pcall(device.try_update_metadata, device,
        { provisioning_state = "PROVISIONED" })
      if not ok then
        log.warn("Aqara P100 provisioning metadata update failed: " .. tostring(err))
        return false
      end
    end
    return true
  end

  if device:get_field(constants.PROFILE_UPDATE_FIELD) then
    if provisioning then
      local ok, err = pcall(device.try_update_metadata, device,
        { provisioning_state = "PROVISIONED" })
      if not ok then
        log.warn("Aqara P100 provisioning metadata update failed: " .. tostring(err))
        return false
      end
    end
    return true
  end

  if type(device.try_update_metadata) ~= "function" then
    log.warn("Aqara P100 cannot request comprehensive profile migration on this runtime")
    return false
  end
  local metadata = { profile = constants.PROFILE_NAME }
  if provisioning then metadata.provisioning_state = "PROVISIONED" end
  local ok, result = pcall(device.try_update_metadata, device, metadata)
  if not ok or result == false then
    log.warn("Aqara P100 comprehensive profile migration request failed: "
      .. tostring(result))
    return false
  end
  device:set_field(constants.PROFILE_UPDATE_FIELD, true, { persist = true })
  return true
end

local function reset_runtime(device)
  device:set_field(constants.FIELD.RUNTIME, nil)
  local runtime = M.get_state(device)
  M.persist(device, runtime)
  events.publish_mode(device, runtime.engine)
  events.publish_diagnostics(device, runtime.diagnostics)
  return runtime
end

function M.init(driver, device)
  reset_runtime(device)
  M.ensure_profile(device, false)
end

function M.added(driver, device)
  local runtime = M.get_state(device)
  events.initialize(device)
  events.publish_mode(device, runtime.engine)
  -- Fingerprint already selects the comprehensive profile on a fresh join.
end

function M.do_configure(driver, device)
  local runtime = M.get_state(device)
  M.ensure_profile(device, true)
  events.initialize(device)
  events.publish_mode(device, runtime.engine)
end

function M.info_changed(driver, device, event, args)
  M.get_state(device)
  -- Profile changes are asynchronous. Recheck after the metadata callback;
  -- if the old profile remains, one new migration request is permitted.
  device:set_field(constants.PROFILE_UPDATE_FIELD, nil)
  M.ensure_profile(device, false)
end

function M.driver_switched(driver, device, event, args)
  reset_runtime(device)
  -- The comprehensive profile request is included in the same metadata
  -- update that marks local provisioning complete. No radio configuration
  -- is performed, and the previous device identity is preserved.
  device:set_field(constants.PROFILE_UPDATE_FIELD, nil)
  M.ensure_profile(device, true)
end

function M.removed(driver, device)
  device:set_field(constants.FIELD.RUNTIME, nil)
end

return M
