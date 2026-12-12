-- Aqara P100 Edge driver entry point.
local ZigbeeDriver = require "st.zigbee"
local template = require "driver_template"

local driver = ZigbeeDriver("aqara_p100", template)
driver:run()
