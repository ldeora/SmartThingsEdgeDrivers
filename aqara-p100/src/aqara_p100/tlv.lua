-- Pure Aqara tag/type/value framing. No SDK objects or state mutation.
-- Original implementation from the documented wire format (spec section 6).
local M = { MAX_PAYLOAD = 512 } -- conservative alpha resource bound

local widths = { [0x00] = 0, [0x10] = 1, [0x30] = 1, [0x31] = 2,
  [0x38] = 2, [0x39] = 4, [0x3A] = 8,
  -- Standard fixed-width time, identifier and opaque address/key types.
  [0xE0] = 4, [0xE1] = 4, [0xE2] = 4, [0xE8] = 2, [0xE9] = 2,
  [0xEA] = 4, [0xF0] = 8, [0xF1] = 16 }
for i = 0, 7 do
  widths[0x08 + i] = i + 1 -- data
  widths[0x18 + i] = i + 1 -- bitmap
  widths[0x20 + i] = i + 1 -- unsigned
  widths[0x28 + i] = i + 1 -- signed
end

local function finish(status, records, offset, reason)
  return { status = status, records = records, offset = offset, reason = reason }
end

function M.parse(payload)
  local records = {}
  if type(payload) ~= "string" or #payload > M.MAX_PAYLOAD then
    return finish("invalid", records, 1, "payload must be a bounded byte string")
  end
  local pos = 1
  while pos <= #payload do
    local start = pos
    if pos + 1 > #payload then
      return finish("truncated", records, start, "tag/type")
    end
    local tag, dtype = payload:byte(pos, pos + 1)
    pos = pos + 2
    local width = widths[dtype]
    local null = false
    if dtype >= 0x41 and dtype <= 0x44 then
      local prefix = dtype <= 0x42 and 1 or 2
      if pos + prefix - 1 > #payload then
        return finish("truncated", records, start, "string length")
      end
      width = string.unpack("<I" .. prefix, payload, pos)
      pos = pos + prefix
      if width == (prefix == 1 and 255 or 65535) then
        null, width = true, 0
      end
    end
    if width == nil then
      return finish("unsupported_type", records, start, "unknown value length")
    end
    if pos + width - 1 > #payload then
      return finish("truncated", records, start, "value")
    end
    local raw = payload:sub(pos, pos + width - 1)
    local rec = { tag = tag, dtype = dtype, offset = start, raw = raw, length = width }
    if dtype == 0x10 then
      local b = raw:byte(1)
      if b == 255 then null = true
      elseif b == 0 or b == 1 then rec.value = b == 1
      else rec.invalid = true end
    elseif dtype >= 0x20 and dtype <= 0x27 then
      null = raw == string.rep(string.char(255), width)
      -- Wider integers remain exact raw bytes; avoid signed overflow.
      if not null and width <= 4 then rec.value = string.unpack("<I" .. width, raw) end
    elseif dtype >= 0x28 and dtype <= 0x2F then
      null = raw == string.rep(string.char(0), width - 1) .. string.char(128)
      if not null and width <= 4 then rec.value = string.unpack("<i" .. width, raw) end
    elseif dtype == 0x30 or dtype == 0x31 then
      null = raw == string.rep(string.char(255), width)
      if not null then rec.value = string.unpack("<I" .. width, raw) end
    elseif dtype >= 0x41 and dtype <= 0x44 and not null then
      rec.value = raw
    end
    -- An invalid value of known width does not break record framing.
    -- Raw bytes are internal; never export IEEE addresses or key values in logs.
    rec.null = null
    records[#records + 1] = rec
    pos = pos + width
  end
  return finish("complete", records, pos)
end

return M
