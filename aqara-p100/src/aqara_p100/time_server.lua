-- Hub-side answers for the P100's Time cluster (0x000A) client.
-- The P100 reads Time/TimeZone/DstShift after joining and on rejoin, and an
-- Aqara hub answers. Without an answer, Aqara-family devices can treat
-- commissioning as incomplete. Values are UTC with zero offsets: no P100
-- sensor function depends on local time. Pure: no SDK, clock or radio access.
local M = {
  CLUSTER = 0x000A,
  READ_ATTRIBUTES = 0x00,
  -- 2000-01-01T00:00:00Z in Unix seconds (the ZCL UTCTime epoch).
  ZIGBEE_EPOCH = 946684800,
  -- A hub clock before 2024-01-01 is treated as unset; never send it.
  MIN_VALID_UNIX = 1704067200,
  MAX_ATTRIBUTES = 8,
  UNSUPPORTED_ATTRIBUTE = 0x86
}

local UTC_TIME, INT32, UINT32 = 0xE2, 0x2B, 0x23

-- Returns one record per requested attribute, in request order, or nil and a
-- reason when no reply should be sent.
function M.records(attribute_ids, now)
  if type(now) ~= "number" or now ~= now or now < M.MIN_VALID_UNIX
      or now - M.ZIGBEE_EPOCH >= 0xFFFFFFFF then
    return nil, "hub clock invalid"
  end
  if type(attribute_ids) ~= "table" or #attribute_ids == 0 then
    return nil, "no attributes requested"
  end
  if #attribute_ids > M.MAX_ATTRIBUTES then return nil, "too many attributes" end
  local utc = math.floor(now) - M.ZIGBEE_EPOCH
  local values = {
    [0x0000] = { dtype = UTC_TIME, value = utc }, -- Time
    [0x0002] = { dtype = INT32, value = 0 },      -- TimeZone (seconds)
    [0x0005] = { dtype = INT32, value = 0 },      -- DstShift (seconds)
    [0x0007] = { dtype = UINT32, value = utc }    -- LocalTime
  }
  local out = {}
  for _, id in ipairs(attribute_ids) do
    if type(id) ~= "number" or math.tointeger(id) == nil or id < 0 or id > 0xFFFF then
      return nil, "invalid attribute identifier"
    end
    local known = values[id]
    if known then
      out[#out + 1] = { attribute = id, status = 0, dtype = known.dtype, value = known.value }
    else
      out[#out + 1] = { attribute = id, status = M.UNSUPPORTED_ATTRIBUTE }
    end
  end
  return out
end

return M
