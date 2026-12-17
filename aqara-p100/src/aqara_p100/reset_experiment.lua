-- Bounded Basic FFF0 reset-prevention reply. A matched live request arms a
-- one-shot automatic reply (as an Aqara hub and Zigbee2MQTT answer it); the
-- supervised arm command remains. No queued replay, retries or prevent-leave.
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
  s.last_skipped=nil
  return true
end
function M.interrupt(s)
  if M.armed(s) or M.awaiting(s) then
    s.status,s.deadline="interrupted",nil
    return true
  end
  return false
end
function M.cancel(s)
  if not M.armed(s) then return false end
  s.status,s.deadline="cancelled",nil
  return true
end
local function response_status(r)
  if type(r)~="table" or r.endpoint~=1 or r.cluster~=0 or r.direction~="server_to_client"
      or (r.manufacturer~=false and r.manufacturer~=0x115F) then return nil end
  local status
  if r.command==0x04 and type(r.records)=="table" and #r.records==1 then
    local rec=r.records[1]
    if type(rec)~="table" then return nil end
    if (rec.status==0 and rec.attribute==nil)
        or (rec.status~=0 and rec.attribute==0xFFF0) then status=rec.status end
  elseif r.command==0x0B and r.original_command==0x02 then status=r.status end
  if type(status)~="number" or math.tointeger(status)==nil or status<0 or status>255 then return nil end
  return status
end
function M.observe_response(s,r,now)
  if not s or not valid(now) then return false end
  M.expire(s,now)
  local status=response_status(r)
  if status==nil then return false end
  -- Signature/time correlation, not proof of on-air identity or prevention.
  if M.awaiting(s) then
    -- A successful Default Response is evidence of a generic command
    -- response, not Write Attributes acknowledgment. Keep the original
    -- deadline and slot so a subsequent actual write response can settle.
    if r.command==0x0B and status==0 then
      s.default_success_count=(s.default_success_count or 0)+1
      s.default_success_at,s.default_success_sequence=now,r.sequence
      return false
    end
    s.status,s.deadline=status==0 and "acknowledged" or "zcl_error",nil
    s.response_status,s.response_sequence=status,r.sequence
    s.response_at=now
    return true
  end
  if s.guard_at and s.guard_until and now>=s.guard_at and now<s.guard_until then
    s.unmatched_count=(s.unmatched_count or 0)+1
  end
  return false
end
local function utc(at)
  if not valid(at) then return nil end
  local ok,stamp=pcall(os.date,"!%Y-%m-%dT%H:%M:%SZ",math.floor(at))
  if ok and type(stamp)=="string" then return stamp end
end

function M.describe(s,count,last_at,previous_at)
  if not s and (count or 0)==0 then return nil end
  local result="Matching requests: "..tostring(count or 0)
  local stamp,previous=utc(last_at),utc(previous_at)
  if stamp then result=result.."; last "..stamp end
  if stamp and previous and previous_at<last_at then
    result=result.."; previous "..previous
      ..string.format("; observed interval %.1f s",last_at-previous_at)
  end
  result=result.."; "..(s and s.status or "passive observation only")
  if s and s.automatic then result=result.." (automatic reply)" end
  if s and s.response_status~=nil then result=result..string.format(" (ZCL 0x%02X)",s.response_status) end
  if s and s.default_success_count then
    result=result.."; Default Response success (not acknowledgment): "..s.default_success_count
  end
  if s and s.send_uncertain then result=result.."; local send uncertain" end
  if s and s.last_skipped then result=result.."; skipped: "..s.last_skipped end
  if s and s.unmatched_count then result=result.."; unmatched responses: "..s.unmatched_count end
  return result
end
return M
