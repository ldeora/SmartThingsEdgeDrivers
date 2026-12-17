package.path = "src/?.lua;" .. package.path
local time = require "aqara_p100.time_service"
local meta={cluster=0x000A,command=0,direction="client_to_server",manufacturer=false,
  frame_type=0,sequence=85,endpoint=2,destination_endpoint=1,
  profile=0x0104,destination_address=0,source_address=0x1234}
assert(time.valid_request(meta,{0,2,5}))
assert(not time.valid_request(meta,{}))
assert(not time.valid_request(meta,{0,-1}))
meta.frame_type=1; assert(not time.valid_request(meta,{0})); meta.frame_type=0
meta.manufacturer=0x115F; assert(not time.valid_request(meta,{0})); meta.manufacturer=false
meta.direction="server_to_client"; assert(not time.valid_request(meta,{0})); meta.direction="client_to_server"
meta.destination_address=0xFFFF; assert(not time.valid_request(meta,{0})); meta.destination_address=0
local now=time.MIN_CIVIL_TIME+1234
assert(time.MIN_CIVIL_TIME==1704067200)
assert(not time.valid_clock(time.MIN_CIVIL_TIME-1))
assert(time.valid_clock(time.MIN_CIVIL_TIME))
assert(not time.valid_clock(0/0))
assert(not time.valid_clock(math.huge))
assert(not time.valid_clock(nil))
assert(time.response_body({0,2,5},"centralEurope",time.MIN_CIVIL_TIME-1)==nil)
assert(time.response_body({0,2,5},"utc",time.MIN_CIVIL_TIME-1)==nil)
assert(time.response_body({0},"utc",time.MIN_CIVIL_TIME)~=nil)
assert(time.response_body({0,2,5},"observe",now)==nil)
assert(time.response_body({0},"utc",time.ZIGBEE_EPOCH-1)==nil)
assert(time.response_body({0},"utc",time.ZIGBEE_EPOCH+0xFFFFFFFF)==nil)
local expected="\x00\x00\x00\xE2\xD2\xC1\x24\x2D"
  .."\x02\x00\x00\x2B\x00\x00\x00\x00"
  .."\x05\x00\x00\x2B\x00\x00\x00\x00"
  .."\x44\x44\x86"
assert(time.response_body({0,2,5,0x4444},"utc",now)==expected)
local function dst(at, expected)
  local zone,shift=time.offsets("centralEurope",at)
  assert(zone==3600 and shift==expected)
end
dst(1774745999,0)
dst(1774746000,3600)
dst(1792889999,3600)
dst(1792890000,0)
assert(time.response_body({5},"centralEurope",1774746000)==
  "\x05\x00\x00\x2B\x10\x0E\x00\x00")
print("Aqara P100 Time service policy and wire fixtures passed")
