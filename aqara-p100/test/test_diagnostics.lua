package.path = "src/?.lua;" .. package.path

local diagnostics = require "aqara_p100.diagnostics"

local ieee = "\xDE\xAD\xBE\xEF\x01\x02\x03\x04"
local key = "\x10\x32\x54\x76\x98\xBA\xDC\xFE\x01\x23\x45\x67\x89\xAB\xCD\xEF"
local rendered = diagnostics.format_tlv_records({
  { tag = 0xA1, dtype = 0xF0, raw = ieee, length = #ieee },
  { tag = 0xB2, dtype = 0xF1, raw = key, length = #key },
  { tag = 0x0D, dtype = 0x20, value = 21, raw = "\x15", length = 1 }
})

assert(rendered:find("tag=A1 type=F0 length=8 value=<redacted>", 1, true))
assert(rendered:find("tag=B2 type=F1 length=16 value=<redacted>", 1, true))
assert(rendered:find("tag=0D type=20 length=1 value=21", 1, true))
assert(not rendered:find(ieee, 1, true), "raw IEEE address leaked")
assert(not rendered:find(key, 1, true), "raw security key leaked")
assert(not rendered:find("DEADBEEF01020304", 1, true), "IEEE address hex leaked")
assert(not rendered:find("1032547698BADCFE0123456789ABCDEF", 1, true), "security key hex leaked")

print("P100 diagnostics redaction tests passed")
