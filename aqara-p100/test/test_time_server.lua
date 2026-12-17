package.path = "src/?.lua;" .. package.path

local time_server = require "aqara_p100.time_server"
local events = require "aqara_p100.events"

-- 2026-01-01T00:00:00Z
local now = 1767225600.75
local records = assert(time_server.records({ 0x0000, 0x0002, 0x0005, 0x0007, 0x0001 }, now))
assert(#records == 5)
assert(records[1].attribute == 0x0000 and records[1].status == 0 and records[1].dtype == 0xE2)
assert(records[1].value == 1767225600 - 946684800)
assert(records[2].attribute == 0x0002 and records[2].dtype == 0x2B and records[2].value == 0)
assert(records[3].attribute == 0x0005 and records[3].dtype == 0x2B and records[3].value == 0)
assert(records[4].attribute == 0x0007 and records[4].dtype == 0x23
  and records[4].value == records[1].value)
-- Unknown attributes are answered as unsupported, not omitted.
assert(records[5].attribute == 0x0001 and records[5].status == 0x86 and records[5].value == nil)

local none, reason = time_server.records({ 0x0000 }, 1000)
assert(none == nil and reason == "hub clock invalid")
assert(select(2, time_server.records({ 0x0000 }, 0 / 0)) == "hub clock invalid")
assert(select(2, time_server.records({}, now)) == "no attributes requested")
assert(select(2, time_server.records({ 1, 2, 3, 4, 5, 6, 7, 8, 9 }, now)) == "too many attributes")
assert(select(2, time_server.records({ 0x10000 }, now)) == "invalid attribute identifier")
assert(select(2, time_server.records({ 1.5 }, now)) == "invalid attribute identifier")

-- Unsolicited frames open a wake; responses and unknown framing never do.
assert(events.unsolicited_frame({ command = 0x00, cluster_specific = false }))
assert(events.unsolicited_frame({ command = 0x0A, cluster_specific = false }))
assert(events.unsolicited_frame({ command = 0x01, cluster_specific = true }))
for _, response in ipairs({ 0x01, 0x04, 0x07, 0x09, 0x0B, 0x0D }) do
  assert(not events.unsolicited_frame({ command = response, cluster_specific = false }))
end
assert(not events.unsolicited_frame({ command = 0x0A }))
assert(not events.unsolicited_frame(nil))

print("Aqara P100 Time server and wake rule tests passed")
