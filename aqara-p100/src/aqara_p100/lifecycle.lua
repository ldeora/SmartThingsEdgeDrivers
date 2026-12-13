-- Lifecycle, profile migration and persistence boundary.
-- Startup/restart remains passive: no automatic Zigbee sends or preference apply.
local engine = require "aqara_p100.engine"
local diagnostics = require "aqara_p100.diagnostics"
local constants = require "aqara_p100.constants"
local events = require "aqara_p100.event_adapter"
local preferences = require "aqara_p100.preferences"
local reporting_experiment = require "aqara_p100.reporting_experiment"
local join_reporting = require "aqara_p100.join_reporting"
local mode_read = require "aqara_p100.mode_read"
local reset_experiment = require "aqara_p100.reset_experiment"
local acceleration = require "aqara_p100.acceleration"
local log = require "log"

local M = {}

function M.get_state(device)
  local runtime = device:get_field(constants.FIELD.RUNTIME)
  if runtime then return runtime end

  local saved = device:get_field(constants.FIELD.PERSISTED)
  runtime = {
    engine = engine.new(saved and saved.engine),
    diagnostics = diagnostics.new(saved and saved.diagnostics),
    preference_issues = saved and saved.preference_issues or {},
    reporting_experiment = reporting_experiment.new(saved and saved.reporting_experiment),
    join_reporting = join_reporting.new(saved and saved.join_reporting)
  }
  device:set_field(constants.FIELD.RUNTIME, runtime)
  return runtime
end

function M.sync_acceleration(device, runtime, reset)
  local enabled = device.preferences and device.preferences.experimentalAcceleration == true
  runtime.diagnostics.acceleration = acceleration.sync(
    runtime.diagnostics.acceleration, enabled, runtime.engine.mode, reset)
end

function M.persist(device, runtime)
  local saved = {
    version = 1,
    engine = engine.snapshot(runtime.engine),
    diagnostics = diagnostics.snapshot(runtime.diagnostics),
    preference_issues = runtime.preference_issues or {},
    reporting_experiment = reporting_experiment.snapshot(runtime.reporting_experiment),
    join_reporting = join_reporting.snapshot(runtime.join_reporting)
  }
  device:set_field(constants.FIELD.PERSISTED, saved, { persist = true })
  device:set_field(constants.FIELD.RUNTIME, runtime)
end

local function profile_is_current(device)
  local profile = device.profile
  if type(profile) == "table"
      and (profile.id == constants.PROFILE_NAME or profile.name == constants.PROFILE_NAME)
      and events.supports(device, "accelerationSensor") then
    return true
  end
  -- Capability presence is the reliable fallback across SDK representations
  -- where profile.id is opaque or omitted. Older P100 profiles cannot contain
  -- these newly introduced account-level capabilities.
  for _, id in ipairs(constants.REQUIRED_PROFILE_CAPABILITIES) do
    if not events.supports(device, id) then return false end
  end
  return true
end

local function clear_profile_update_state(device)
  -- Keep the completed attempt count as a small persisted audit value. A new
  -- driverSwitched event starts a fresh budget; only the pending marker clears
  -- when the platform confirms the new profile.
  device:set_field(constants.PROFILE_UPDATE_FIELD, nil, { persist = true })
end

local function publish_current_profile(device, runtime)
  if not profile_is_current(device) then return false end
  M.sync_acceleration(device, runtime)
  events.initialize(device)
  events.publish_mode(device, runtime.engine)
  events.publish_configuration(device, runtime.engine, runtime.preference_issues, runtime.reporting_experiment)
  events.publish_diagnostics(device, runtime.diagnostics)
  return true
end

function M.ensure_profile(device, provisioning, allow_retry)
  if profile_is_current(device) then
    clear_profile_update_state(device)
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

  -- A pending request already contains PROVISIONED when it originates from
  -- driverSwitched/doConfigure. Only infoChanged may consume the one retry.
  if device:get_field(constants.PROFILE_UPDATE_FIELD) and not allow_retry then
    return true
  end

  if type(device.try_update_metadata) ~= "function" then
    log.warn("Aqara P100 cannot request comprehensive profile migration on this runtime")
    return false
  end

  local attempts = device:get_field(constants.PROFILE_UPDATE_ATTEMPTS_FIELD) or 0
  if attempts >= constants.PROFILE_UPDATE_MAX_ATTEMPTS then
    log.warn("Aqara P100 comprehensive profile migration retry limit reached")
    return false
  end

  local metadata = { profile = constants.PROFILE_NAME }
  if provisioning then metadata.provisioning_state = "PROVISIONED" end
  device:set_field(constants.PROFILE_UPDATE_ATTEMPTS_FIELD, attempts + 1,
    { persist = true })

  local ok, result = pcall(device.try_update_metadata, device, metadata)
  if not ok or result == false then
    device:set_field(constants.PROFILE_UPDATE_FIELD, nil, { persist = true })
    log.warn("Aqara P100 comprehensive profile migration request failed: "
      .. tostring(result))
    return false
  end
  device:set_field(constants.PROFILE_UPDATE_FIELD, true, { persist = true })
  return true
end

local function reset_runtime(device)
  device:set_field(constants.FIELD.RUNTIME, nil)
  events.reset_published_state(device)
  local runtime = M.get_state(device)
  reporting_experiment.interrupt(runtime.reporting_experiment)
  if join_reporting.interrupt(runtime.join_reporting) then
    -- A restart after a durable reservation leaves transmission uncertain.
    -- Keep the visible Diagnostics projection in sync with the authoritative
    -- one-shot commissioning record; never replay the operation.
    for _, target in ipairs({ "contact", "action" }) do
      for _, operation in ipairs({ "bind", "configure" }) do
        local record = join_reporting.operation(runtime.join_reporting, target, operation)
        local visible = runtime.diagnostics.join_reporting
          and runtime.diagnostics.join_reporting[target]
          and runtime.diagnostics.join_reporting[target][operation]
        if record and record.status == "send_uncertain"
            and (not visible or visible.status == "reserved") then
          diagnostics.observe_join_reporting(runtime.diagnostics, target,
            operation, "send_uncertain", record.attempted_at, record.response_status)
        end
      end
    end
  end
  mode_read.interrupt(runtime.diagnostics.mode_read)
  reset_experiment.interrupt(runtime.diagnostics.reset_experiment)
  M.sync_acceleration(device, runtime, true)
  M.persist(device, runtime)
  return runtime
end

function M.init(driver, device)
  local runtime = reset_runtime(device)
  if profile_is_current(device) then
    M.ensure_profile(device, false)
    publish_current_profile(device, runtime)
  end
end

function M.added(driver, device)
  -- added precedes init and then either doConfigure or driverSwitched.
  -- This volatile marker distinguishes a genuine fresh add from a later
  -- provisioning callback on an already-paired device.
  device:set_field(constants.FIELD.FRESH_PAIRING_PENDING, true, { persist = false })
  local runtime = M.get_state(device)
  publish_current_profile(device, runtime)
end

function M.consume_fresh_pairing(device)
  local pending = device:get_field(constants.FIELD.FRESH_PAIRING_PENDING) == true
  device:set_field(constants.FIELD.FRESH_PAIRING_PENDING, nil, { persist = false })
  return pending
end

function M.do_configure(driver, device)
  local runtime = M.get_state(device)
  M.ensure_profile(device, true)
  publish_current_profile(device, runtime)
end

local function apply_preference_changes(device, runtime, args)
  local changes, issues = preferences.collect(device, args)
  local had_issues = #(runtime.preference_issues or {}) > 0
  runtime.preference_issues = issues
  for _, issue in ipairs(issues) do
    log.warn("Aqara P100 preference rejected for " .. issue.name .. ": " .. issue.reason)
  end

  local queued = {}
  for _, change in ipairs(changes) do
    local revision, reason = engine.request(runtime.engine, change.name, change.value)
    if revision then
      queued[#queued + 1] = change.name
    elseif reason ~= "unchanged" then
      log.warn("Aqara P100 preference not queued for " .. change.name .. ": " .. tostring(reason))
    end
  end

  if #queued > 0 then
    M.persist(device, runtime)
    events.publish_mode(device, runtime.engine)
    log.info("Aqara P100 explicit hardware setting intent queued: " .. table.concat(queued, ", "))
  elseif #issues > 0 or had_issues then
    -- Rejections are visible and durable until the tester corrects the value.
    M.persist(device, runtime)
  end
  M.sync_acceleration(device, runtime)
  events.publish_configuration(device, runtime.engine, runtime.preference_issues, runtime.reporting_experiment)
  -- Persist preference-driven invalidation even if no hardware intent changed.
  if runtime.diagnostics.acceleration then
    M.persist(device, runtime)
    events.publish_diagnostics(device, runtime.diagnostics)
  end
end

function M.info_changed(driver, device, event, args)
  local runtime = M.get_state(device)
  if profile_is_current(device) then
    M.ensure_profile(device, false)
    publish_current_profile(device, runtime)
    apply_preference_changes(device, runtime, args)
  else
    M.ensure_profile(device, false, true)
  end
end

function M.driver_switched(driver, device, event, args)
  -- A driver switch is not a fresh pairing; suppress any pending added marker.
  device:set_field(constants.FIELD.FRESH_PAIRING_PENDING, nil, { persist = false })
  local runtime = reset_runtime(device)
  -- A new driver switch starts a new bounded migration cycle. init never
  -- issues a competing request, and the pending guard still suppresses
  -- duplicate doConfigure requests within this cycle.
  device:set_field(constants.PROFILE_UPDATE_FIELD, nil, { persist = true })
  device:set_field(constants.PROFILE_UPDATE_ATTEMPTS_FIELD, nil, { persist = true })
  M.ensure_profile(device, true)
  publish_current_profile(device, runtime)
end

function M.removed(driver, device)
  device:set_field(constants.FIELD.RUNTIME, nil)
  device:set_field(constants.FIELD.FRESH_PAIRING_PENDING, nil, { persist = false })
  -- A real removal/unpair starts a new pairing lifecycle if the device is
  -- subsequently added again; discard the old one-shot commissioning marker.
  local ok, err = pcall(device.set_field, device,
    constants.FIELD.PERSISTED, nil, { persist = true })
  if not ok then
    log.warn("Aqara P100 persisted state could not be cleared on removal: " .. tostring(err))
  end
end

return M
