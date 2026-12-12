-- Test-only helpers; not a Zigbee parser or SDK mock.
local M = {}
function M.eq(actual, expected, label)
  assert(actual == expected, string.format("%s: expected %s, got %s",
    label or "value", tostring(expected), tostring(actual)))
end
function M.bytes(hex)
  assert(type(hex) == "string", "hex must be a string")
  local result = {}
  for token in hex:gmatch("%S+") do
    assert(token:match("^%x%x$"), "invalid byte: " .. token)
    result[#result + 1] = string.char(tonumber(token, 16))
  end
  assert(#result > 0, "empty hex")
  return table.concat(result)
end
function M.run(cases)
  local passed, failed = 0, 0
  for _, case in ipairs(cases) do
    local ok, err = xpcall(case[2], debug.traceback)
    if ok then
      passed = passed + 1
      print("PASS " .. case[1])
    else
      failed = failed + 1
      io.stderr:write("FAIL " .. case[1] .. "\n" .. tostring(err) .. "\n")
    end
  end
  print(string.format("%d passed, %d failed", passed, failed))
  if failed > 0 then os.exit(1) end
end
return M
