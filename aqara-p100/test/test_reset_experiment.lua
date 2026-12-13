package.path = "src/?.lua;" .. package.path
local reset = require "aqara_p100.reset_experiment"
assert(not reset.arm(nil,1,false))
assert(reset.describe(nil,0)==nil)
local s=assert(reset.arm(nil,10,true))
assert(not reset.arm(s,11,true))
assert(reset.cancel(s) and not reset.cancel(s))
s=assert(reset.arm(s,12,true))
assert(reset.expire(s,12+reset.ARM_TTL))
assert(s.status=="arm_expired")
-- Expiry without transmission incurs no guard.
local immediately=assert(reset.arm(s,12+reset.ARM_TTL,true))
assert(reset.cancel(immediately))
s=assert(reset.arm(s,200,true))
assert(reset.reserve(s,201,42))
assert(not reset.cancel(s))
assert(not reset.arm(s,202,true))
local r={endpoint=1,cluster=0,direction="server_to_client",manufacturer=0x115F,
  command=0x04,records={{status=0}},sequence=43}
r.cluster=0xFCC0
assert(not reset.observe_response(s,r,202))
r.cluster=0
r.records={{status=0x86,attribute=0x0001}}
assert(not reset.observe_response(s,r,202))
r.records={{status=0x86,attribute=0xFFF0}}
assert(reset.observe_response(s,r,202))
assert(s.status=="zcl_error" and s.response_status==0x86)
assert(not reset.arm(s,203,true))
assert(not reset.observe_response(s,r,203) and s.unmatched_count==1)
s=assert(reset.arm(s,201+reset.GUARD,true))
assert(reset.reserve(s,202+reset.GUARD,44))
r.command=0x0B;r.original_command=0;r.status=0
assert(not reset.observe_response(s,r,203+reset.GUARD))
r.original_command=0x02;r.manufacturer=false
local deadline=s.deadline
assert(not reset.observe_response(s,r,203+reset.GUARD))
assert(s.status=="awaiting_response" and s.deadline==deadline)
assert(s.default_success_count==1 and s.response_status==nil)
assert(reset.describe(s,2,203,200):find("Default Response success (not acknowledgment): 1",1,true))
r.command=0x04;r.records={{status=0}}
assert(reset.observe_response(s,r,204+reset.GUARD))
assert(s.status=="acknowledged" and s.response_status==0)
assert(s.default_success_count==1)
-- A successful Default Response by itself does not settle the write.
local only_default=assert(reset.arm(nil,100,true))
assert(reset.reserve(only_default,101))
r.command=0x0B;r.original_command=0x02;r.status=0
assert(not reset.observe_response(only_default,r,102))
assert(reset.expire(only_default,111))
assert(only_default.status=="response_timeout" and only_default.default_success_count==1)
assert(reset.describe(only_default,2,102,100):find("response_timeout",1,true))
local default_error=assert(reset.arm(nil,100,true))
assert(reset.reserve(default_error,101))
r.status=0x81
assert(reset.observe_response(default_error,r,102))
assert(default_error.status=="zcl_error" and default_error.response_status==0x81)
r.status=0
s=assert(reset.arm(nil,100,true))
assert(reset.reserve(s,101))
assert(reset.interrupt(s) and not reset.arm(s,102,true))
assert(not reset.arm(s,1,true) and s.guard_until==1+reset.GUARD)
s=assert(reset.arm(nil,100,true))
assert(reset.reserve(s,101))
assert(not reset.observe_response(s,r,101+reset.RESPONSE_TIMEOUT))
assert(s.status=="response_timeout" and s.unmatched_count==1)
s=assert(reset.arm(nil,100,true))
assert(reset.interrupt(s) and s.status=="interrupted")
s=assert(reset.arm(nil,100,true))
assert(reset.reserve(s,101))
assert(reset.expire(s,1) and s.guard_until==1+reset.GUARD)
assert(s.status=="clock_rollback")
assert(reset.describe(nil,2,60,0)=="Matching requests: 2; last 1970-01-01T00:01:00Z; previous 1970-01-01T00:00:00Z; observed interval 60.0 s; passive observation only")
assert(not reset.describe(nil,2,0,60):find("observed interval",1,true))
assert(not reset.describe(nil,2,60,60):find("observed interval",1,true))
print("Aqara P100 reset-prevention experiment tests passed")
