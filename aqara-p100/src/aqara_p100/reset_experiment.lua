-- Bounded, explicitly armed Basic FFF0 intervention. S11 pinned protocol
-- facts only; no queued replay, automatic retries or prevent-leave behavior.
local cfg = require "aqara_p100.configuration"
local M = { ARM_TTL=120, RESPONSE_TIMEOUT=cfg.RESPONSE_TIMEOUT,
  GUARD=cfg.RESPONSE_TIMEOUT+cfg.LATE_GUARD }
local function valid(now)
  return type(now)=="number" and now==now and now>=0 and now<math.huge
end
function M.awaiting(s) return s and s.status=="awaiting_response" or false end
function M.armed(s) return s and s.status=="armed" or false end
function M.expire(s,now)
  if not s or not valid(now) then return false end
  if not M.armed(s) and not M.awaiting(s) then return false end
  if now<s.phase_at then
    if s.guard_until then s.guard_at,s.guard_until=now,now+M.GUARD end
    s.status,s.deadline="clock_rollback",nil
  elseif now>=s.deadline then
    s.status,s.deadline=M.armed(s) and "arm_expired" or "response_timeout",nil
  else return false end
  return true
end
function M.arm(previous,now,observed)
  if not valid(now) then return nil,"invalid clock" end
  M.expire(previous,now)
  if M.armed(previous) or M.awaiting(previous) then return nil,"experiment active" end
  if not observed then return nil,"no prior matching passive request" end
  if previous and previous.guard_at and now<previous.guard_at then
    previous.guard_at,previous.guard_until=now,now+M.GUARD
  end
  if previous and previous.guard_until and now<previous.guard_until then
    return nil,"late response guard"
  end
  return {id=(previous and previous.id or 0)+1,status="armed",phase_at=now,
    deadline=now+M.ARM_TTL}
end
function M.reserve(s,now,seq)
  M.expire(s,now)
  if not M.armed(s) or not valid(now) then return false end
  s.status,s.phase_at,s.deadline="awaiting_response",now,now+M.RESPONSE_TIMEOUT
  s.guard_at,s.guard_until=now,now+M.GUARD
  s.sequence_hint=seq
  return true
end
function M.interrupt(s)
  if M.armed(s) or M.awaiting(s) then
    s.status,s.deadline="interrupted",nil
    return true
  end
  return false
end
function M.response(s,r,now)
  if not M.awaiting(s) or M.expire(s,now) or not valid(now) then return false end
  if r.endpoint~=1 or r.cluster~=0 or r.direction~="server_to_client"
      or (r.manufacturer~=false and r.manufacturer~=0x115F) then return false end
  local status
  if r.command==0x04 and type(r.records)=="table" and #r.records==1 then
    local rec=r.records[1]
    if rec.attribute==0xFFF0 or (rec.attribute==nil and rec.status==0) then status=rec.status end
  elseif r.command==0x0B and r.original_command==0x02 then status=r.status end
  if type(status)~="number" or math.tointeger(status)==nil or status<0 or status>255 then return false end
  -- Signature/time correlation, not proof of on-air identity or prevention.
  s.status,s.deadline=status==0 and "acknowledged" or "zcl_error",nil
  s.response_status,s.response_sequence=status,r.sequence
  return true
end
function M.describe(s,count,last_at)
  if not s and (count or 0)==0 then return nil end
  local result="Matching requests: "..tostring(count or 0)
  if type(last_at)=="number" and last_at>=0 and last_at<math.huge then
    local ok,stamp=pcall(os.date,"!%Y-%m-%dT%H:%M:%SZ",math.floor(last_at))
    if ok and stamp then result=result.."; last "..stamp end
  end
  result=result.."; "..(s and s.status or "passive observation only")
  if s and s.response_status~=nil then result=result..string.format(" (ZCL 0x%02X)",s.response_status) end
  if s and s.send_uncertain then result=result.."; local send uncertain" end
  return result
end
return M
