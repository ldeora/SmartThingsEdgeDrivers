-- Pure UTC/timezone policy and bounded Time-cluster read response body.
-- No assumption about the Lua process's timezone or the tester's location.
local M = { MAX_ATTRIBUTES = 16, ZIGBEE_EPOCH = 946684800, MIN_CIVIL_TIME = 1704067200 }
local function integer(v)
  return type(v) == "number" and math.tointeger(v) or nil
end

function M.valid_request(meta, ids)
  if type(meta) ~= "table" or meta.cluster ~= 0x000A or meta.command ~= 0x00
      or meta.direction ~= "client_to_server" or meta.manufacturer ~= false
      or meta.frame_type ~= 0 or not integer(meta.sequence)
      or meta.sequence < 0 or meta.sequence > 255
      or not integer(meta.endpoint) or meta.endpoint < 1 or meta.endpoint > 240
      or not integer(meta.destination_endpoint) or meta.destination_endpoint < 1 or meta.destination_endpoint > 240
      or meta.profile ~= 0x0104 or meta.destination_address ~= 0
      or not integer(meta.source_address) or meta.source_address < 1 or meta.source_address >= 0xFFF8
      or type(ids) ~= "table" or #ids < 1 or #ids > M.MAX_ATTRIBUTES then return false end
  for _, id in ipairs(ids) do
    if not integer(id) or id < 0 or id > 0xFFFF then return false end
  end
  return true
end

-- Explicit Central European civil-time policy, EU last-Sunday rule, 01:00 UTC.
-- Only offer this option for a location using that rule; no guessed timezone.
function M.valid_clock(now)
  -- A hub with an unset/stale clock must not seed the sensor with a bogus date.
  return type(now) == "number" and now == now and now >= M.MIN_CIVIL_TIME
    and now < M.ZIGBEE_EPOCH + 0xFFFFFFFF
end

function M.offsets(policy, now)
  if not M.valid_clock(now) then return nil end
  if policy == "utc" then return 0, 0 end
  if policy ~= "centralEurope" then return nil end
  local ok, t = pcall(os.date, "!*t", math.floor(now))
  if not ok or type(t) ~= "table" then return nil end
  local summer = t.month > 3 and t.month < 10
  if t.month == 3 or t.month == 10 then
    local last_sunday = 31 - ((t.wday - 1 + 31 - t.day) % 7)
    local after = t.day > last_sunday or (t.day == last_sunday and t.hour >= 1)
    summer = (t.month == 3 and after) or (t.month == 10 and not after)
  end
  return 3600, summer and 3600 or 0
end

function M.response_body(ids, policy, now)
  local zone, dst = M.offsets(policy, now)
  if zone == nil or type(ids) ~= "table" or #ids < 1 or #ids > M.MAX_ATTRIBUTES then return nil end
  local records = {}
  for _, id in ipairs(ids) do
    if not integer(id) or id < 0 or id > 0xFFFF then return nil end
    if id == 0x0000 then
      records[#records+1] = string.pack("<I2BBI4", id, 0, 0xE2, math.floor(now) - M.ZIGBEE_EPOCH)
    elseif id == 0x0002 or id == 0x0005 then
      records[#records+1] = string.pack("<I2BBi4", id, 0, 0x2B, id == 0x0002 and zone or dst)
    else
      records[#records+1] = string.pack("<I2B", id, 0x86)
    end
  end
  return table.concat(records)
end

return M
