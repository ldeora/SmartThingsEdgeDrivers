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

-- Firmware identity read evidence: guard, correlation and rendering.
local ids=diagnostics.new()
for _, attribute in ipairs(diagnostics.IDENTITY_ATTRIBUTES) do
  assert(attribute~=0x0001, "identity read must not satisfy the Basic connectivity probe")
end
assert(diagnostics.identity_read_due(ids,100))
assert(not diagnostics.identity_read_due(ids,0/0))
assert(diagnostics.describe_identity_read(ids)==nil)
local function rec(attribute,status,fields)
  local r={cluster=0x0000,command=0x01,endpoint=1,direction="server_to_client",
    attribute=attribute,status=status,manufacturer=false}
  for k,v in pairs(fields or {}) do r[k]=v end
  return r
end
assert(not diagnostics.observe_identity_record(ids,rec(0x4000,0),101), "no read sent yet")
diagnostics.begin_identity_read(ids,100,"submitted")
assert(not diagnostics.identity_read_due(ids,105))
assert(not diagnostics.identity_read_due(ids,115))
assert(not diagnostics.identity_read_due(ids,129.99))
assert(diagnostics.identity_read_due(ids,130))
assert(diagnostics.identity_read_due(ids,99), "clock rollback must not block forever")
local function stamp(v) return "t"..tostring(v) end
assert(diagnostics.describe_identity_read(ids,stamp)=="ID read #1 submitted @t100, no response observed")
assert(not diagnostics.observe_identity_record(ids,rec(0x0005,0),101))
assert(not diagnostics.observe_identity_record(ids,rec(0x0001,0),101))
assert(not diagnostics.observe_identity_record(ids,rec(0x4000,0,{command=0x0A}),101))
assert(not diagnostics.observe_identity_record(ids,rec(0x4000,0,{cluster=0xFCC0}),101))
assert(not diagnostics.observe_identity_record(ids,rec(0x4000,0,{direction="client_to_server"}),101))
assert(not diagnostics.observe_identity_record(ids,rec(0x4000,0,{endpoint=2}),101))
assert(not diagnostics.observe_identity_record(ids,rec(0x4000,0,{manufacturer=0x1234}),101))
assert(not diagnostics.observe_identity_record(ids,rec(0x4000,0),99))
assert(not diagnostics.observe_identity_record(ids,rec(0x4000,256),101))
assert(not diagnostics.observe_identity_record(ids,rec(0x4000,0),100+diagnostics.IDENTITY_RESPONSE_WINDOW+1))
assert(diagnostics.observe_identity_record(ids,rec(0x4000,0,{dtype=0x42,value="0.0.0_0025"}),102))
assert(diagnostics.observe_identity_record(ids,rec(0x0006,0x86),102))
assert(diagnostics.observe_firmware(ids,0x4000,0x42,"different cached build",0))
ids=diagnostics.new(diagnostics.snapshot(ids))
assert(diagnostics.describe_identity_read(ids,stamp)
  =="ID read #1 submitted @t100, last observed @t102 | SW build=0.0.0_0025 date=ZCL 0x86 stack=- HW=-")
assert(diagnostics.observe_identity_record(ids,rec(0x0002,0),103))
assert(diagnostics.describe_identity_read(ids,stamp):find("stack=invalid",1,true),
  "success without a decodable value must not look like a valid observation")
for _,bad in ipairs({"","  ","bad\0build",string.rep("x",65)}) do
  assert(diagnostics.observe_identity_record(ids,rec(0x4000,0,{dtype=0x42,value=bad}),104))
  assert(ids.identity_read.values["4000"]==nil)
  assert(diagnostics.describe_identity_read(ids,stamp):find("SW build=invalid",1,true))
end
assert(diagnostics.observe_identity_record(ids,rec(0x0002,0,{dtype=0x20,value=0}),105))
assert(ids.identity_read.values["0002"]==0)
assert(diagnostics.observe_identity_record(ids,rec(0x0002,0x86),106))
assert(ids.identity_read.values["0002"]==nil)
diagnostics.begin_identity_read(ids,200,"send_uncertain")
assert(not diagnostics.observe_identity_record(ids,rec(0x4000,0),201))
assert(diagnostics.describe_identity_read(ids,stamp)=="ID read #2 send_uncertain @t200")
local restored=diagnostics.summary(diagnostics.new(diagnostics.snapshot(ids)))
assert(restored.identity_read.count==2 and restored.identity_read.outcome=="send_uncertain")
print("P100 firmware identity read tests passed")

-- Silence note: ages refer to the last check-in, and a report after it,
-- or less than an hour before it, clears the note.
local H=3600
local quiet=diagnostics.new()
assert(diagnostics.describe_silence(quiet)==nil,"no check-in, no note")
quiet.last_telemetry_report_at=100*H
assert(diagnostics.describe_silence(quiet)=="no open/close or action recorded")
quiet.last_commissioning_policy={policy="native",at=94*H}
assert(diagnostics.describe_silence(quiet)=="no open/close or action since pairing 6 h ago")
diagnostics.observe_observation(quiet,{kind="contact",value="open",report=false},99*H)
assert(diagnostics.describe_silence(quiet)=="no open/close or action since pairing 6 h ago",
  "a read response is not a report")
quiet.last_commissioning_policy.at=67*H
diagnostics.observe_observation(quiet,{kind="contact",value="open",report=true},91*H-1)
assert(diagnostics.describe_silence(quiet)=="no open/close or action for 9 h; paired 33 h ago")
quiet=diagnostics.new(diagnostics.snapshot(quiet))
assert(diagnostics.describe_silence(quiet)=="no open/close or action for 9 h; paired 33 h ago",
  "the note must survive a restart")
diagnostics.observe_telemetry(quiet,{status="invalid"},110*H,true)
diagnostics.observe_telemetry(quiet,{status="complete"},110*H,false)
assert(diagnostics.describe_silence(quiet)=="no open/close or action for 9 h; paired 33 h ago",
  "only a complete check-in report moves the reference time")
quiet.last_commissioning_policy.at=95*H
assert(diagnostics.describe_silence(quiet)=="no open/close or action since pairing 5 h ago",
  "reports from before a new pairing do not count")
quiet.last_commissioning_policy.at=200*H
assert(diagnostics.describe_silence(quiet)=="no open/close or action for 9 h",
  "a pairing time after the check-in is not usable")
quiet.last_commissioning_policy=nil
diagnostics.observe_observation(quiet,{kind="action",value="vibration",report=true},99*H)
assert(diagnostics.describe_silence(quiet)=="no open/close or action for 1 h",
  "the newer of both report kinds counts")
diagnostics.observe_observation(quiet,{kind="action",value="vibration",report=true},99*H+1)
assert(diagnostics.describe_silence(quiet)==nil)
diagnostics.observe_observation(quiet,{kind="contact",value="closed",report=true},101*H)
assert(diagnostics.describe_silence(quiet)==nil,"a report after the check-in clears the note")
print("P100 silence note tests passed")
