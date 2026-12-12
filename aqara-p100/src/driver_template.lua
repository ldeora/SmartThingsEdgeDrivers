-- Explicit global handlers only. No capability defaults, startup reads,
-- binding, reporting configuration, or other automatic Zigbee traffic.
local constants = require "aqara_p100.constants"
local lifecycle = require "aqara_p100.lifecycle"
local zigbee = require "aqara_p100.zigbee"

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

return {
  NAME = "Aqara Multi-State Sensor P100",
  zigbee_handlers = {
    global = global_handlers
  },
  lifecycle_handlers = {
    init = lifecycle.init,
    added = lifecycle.added,
    doConfigure = lifecycle.do_configure,
    infoChanged = lifecycle.info_changed,
    driver_switched = lifecycle.driver_switched,
    removed = lifecycle.removed
  },
  -- The generic Zigbee defaults would configure reporting, bind clusters,
  -- and/or refresh attributes. The P100 is sleepy; passive startup is required.
  health_check = false
}
