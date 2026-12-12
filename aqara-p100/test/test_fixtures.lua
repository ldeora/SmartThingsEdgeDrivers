local t = require "test.support"
local fixtures = require "test.fixtures.zigbee"
local by_id, cases = {}, {}
local function add(name, fn) cases[#cases + 1] = {name, fn} end

add("strict hex helper rejects invalid input", function()
  for _, input in ipairs({"", "  ", "F", "0000", "0xAA", "GG", "AA, BB"}) do
    t.eq(pcall(t.bytes, input), false, "reject " .. input)
  end
  t.eq(t.bytes("00 ff"), string.char(0, 255), "binary bytes")
end)

for _, fixture in ipairs(fixtures) do
  assert(not by_id[fixture.id], "duplicate fixture id " .. fixture.id)
  by_id[fixture.id] = fixture
  add(fixture.id .. " metadata and bytes", function()
    assert(fixture.evidence == "external" or fixture.evidence == "synthetic")
    if fixture.evidence == "external" then
      assert(type(fixture.source) == "string" and fixture.source:match("^https://"))
    end
    assert(fixture.endpoint == 1 or fixture.endpoint == 2)
    assert(type(fixture.cluster) == "number")
    local bytes = t.bytes(fixture.hex)
    t.eq(#bytes, fixture.length, "length")
    if fixture.kind == "zcl" then
      local control = bytes:byte(1)
      t.eq(control & 3, 0, "global frame type")
      local has_mfg = (control & 4) ~= 0
      t.eq(has_mfg, fixture.manufacturer ~= false, "manufacturer flag")
      local i = 2
      if has_mfg then
        t.eq(bytes:byte(2) + 256 * bytes:byte(3), fixture.manufacturer, "manufacturer")
        i = 4
      end
      t.eq((control & 8) ~= 0 and "server_to_client" or "client_to_server",
        fixture.direction, "direction")
      t.eq(bytes:byte(i), fixture.sequence, "sequence")
      t.eq(bytes:byte(i + 1), fixture.command, "command")
      assert(#bytes > i + 1, "missing command body")
    else
      t.eq(fixture.kind, "tlv", "kind")
      t.eq(fixture.attribute, 0x00F7, "attribute")
    end
  end)
end

add("published telemetry exact battery bytes and hypothesis tags", function()
  local data = t.bytes(by_id["published-p100-00f7"].hex)
  -- Fixed positions in this published example, not a general TLV decoder.
  t.eq(data:sub(12, 17), t.bytes("0D 23 15 00 00 00"), "tag 0D")
  t.eq(data:sub(21, 24), t.bytes("17 21 06 0B"), "voltage bytes")
  t.eq(data:sub(25, 27), t.bytes("18 20 64"), "percentage bytes")
  t.eq(data:sub(35, 37), t.bytes("65 20 05"), "tag 65")
end)

add("action report and sticky read have distinct command IDs", function()
  local report = t.bytes(by_id["synthetic-action-report"].hex)
  local read = t.bytes(by_id["synthetic-sticky-action-read"].hex)
  t.eq(report:byte(3), 0x0A, "report")
  t.eq(read:byte(3), 0x01, "read")
  t.eq(report:sub(-2), read:sub(-2), "same stored value")
end)

add("reset examples have matching octet-string values", function()
  local a = t.bytes(by_id["synthetic-reset-prefix"].hex)
  local b = t.bytes(by_id["synthetic-reset-prefix-no-manufacturer"].hex)
  t.eq(a:sub(6), b:sub(4), "same attribute record")
  t.eq(a:sub(6), t.bytes("F0 FF 41 09 AA 10 05 41 87 01 01 10 00"), "record")
end)
t.run(cases)
