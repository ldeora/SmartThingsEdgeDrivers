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
assert(reset.observe_response(s,r,203+reset.GUARD))
assert(s.status=="acknowledged" and s.response_status==0)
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
print("Aqara P100 reset-prevention experiment tests passed")
