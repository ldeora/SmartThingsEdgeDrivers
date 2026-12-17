package.path = "src/?.lua;" .. package.path

local preferences = require "aqara_p100.preferences"
local settings = require "aqara_p100.settings"

local function eq(actual, expected, label)
  assert(actual == expected,
    (label or "value") .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
end

eq(#settings.order, 9, "canonical setting count")
eq(preferences.normalize("deviceMode", "doorWindow"), 3)
eq(preferences.normalize("deviceMode", "object"), 5)
eq(preferences.normalize("deviceMode", "preserve"), "preserve")
eq(preferences.normalize("doorWindowType", "casement"), 1)
eq(preferences.normalize("doorWindowType", "hopper"), 2)
eq(preferences.normalize("doorWindowType", "composite"), 3)
eq(preferences.normalize("doorWindowType", "hingedDoor"), 4)
eq(preferences.normalize("sensitivity", "10"), 10)
eq(preferences.normalize("reportInterval", 0), "preserve")
eq(preferences.normalize("reportInterval", "5"), 5)
eq(preferences.normalize("reportInterval", 300), 300)
eq(preferences.normalize("orientationDetection", "disabled"), false)
eq(preferences.normalize("movementDetection", "enabled"), true)
eq(preferences.normalize("fallDetection", "disabled"), false)
eq(preferences.normalize("vibrationDetection", "enabled"), true)
eq(preferences.normalize("tripleTapDetection", "disabled"), false)

for _, value in ipairs({ 1, 2, 3, 4, 301, 5.5, "5.0", "preserve" }) do
  local normalized = preferences.normalize("reportInterval", value)
  eq(normalized, nil, "invalid report interval " .. tostring(value))
end
eq(preferences.normalize("sensitivity", "11"), nil, "sensitivity upper bound")
eq(preferences.normalize("doorWindowType", "unknown"), nil, "door/window enum")

local all = {
  deviceMode = "doorWindow", doorWindowType = "hingedDoor", sensitivity = "10",
  reportInterval = 300, orientationDetection = "disabled", movementDetection = "enabled",
  fallDetection = "disabled", vibrationDetection = "enabled", tripleTapDetection = "disabled"
}
local old = {
  deviceMode = "preserve", doorWindowType = "preserve", sensitivity = "preserve",
  reportInterval = 0, orientationDetection = "preserve", movementDetection = "preserve",
  fallDetection = "preserve", vibrationDetection = "preserve", tripleTapDetection = "preserve"
}
local changes, issues = preferences.collect({ preferences = all }, {
  old_st_store = { preferences = old }
})
eq(#changes, 9, "explicit preference changes")
eq(#issues, 0, "valid preference issues")
local expected = {
  deviceMode = 3, doorWindowType = 4, sensitivity = 10, reportInterval = 300,
  orientationDetection = false, movementDetection = true, fallDetection = false,
  vibrationDetection = true, tripleTapDetection = false
}
for _, change in ipairs(changes) do eq(change.value, expected[change.name], change.name) end

changes, issues = preferences.collect({ preferences = all }, {})
eq(#changes, 0, "missing old store must not create intent")
eq(#issues, 0, "missing old store issues")
changes, issues = preferences.collect({ preferences = all }, {
  old_st_store = { preferences = {} }
})
eq(#changes, 0, "missing previous values must not create intent")

local same = { preferences = { sensitivity = "5" } }
changes = preferences.collect(same, { old_st_store = { preferences = { sensitivity = 5 } } })
eq(#changes, 0, "equivalent enum representations are unchanged")

changes, issues = preferences.collect(
  { preferences = { sensitivity = "preserve" } },
  { old_st_store = { preferences = { sensitivity = "5" } } })
eq(#changes, 1, "preserve cancellation")
eq(changes[1].value, "preserve", "preserve sentinel")

changes, issues = preferences.collect(
  { preferences = { reportInterval = 4 } },
  { old_st_store = { preferences = { reportInterval = 0 } } })
eq(#changes, 0, "invalid report interval not queued")
eq(#issues, 1, "invalid report interval diagnostic")
eq(issues[1].name, "reportInterval")

-- Rejections are rebuilt from the complete current preference set, not just
-- the preference that changed in this infoChanged event.
changes, issues = preferences.collect(
  { preferences = { reportInterval = 3, sensitivity = "6" } },
  { old_st_store = { preferences = { reportInterval = 3, sensitivity = "5" } } })
eq(#changes, 1, "unrelated sensitivity change remains explicit")
eq(changes[1].name, "sensitivity")
eq(#issues, 1, "invalid interval remains visible after unrelated change")
eq(issues[1].name, "reportInterval")

changes, issues = preferences.collect(
  { preferences = { reportInterval = 3, sensitivity = "6" } },
  { old_st_store = { preferences = { reportInterval = 3, sensitivity = "6" } } })
eq(#changes, 0, "no-op preference update creates no intent")
eq(#issues, 1, "no-op update does not clear current rejection")
eq(issues[1].name, "reportInterval")

-- A correctly typed but out-of-range previous interval is recoverable: the
-- tester can correct 3 directly to 10 without an unnecessary third change.
changes, issues = preferences.collect(
  { preferences = { reportInterval = 10 } },
  { old_st_store = { preferences = { reportInterval = 3 } } })
eq(#changes, 1, "corrected report interval queues immediately")
eq(changes[1].name, "reportInterval")
eq(changes[1].value, 10)
eq(#issues, 0, "corrected interval clears rejection")
changes, issues = preferences.collect(
  { preferences = { reportInterval = 10 } },
  { old_st_store = { preferences = { reportInterval = "3" } } })
eq(#changes, 1, "string-typed invalid interval is recoverable")
eq(changes[1].value, 10)
eq(#issues, 0)
changes, issues = preferences.collect(
  { preferences = { reportInterval = 10 } },
  { old_st_store = { preferences = { reportInterval = "three" } } })
eq(#changes, 0, "untyped previous interval remains conservative")
eq(#issues, 1, "untyped previous interval is diagnosed")

changes, issues = preferences.collect(
  { preferences = { experimentalAcceleration = true, verboseDiagnostics = true,
    experimentalRequestWake=true, commissioningPolicy="bindReport", timeResponsePolicy="centralEurope",
    connectivityProbe="identify" } },
  { old_st_store = { preferences = { experimentalAcceleration = false, verboseDiagnostics = false,
    experimentalRequestWake=false, commissioningPolicy="native", timeResponsePolicy="observe",
    connectivityProbe="mode" } } })
eq(#changes, 0, "experimental local preferences never queue hardware writes")
eq(#issues, 0)

changes, issues = preferences.collect(
  { preferences = { remoteCalibration = "calibrate", calibrate = 1 } },
  { old_st_store = { preferences = { remoteCalibration = "preserve", calibrate = 0 } } })
eq(#changes, 0, "fabricated calibration preference creates no intent")
eq(#issues, 0)

print("Aqara P100 explicit preference tests passed")
