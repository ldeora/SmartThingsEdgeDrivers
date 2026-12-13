package.path = "src/?.lua;" .. package.path
local acceleration = require "aqara_p100.acceleration"
local engine = require "aqara_p100.engine"

local function record(cluster, attr, dtype, value, command)
  return {endpoint=1,cluster=cluster,attribute=attr,dtype=dtype,value=value,
    command=command or 0x0A,direction="server_to_client",manufacturer=false,status=0}
end
local movement = record(0x0101,0x0055,0x21,1)
local static_true = record(0xFCC0,0x01F3,0x10,true)
local static_false = record(0xFCC0,0x01F3,0x10,false)
local vibration = record(0x0101,0x0055,0x21,2)
local tap = record(0x0101,0x0055,0x21,0)
local fall = record(0x0101,0x0055,0x21,4)

local e = engine.new()
local state = acceleration.sync(nil, false, e.mode)
assert(state == nil)
local clock = 1760000000
local function ingest(r, enabled)
  clock = clock + 1
  local emissions, obs = engine.ingest(e, r, false)
  state = acceleration.sync(state, enabled, e.mode)
  for _, emission in ipairs(emissions) do
    if emission.kind == "action" then
      local candidate = acceleration.candidate(state, obs)
      if candidate then assert(acceleration.commit(state,candidate,clock)) end
      return candidate, emissions
    end
  end
  return nil, emissions
end
local value, events = ingest(movement, false)
assert(value == nil and events[1].value == "movement")
assert(state == nil)
state = acceleration.sync(state,true,e.mode)
assert(acceleration.describe(state):find("waiting for fresh movement",1,true))
assert(ingest(static_true,true) == nil)
assert(ingest(static_false,true) == nil)
assert(ingest(vibration,true) == nil)
assert(ingest(tap,true) == nil)
assert(ingest(fall,true) == nil)
assert(ingest(record(0x0101,0x0055,0x21,1,0x01),true) == nil)
assert(ingest(movement,true) == "active")
local started = os.date("!%Y-%m-%dT%H:%M:%SZ", clock)
assert(state.active_since == started)
assert(acceleration.describe(state) == "Experimental: active since " .. started
  .. "; awaiting genuine static-true report")
value, events = ingest(movement,true)
assert(value == nil and events[1].value == "movement" and events[1].state_change == true)
assert(state.active_since == started, "repeated movement must not reset active timestamp")
assert(ingest(static_false,true) == nil and state.phase == "active")
assert(ingest(record(0xFCC0,0x01F3,0x10,true,0x01),true) == nil)
assert(ingest(static_true,true) == "inactive")
assert(state.active_since == nil)
assert(ingest(static_true,true) == nil and state.phase == "inactive")
assert(ingest(movement,true) == "active")
state = acceleration.sync(state,false,e.mode)
assert(state.phase == nil and state.last_value == "active" and state.active_since == nil)
assert(acceleration.describe(state) == "Disabled; last native value active may be stale")
state = acceleration.sync(state,true,e.mode)
assert(ingest(static_true,true) == nil)
assert(ingest(movement,true) == "active")
state = acceleration.sync(state,true,e.mode,true)
assert(state.phase == nil and state.last_value == "active" and state.active_since == nil)
assert(ingest(static_true,true) == nil)
assert(ingest(movement,true) == "active")
assert(engine.declare(e,3))
state = acceleration.sync(state,true,e.mode)
assert(not state.eligible and state.phase == nil)
assert(ingest(movement,true) == nil)
assert(ingest(static_true,true) == nil)
assert(engine.declare(e,5))
assert(ingest(movement,true) == "active")
engine.ingest(e,record(0xFCC0,0x0116,0x20,3,0x01),false)
state = acceleration.sync(state,true,e.mode)
assert(e.mode.conflict and state.phase == nil and not state.eligible and state.active_since == nil)
assert(ingest(static_true,true) == nil)
-- Unknown mode plus static alone does not establish object mode.
e = engine.new()
state = acceleration.sync(nil,true,e.mode)
assert(ingest(static_true,true) == nil)
assert(not state.eligible)
assert(ingest(movement,true) == "active")
-- Pair is device-local and not shared.
local other = acceleration.sync(nil,true,e.mode)
assert(acceleration.candidate(other,{kind="action",value="static",report=true,mode=5}) == nil)
-- Failed publication leaves the state uncommitted.
local candidate = acceleration.candidate(other,{kind="action",value="movement",report=true,mode=5})
assert(candidate == "active" and other.phase == nil and other.active_since == nil)
assert(acceleration.candidate(other,{kind="action",value="static",report=true,mode=5}) == nil)
assert(acceleration.commit(other,candidate,math.huge))
assert(acceleration.describe(other):find("active since unknown time",1,true))
print("Aqara P100 experimental acceleration pairing tests passed")
