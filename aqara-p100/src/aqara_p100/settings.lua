-- Canonical configuration contract from pinned upstream P100 definition.
-- UI normalization and delivery are separate; no writes in this module.
local M = { ENDPOINT = 1, CLUSTER = 0xFCC0, MANUFACTURER = 0x115F }
local defs = {
  deviceMode = { attr = 0x0116, dtype = 0x20, values = {[3] = true, [5] = true} },
  doorWindowType = { attr = 0x01EB, dtype = 0x20, min = 1, max = 4, mode = 3 },
  sensitivity = { attr = 0x010C, dtype = 0x20, min = 1, max = 10 },
  reportInterval = { attr = 0x01EC, dtype = 0x23, min = 5, max = 300 },
  orientationDetection = { attr = 0x01F0, dtype = 0x10, mode = 5 },
  movementDetection = { attr = 0x01ED, dtype = 0x10, mode = 5 },
  fallDetection = { attr = 0x01D8, dtype = 0x10, mode = 5 },
  vibrationDetection = { attr = 0x0107, dtype = 0x10, mode = 5 },
  tripleTapDetection = { attr = 0x01EF, dtype = 0x10, mode = 5 },
}
M.order = { "deviceMode", "doorWindowType", "sensitivity", "reportInterval",
  "orientationDetection", "movementDetection", "fallDetection",
  "vibrationDetection", "tripleTapDetection" }

-- Only canonical numeric/Boolean values. Preserve is never a wire value.
-- SmartThings enum strings must be mapped explicitly by the preference adapter.
-- A valid intent can be queued before applicability is established.
function M.encode(name, value)
  local d = defs[name]
  if not d then return nil, "unknown setting" end
  if value == "preserve" then return nil, "preserve" end
  if d.dtype == 0x10 then
    if type(value) ~= "boolean" then return nil, "expected Boolean" end
  else
    if type(value) ~= "number" then return nil, "expected integer" end
    value = math.tointeger(value)
    if value == nil then return nil, "expected integer" end
    if d.values then
      if not d.values[value] then return nil, "invalid enum" end
    elseif value < d.min or value > d.max then return nil, "out of range" end
  end
  return { name = name, attr = d.attr, dtype = d.dtype, value = value,
    endpoint = M.ENDPOINT, cluster = M.CLUSTER, manufacturer = M.MANUFACTURER,
    required_mode = d.mode }
end

-- Mode supplied by caller must already be authorized evidence, not a UI default.
function M.applicable(name, mode)
  local d = defs[name]
  return d ~= nil and (d.mode == nil or d.mode == mode)
end
-- Normalize a decoded setting observation, without treating it as user intent.
-- Second return says whether the attribute is known, including wrong types.
function M.observation(attr,dtype,value)
  for _,name in ipairs(M.order) do
    local d=defs[name]
    if d.attr==attr then
      if d.dtype~=dtype then return nil,true end
      if dtype==0x10 then
        if value==0 then value=false elseif value==1 then value=true end
      end
      return M.encode(name,value),true
    end
  end
  return nil,false
end
return M
