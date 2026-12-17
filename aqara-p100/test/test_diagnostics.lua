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

-- Verbose metadata must never render raw/decoded payload values, including
-- unknown numeric fields and opaque security/address records.
local verbose = diagnostics.verbose_record({
  attribute=0x00F7, dtype=0x41, status=0, value="DO_NOT_LOG_PAYLOAD"
}, {kind="telemetry", telemetry={records={
  {tag=0x01, dtype=0xF0, raw="DO_NOT_LOG_ADDRESS"},
  {tag=0x02, dtype=0xF1, value="DO_NOT_LOG_KEY"},
  {tag=0x03, dtype=0x23, value=123456789}
}}})
assert(verbose:find("0x01/0xF0",1,true))
assert(verbose:find("0x02/0xF1",1,true))
assert(not verbose:find("DO_NOT_LOG",1,true))
assert(not verbose:find("123456789",1,true))

-- Reset cadence is bounded metadata, not raw payload or a predicted schedule.
local state=diagnostics.new()
local matching={kind="resetRequest",matched=true,report=true}
diagnostics.observe_observation(state,matching,100)
assert(state.previous_reset_request_at==nil)
diagnostics.observe_observation(state,matching,130)
assert(state.previous_reset_request_at==100 and state.last_reset_request_at==130)
diagnostics.observe_observation(state,matching,130)
assert(state.reset_request_count==3 and state.previous_reset_request_at==100)
diagnostics.observe_observation(state,{kind="resetRequest",matched=false,report=true},140)
assert(state.last_reset_request_at==130)
local saved=diagnostics.new(diagnostics.snapshot(state))
assert(diagnostics.summary(saved).previous_reset_request_at==100)
diagnostics.observe_observation(saved,matching,90)
assert(saved.previous_reset_request_at==nil and saved.last_reset_request_at==90)
diagnostics.observe_observation(saved,matching,150)
assert(saved.previous_reset_request_at==90)
diagnostics.observe_observation(saved,matching,math.huge)
assert(saved.previous_reset_request_at==90 and saved.last_reset_request_at==150)
print("P100 reset request cadence tests passed")

-- Classification must not fabricate a capability submission.
local p=diagnostics.new()
local obs={kind="contact",value="open",report=true}
diagnostics.observe_observation(p,obs,200)
diagnostics.observe_projection(p,obs,{},nil,200)
assert(p.last_projection.outcome=="suppressed" and p.last_emitted_event==nil)
diagnostics.observe_projection(p,obs,{{kind="contact"}},{contact=false},201)
assert(p.last_projection.outcome=="emit_failed" and p.last_emitted_event==nil)
diagnostics.observe_projection(p,obs,{{kind="contact"}},{contact=true},202)
assert(p.last_projection.outcome=="submitted" and p.last_emitted_event.at==202)
diagnostics.observe_projection(p,{kind="action",value="movement",report=true},
  {{kind="action"},{kind="button"}},{button=true},203)
assert(p.last_projection.outcome=="emit_failed" and p.last_emitted_event.at==202)
assert(diagnostics.summary(diagnostics.new(diagnostics.snapshot(p))).last_emitted_event.at==202)
print("P100 projection evidence tests passed")
