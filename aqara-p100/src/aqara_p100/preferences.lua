-- Explicit SmartThings preference-change normalization.
-- Defaults are non-writing sentinels; a missing previous value is never intent.
local settings = require "aqara_p100.settings"

local M = {}

local ENUMS = {
  deviceMode = {
    preserve = "preserve",
    doorWindow = 3,
    object = 5
  },
  doorWindowType = {
    preserve = "preserve",
    casement = 1,
    hopper = 2,
    composite = 3,
    hingedDoor = 4
  },
  sensitivity = {
    preserve = "preserve",
    ["1"] = 1, ["2"] = 2, ["3"] = 3, ["4"] = 4, ["5"] = 5,
    ["6"] = 6, ["7"] = 7, ["8"] = 8, ["9"] = 9, ["10"] = 10
  },
  orientationDetection = { preserve = "preserve", enabled = true, disabled = false },
  movementDetection = { preserve = "preserve", enabled = true, disabled = false },
  fallDetection = { preserve = "preserve", enabled = true, disabled = false },
  vibrationDetection = { preserve = "preserve", enabled = true, disabled = false },
  tripleTapDetection = { preserve = "preserve", enabled = true, disabled = false }
}

local function integer(value)
  if type(value) == "number" then return math.tointeger(value) end
  if type(value) == "string" and value:match("^%d+$") then
    return math.tointeger(tonumber(value))
  end
  return nil
end

function M.normalize(name, raw)
  if name == "reportInterval" then
    local value = integer(raw)
    if value == 0 then return "preserve" end
    if value and value >= 5 and value <= 300 then return value end
    return nil, "expected 0 (preserve) or an integer from 5 through 300"
  end

  local options = ENUMS[name]
  if not options then return nil, "unknown preference" end
  if type(raw) == "number" then raw = tostring(raw) end
  if type(raw) ~= "string" then return nil, "expected an enumeration value" end
  local value = options[raw]
  if value == nil then return nil, "unsupported preference value" end
  return value
end

function M.collect(device, args)
  local changes, issues = {}, {}
  local old_prefs = args and args.old_st_store and args.old_st_store.preferences
  local new_prefs = device and device.preferences
  if type(new_prefs) ~= "table" then
    return changes, issues
  end
  if type(old_prefs) ~= "table" then old_prefs = {} end

  for _, name in ipairs(settings.order) do
    local old_raw, new_raw = old_prefs[name], new_prefs[name]
    local new_value, reason
    if new_raw ~= nil then
      new_value, reason = M.normalize(name, new_raw)
      -- Rebuild rejection status from every current preference on every
      -- settings update. An unrelated change or no-op must not hide a value
      -- that is still invalid in the app.
      if new_value == nil then
        issues[#issues + 1] = { name = name, reason = reason }
      end
    end

    -- Missing old values occur during initial setup and metadata migration.
    -- They are deliberately not interpreted as a user selection.
    if old_raw ~= nil and new_raw ~= nil and old_raw ~= new_raw then
      local old_value = M.normalize(name, old_raw)
      if new_value == nil then
        -- Already reported above from the current value.
      elseif old_value == nil
          and not (name == "reportInterval" and integer(old_raw) ~= nil) then
        issues[#issues + 1] = {
          name = name,
          reason = "previous preference value is unrecognized; no intent inferred"
        }
      elseif old_value ~= new_value then
        changes[#changes + 1] = { name = name, value = new_value }
      end
    end
  end

  return changes, issues
end

return M
