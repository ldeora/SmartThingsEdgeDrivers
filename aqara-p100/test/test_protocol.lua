package.path = "src/?.lua;" .. package.path
local t = require "test.support"
local tlv = require "aqara_p100.tlv"
local telemetry = require "aqara_p100.telemetry"
local settings = require "aqara_p100.settings"
local fixtures = require "test.fixtures.zigbee"
local cases = {}
local function add(name, fn) cases[#cases+1] = {name, fn} end
local function decode(hex) return telemetry.decode(t.bytes(hex)) end

add("published payload complete and exact battery", function()
  local f
  for _, item in ipairs(fixtures) do
    if item.id == "published-p100-00f7" then f = item end
  end
  local r = decode(assert(f).hex)
  t.eq(r.status, "complete")
  t.eq(#r.records, 10)
  t.eq(r.offset, 38)
  t.eq(r.percent, 100)
  t.eq(r.millivolts, 2822)
  t.eq(r.mode, nil)
  t.eq(r.firmware, nil)
  t.eq(#r.issues, 0)
end)
add("zero percentage and missing voltage", function()
  local r = decode("18 20 00")
  t.eq(r.percent, 0)
  t.eq(r.millivolts, nil)
end)
add("voltage only; no estimation", function()
  local r = decode("17 21 06 0B")
  t.eq(r.percent, nil)
  t.eq(r.millivolts, 2822)
end)
add("unknown voltage-like tag never mapped", function()
  local r = decode("1A 21 30 0B 65 20 05")
  t.eq(r.millivolts, nil)
  t.eq(r.percent, nil)
end)
add("wrong battery type does not contaminate valid voltage", function()
  local r = decode("18 21 64 00 17 21 06 0B")
  t.eq(r.percent, nil)
  t.eq(r.millivolts, 2822)
  t.eq(#r.issues, 1)
end)
add("null and out-of-range battery fields", function()
  for _, h in ipairs({"18 20 FF", "18 20 65", "17 21 FF FF", "17 21 00 00"}) do
    local r = decode(h)
    t.eq(r.percent, nil)
    t.eq(r.millivolts, nil)
    t.eq(#r.issues, 1)
  end
end)
add("truncations never update previous fields", function()
  for _, suffix in ipairs({"01", "01 21 00", "01 41", "01 41 03 00", "01 43 02"}) do
    local r = decode("18 20 50 " .. suffix)
    t.eq(r.status, "truncated")
    t.eq(r.percent, nil)
    t.eq(r.offset, 4)
  end
end)
add("unsupported type stops; no resynchronization", function()
  local r = decode("18 20 32 01 4C 18 20 64")
  t.eq(r.status, "unsupported_type")
  t.eq(#r.records, 1)
  t.eq(r.percent, nil)
end)
add("unknown recognized types skip exact widths", function()
  local r = decode("01 39 00 00 80 3F 02 27 01 02 03 04 05 06 07 08 18 20 2A")
  t.eq(r.percent, 42)
  t.eq(#r.records, 3)
  t.eq(r.records[2].length, 8)
end)
add("signed integers and Boolean false", function()
  local r = decode("01 29 FF FF 02 10 00 03 28 80 04 10 FF")
  t.eq(r.records[1].value, -1)
  t.eq(r.records[2].value, false)
  t.eq(r.records[3].null, true)
  t.eq(r.records[4].null, true)
end)
add("invalid unrelated Boolean preserves complete battery and framing", function()
  for _, h in ipairs({"17 21 06 0B 18 20 64 1C 10 02",
      "1C 10 02 17 21 06 0B 18 20 64"}) do
    local r = decode(h)
    t.eq(r.status, "complete")
    t.eq(r.percent, 100)
    t.eq(r.millivolts, 2822)
    t.eq(#r.issues, 1)
    for _, rec in ipairs(r.records) do
      if rec.tag == 0x1C then
        t.eq(rec.invalid, true)
        t.eq(rec.value, nil)
        t.eq(rec.null, false)
        t.eq(rec.raw, t.bytes("02"))
      end
    end
  end
end)
add("invalid Boolean in battery tag cannot become measurement", function()
  local r = decode("18 10 02 17 21 06 0B")
  t.eq(r.status, "complete")
  t.eq(r.percent, nil)
  t.eq(r.millivolts, 2822)
  t.eq(#r.issues, 1)
end)
add("standard fixed-width opaque types do not block later battery", function()
  local types = {{0xE0,4},{0xE1,4},{0xE2,4},{0xE8,2},{0xE9,2},
    {0xEA,4},{0xF0,8},{0xF1,16}}
  for _, entry in ipairs(types) do
    local dtype, width = entry[1], entry[2]
    local raw = string.rep(string.char(0xAB), width)
    local record = string.char(0x30, dtype) .. raw
    local r = telemetry.decode(record .. t.bytes("18 20 64"))
    t.eq(r.status, "complete")
    t.eq(r.percent, 100)
    t.eq(r.records[1].length, width)
    t.eq(r.records[1].raw, raw)
    t.eq(r.records[1].value, nil)
    local truncated = telemetry.decode(t.bytes("18 20 64") .. record:sub(1, -2))
    t.eq(truncated.status, "truncated")
    t.eq(truncated.percent, nil)
  end
end)
add("string lengths and null sentinels", function()
  local r = decode("01 41 02 18 20 02 42 FF 03 43 01 00 AA 04 44 FF FF 18 20 32")
  t.eq(r.status, "complete")
  t.eq(r.records[1].value, t.bytes("18 20"))
  t.eq(r.records[2].null, true)
  t.eq(r.records[3].value, t.bytes("AA"))
  t.eq(r.records[4].null, true)
  t.eq(r.percent, 50)
end)
add("duplicate conflict rejects entire telemetry", function()
  for _, h in ipairs({"18 20 32 18 20 64", "18 20 32 01 41 FF 01 41 00",
      "18 20 32 18 21 32 00"}) do
    local r = decode(h)
    t.eq(r.status, "ambiguous")
    t.eq(r.percent, nil)
  end
end)
add("identical duplicate is unambiguous", function()
  local r = decode("18 20 32 18 20 32")
  t.eq(r.status, "complete")
  t.eq(r.percent, 50)
end)
add("empty, invalid and oversized inputs", function()
  t.eq(tlv.parse("").status, "complete")
  t.eq(telemetry.decode("").percent, nil)
  t.eq(tlv.parse({}).status, "invalid")
  t.eq(tlv.parse(string.rep("x", tlv.MAX_PAYLOAD + 1)).status, "invalid")
end)
add("all nine canonical setting encodings", function()
  local expected = {
    {"deviceMode", 5, 0x0116, 0x20}, {"doorWindowType", 4, 0x01EB, 0x20},
    {"sensitivity", 10, 0x010C, 0x20}, {"reportInterval", 300, 0x01EC, 0x23},
    {"orientationDetection", false, 0x01F0, 0x10}, {"movementDetection", true, 0x01ED, 0x10},
    {"fallDetection", false, 0x01D8, 0x10}, {"vibrationDetection", true, 0x0107, 0x10},
    {"tripleTapDetection", false, 0x01EF, 0x10},
  }
  t.eq(#settings.order, #expected)
  for i, e in ipairs(expected) do
    t.eq(settings.order[i], e[1])
    local r = assert(settings.encode(e[1], e[2]))
    t.eq(r.attr, e[3])
    t.eq(r.dtype, e[4])
    t.eq(r.value, e[2])
    t.eq(r.endpoint, 1)
    t.eq(r.cluster, 0xFCC0)
    t.eq(r.manufacturer, 0x115F)
    local rejected, reason = settings.encode(e[1], "preserve")
    t.eq(rejected, nil)
    t.eq(reason, "preserve")
  end
end)
add("strict ranges and types; no clamping or calibration", function()
  for _, e in ipairs({{"deviceMode", 4}, {"doorWindowType", 0}, {"doorWindowType", 5},
      {"sensitivity", 0}, {"sensitivity", 11}, {"reportInterval", 4}, {"reportInterval", 301},
      {"reportInterval", 0}, {"reportInterval", 5.5}, {"sensitivity", "5"},
      {"sensitivity", 0/0}, {"sensitivity", math.huge}, {"movementDetection", 0},
      {"movementDetection", "false"}, {"calibrate", 1}}) do
    t.eq(settings.encode(e[1], e[2]), nil, e[1])
  end
  t.eq(assert(settings.encode("deviceMode", 3)).value, 3)
  t.eq(assert(settings.encode("sensitivity", 1)).value, 1)
  t.eq(assert(settings.encode("reportInterval", 5)).value, 5)
end)
add("integer-valued floats normalize to integer subtype", function()
  for _, entry in ipairs({{"deviceMode", 5.0}, {"doorWindowType", 4.0},
      {"sensitivity", 5.0}, {"reportInterval", 300.0}}) do
    local value = assert(settings.encode(entry[1], entry[2])).value
    t.eq(value, entry[2])
    t.eq(math.type(value), "integer")
  end
  t.eq(settings.encode("sensitivity", "5"), nil)
  t.eq(settings.encode("sensitivity", 1e30), nil)
  t.eq(settings.encode("sensitivity", 0/0), nil)
  t.eq(settings.encode("sensitivity", math.huge), nil)
end)
add("mode applicability separate from encoding", function()
  t.eq(settings.applicable("deviceMode", nil), true)
  t.eq(settings.applicable("doorWindowType", 3), true)
  t.eq(settings.applicable("doorWindowType", 5), false)
  t.eq(settings.applicable("movementDetection", nil), false)
  t.eq(settings.applicable("movementDetection", 5), true)
  t.eq(settings.applicable("unknown", 5), false)
end)
t.run(cases)
