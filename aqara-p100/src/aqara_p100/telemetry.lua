-- P100 semantic mapping. Only complete, unambiguous frames can update battery.
local tlv = require "aqara_p100.tlv"
local M = {}

function M.decode(payload)
  local parsed = tlv.parse(payload)
  local out = { status = parsed.status, records = parsed.records,
    offset = parsed.offset, reason = parsed.reason, issues = {} }
  if parsed.status ~= "complete" then return out end

  local tags = {}
  for _, rec in ipairs(parsed.records) do
    local prior = tags[rec.tag]
    if prior and (prior.dtype ~= rec.dtype or prior.raw ~= rec.raw or prior.null ~= rec.null
        or prior.invalid ~= rec.invalid) then
      out.status = "ambiguous"
      out.reason = string.format("conflicting duplicate tag 0x%02X", rec.tag)
      return out
    end
    tags[rec.tag] = rec
    if rec.invalid and rec.tag ~= 0x17 and rec.tag ~= 0x18 then
      out.issues[#out.issues + 1] = string.format("tag 0x%02X: invalid value", rec.tag)
    end
  end

  local function value(tag, dtype, low, high, label)
    local rec = tags[tag]
    if not rec then return nil end
    if rec.dtype ~= dtype or rec.null or rec.invalid or type(rec.value) ~= "number"
        or rec.value < low or rec.value > high then
      out.issues[#out.issues + 1] = label .. ": invalid type/null/range"
      return nil
    end
    return rec.value
  end

  out.percent = value(0x18, 0x20, 0, 100, "battery percentage")
  -- Only positive non-null wire values; no guessed chemistry/clipping curve.
  out.millivolts = value(0x17, 0x21, 1, 65534, "battery voltage")
  -- Other tags (including 0D/65/1A) remain records, not semantic state.
  return out
end

return M
