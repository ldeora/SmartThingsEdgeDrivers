-- Pure per-device transaction policy. Time is supplied by the adapter in
-- seconds (durable wall-clock for the late-response signature guard). The SDK
-- ZCL sequence field is only a diagnostic hint, never transaction identity.
-- No sends, timers, SDK objects, or automatic preference application here.
local settings = require "aqara_p100.settings"
local M = { MAX_ATTEMPTS=4, WAKE_GAP=3, WAKE_WINDOW=2, RESPONSE_TIMEOUT=10, LATE_GUARD=120, CLOCK_ROLLBACK=10 }
local RESPONSE_GUARD_VERSION = 1

local function response_key(item)
  return string.format("%02X/%04X/%04X",
    item.endpoint, item.cluster, item.manufacturer)
end
local function copy(t)
  if type(t) ~= "table" then return t end
  local out = {}; for k,v in pairs(t) do out[k]=copy(v) end; return out
end
local function valid_time(n)
  return type(n)=="number" and n==n and n>=0 and n<math.huge
end
function M.new(saved)
  local state = saved and copy(saved) or {entries={}, revision=0}
  state.entries = state.entries or {}
  state.revision = state.revision or 0
  -- Old snapshots stored a sequence-number quarantine. It is not meaningful
  -- for response correlation and must not be reinterpreted as a signature.
  if state.response_guard_version ~= RESPONSE_GUARD_VERSION then
    state.response_guard = {}
    state.response_guard_version = RESPONSE_GUARD_VERSION
  else
    state.response_guard = state.response_guard or {}
  end
  state.guard = nil -- discard legacy sequence-keyed quarantine
  -- No live transaction/wake restored. An interrupted attempt is uncertain.
  for _, e in pairs(state.entries) do
    if e.desired ~= nil and not e.failed and e.ack_revision ~= e.revision
        and e.verified_revision ~= e.revision and e.attempts >= M.MAX_ATTEMPTS then
      e.failed = "attempt budget exhausted"
    end
  end
  return {durable=state, outstanding=nil, wake=nil, last_rx=state.last_attempt_at,
    last_time=state.last_attempt_at}
end
function M.snapshot(s) return copy(s.durable) end

-- In-memory rollback checkpoint. Unlike new(saved), this preserves ephemeral
-- wake timing and inferred mode context when a reservation is not committed.
function M.checkpoint(s) return copy(s) end
function M.restore(checkpoint) return copy(checkpoint) end
local function entry(s,name)
  local e=s.durable.entries[name]
  if not e then e={attempts=0}; s.durable.entries[name]=e end
  return e
end
local function revision(s)
  s.durable.revision=s.durable.revision+1
  return s.durable.revision
end
function M.request(s,name,value)
  local encoded, reason=settings.encode(name,value)
  if not encoded and reason~="preserve" then return nil,reason end
  local e=entry(s,name)
  local desired=encoded and encoded.value
  if e.desired==desired then return nil,"unchanged" end
  e.revision=revision(s)
  e.desired,e.attempts,e.failed,e.last_error=desired,0,nil,nil
  -- Old acknowledged/observed data remains diagnostic, not current success.
  return e.revision
end
function M.retry(s,name)
  local e=s.durable.entries[name]
  if not e or e.desired==nil or not e.failed then return nil,"not failed" end
  if s.outstanding and s.outstanding.name==name then return nil,"outstanding" end
  e.revision=revision(s); e.attempts=0; e.failed=nil; e.last_error=nil
  return e.revision
end
local function pending(e)
  return e and e.desired~=nil and not e.failed and e.ack_revision~=e.revision
    and e.verified_revision~=e.revision and e.attempts<M.MAX_ATTEMPTS
end
local function settle(s,tx,err,terminal)
  local e=s.durable.entries[tx.name]
  if e and e.revision==tx.revision then
    e.last_error=err
    if err and e.verified_revision~=e.revision and (terminal or e.attempts>=M.MAX_ATTEMPTS) then
      e.failed=err
    end
  end
  s.outstanding=nil
end
local function tick(s, now)
  if not valid_time(now) then return false end
  if s.last_time and now < s.last_time then
    if s.last_time-now <= M.CLOCK_ROLLBACK then return false end
    -- Discard the live attempt as uncertain, never acknowledge it later.
    if s.outstanding then settle(s,s.outstanding,"clock rollback",false) end
    s.wake,s.last_rx=nil,now
    -- Rebase every retained quarantine conservatively, with a finite cap.
    local limit=now+M.RESPONSE_TIMEOUT+M.LATE_GUARD
    for key in pairs(s.durable.response_guard) do s.durable.response_guard[key]=limit end
    s.durable.last_attempt_at=now
    s.durable.clock_rollbacks=(s.durable.clock_rollbacks or 0)+1
  end
  s.last_time=now
  return true
end
function M.expire(s,now,expected)
  local tx=s.outstanding
  -- Reject stale callbacks before ticking the clock: an old timer must not
  -- mutate or settle a newer transaction, even if the wall clock moved back.
  if expected and (not tx or expected.name~=tx.name
      or expected.revision~=tx.revision or expected.attempt~=tx.attempt
      or expected.deadline~=tx.deadline) then
    return nil,"stale timeout"
  end
  if not tick(s,now) then return nil,"invalid clock" end
  tx=s.outstanding
  if expected and not tx then return nil,"clock rollback" end
  if expected and (expected.name~=tx.name
      or expected.revision~=tx.revision or expected.attempt~=tx.attempt
      or expected.deadline~=tx.deadline) then
    return nil,"stale timeout"
  end
  if tx and now>=tx.deadline then
    settle(s,tx,"timeout",false)
    return copy(tx),"timeout"
  end
end
-- Call only on eligible unsolicited application traffic, never on a response.
-- Continuous bursts are grouped by gap since the last eligible frame.
function M.wake(s,now)
  if not tick(s,now) then return false end
  M.expire(s,now)
  if not s.last_rx or now-s.last_rx>=M.WAKE_GAP then s.wake={start=now,used=false} end
  s.last_rx=now
  return true
end
-- H34 uses the same wake budget, without reserving a setting transaction.
function M.consume_wake(s,now)
  if not tick(s,now) then return nil,"invalid clock" end
  M.expire(s,now)
  if s.outstanding then return nil,"outstanding" end
  if not s.wake or s.wake.used or now-s.wake.start>M.WAKE_WINDOW then return nil,"no wake" end
  s.wake.used=true
  s.durable.last_attempt_at=now
  return true
end
function M.candidate(s,name,authorized_mode)
  local e=s.durable.entries[name]
  if not pending(e) then return nil end
  local item=assert(settings.encode(name,e.desired))
  local mode=s.durable.entries.deviceMode
  if item.required_mode and not (authorized_mode==item.required_mode
      and (not mode or mode.desired==nil or (mode.desired==authorized_mode
      and not pending(mode) and not mode.failed))) then return nil end
  item.revision=e.revision
  return item
end
function M.response_guarded(s,item,now)
  if type(item)~="table" or not valid_time(now) then return false end
  local until_time=s.durable.response_guard[response_key(item)]
  return until_time ~= nil and now < until_time
end
function M.next(s,now,authorized_mode)
  if not tick(s,now) then return nil,"invalid clock" end
  M.expire(s,now)
  if s.outstanding then return nil,"outstanding" end
  if not s.wake or s.wake.used or now-s.wake.start>M.WAKE_WINDOW then return nil,"no wake" end
  for _,name in ipairs(settings.order) do
    local item=M.candidate(s,name,authorized_mode)
    if item then
      if M.response_guarded(s,item,now) then return nil,"response quarantined" end
      return item
    end
  end
  return nil,"nothing applicable"
end
-- SDK adapter: build the typed frame, retain its header sequence only as
-- diagnostic evidence, reserve, persist, THEN send exactly this frame once.
-- Reservation counts a possible transmission even if local send later fails.
function M.reserve(s,item,seq_hint,now,authorized_mode)
  if seq_hint ~= nil and (type(seq_hint)~="number" or math.tointeger(seq_hint)==nil
      or seq_hint<0 or seq_hint>255) then return nil,"sequence hint" end
  local next_item, reason=M.next(s,now,authorized_mode)
  if not next_item then return nil,reason end
  if type(item)~="table" or item.name~=next_item.name or item.revision~=next_item.revision
      or item.value~=next_item.value or item.attr~=next_item.attr or item.dtype~=next_item.dtype
      or item.endpoint~=next_item.endpoint or item.cluster~=next_item.cluster
      or item.manufacturer~=next_item.manufacturer then return nil,"stale candidate" end
  local tx=copy(next_item)
  tx.seq = seq_hint ~= nil and math.tointeger(seq_hint) or nil
  local key=response_key(tx)
  local until_time=s.durable.response_guard[key]
  if until_time and now<until_time then return nil,"response quarantined" end
  -- Expired signatures are safe to discard. The active signature is guarded
  -- until its response arrives or the finite late-response window expires.
  for k,v in pairs(s.durable.response_guard) do
    if v<=now then s.durable.response_guard[k]=nil end
  end
  local e=s.durable.entries[tx.name]
  tx.attempt=e.attempts+1
  tx.sent_at=now
  tx.deadline=now+M.RESPONSE_TIMEOUT
  s.durable.response_guard[key]=tx.deadline+M.LATE_GUARD
  s.outstanding=tx; s.wake.used=true
  s.durable.last_attempt_at=now
  e.attempts=tx.attempt
  return copy(tx)
end
function M.send_failed(s,sent,now)
  if not tick(s,now) then return false end
  local tx=s.outstanding
  if not tx or type(sent)~="table" or sent.attempt~=tx.attempt
      or sent.revision~=tx.revision or sent.name~=tx.name then return false end
  settle(s,tx,"local send uncertain",false)
  return true
end
-- Adapter supplies normalized response metadata and decoded record array.
-- No ACK from Default Response success, malformed, or ambiguous frames.
function M.response(s,r,now)
  if not tick(s,now) then return nil,"invalid clock" end
  M.expire(s,now)
  local tx=s.outstanding
  if not tx or type(r)~="table" or r.endpoint~=tx.endpoint or r.cluster~=tx.cluster
      or (r.manufacturer~=tx.manufacturer and r.manufacturer~=false)
      or r.direction~="server_to_client" then
    return nil,"unmatched"
  end
  local status
  if r.command==0x04 and type(r.records)=="table" and #r.records==1 then
    local rec=r.records[1]
    if type(rec)~="table" then return nil,"malformed response" end
    status=rec.status
    if type(status)~="number" or math.tointeger(status)==nil or status<0 or status>255
        or (status==0 and rec.attribute~=nil) or (status~=0 and rec.attribute~=tx.attr) then
      return nil,"malformed response"
    end
  elseif r.command==0x0B and r.original_command==0x02 then
    status=r.status
    if type(status)~="number" or math.tointeger(status)==nil or status<=0 or status>255 then
      return nil,"default response is not acknowledgment"
    end
  else return nil,"unmatched command" end
  -- Explicit false means the received frame omitted the flag; nil means
  -- SDK metadata is unavailable and cannot satisfy correlation.
  local e=s.durable.entries[tx.name]
  -- A valid response has closed the only outstanding transaction for this
  -- endpoint/cluster/manufacturer signature; immediate fresh intent may proceed.
  s.durable.response_guard[response_key(tx)] = nil
  tx.response_sequence = r.sequence
  tx.response_without_manufacturer = r.manufacturer==false
  if tx.response_without_manufacturer then
    e.unflagged_responses=(e.unflagged_responses or 0)+1
  end
  if status==0 then
    -- Historical acknowledgment is the exact sent snapshot, never newer intent.
    e.ack_value,e.ack_revision=tx.value,tx.revision
    settle(s,tx,nil,false)
    return copy(tx),"acknowledged"
  end
  -- Unsupported attribute, invalid value/data type, read only and unsupported
  -- command are terminal for this intent. Other errors consume retry budget.
  local terminal=({[0x80]=true,[0x81]=true,[0x82]=true,[0x84]=true,[0x86]=true,[0x87]=true,[0x88]=true,[0x8D]=true})[status]
  settle(s,tx,string.format("ZCL error 0x%02X",status),terminal)
  return copy(tx),"error"
end
-- Independent observations only. Adapter must establish trustworthy, fresh
-- evidence before allowing a match to verify current intent (not sticky cache).
function M.observe(s,name,value,trusted)
  local item=settings.encode(name,value)
  if not item then return false end
  local e=entry(s,name)
  e.observed_value=item.value
  if trusted==true and e.desired~=nil and e.desired==item.value and e.attempts>0 then
    e.verified_revision=e.revision; e.failed=nil; e.last_error=nil
  elseif e.verified_revision==e.revision and e.desired~=item.value then
    -- A matching passive observation does not erase prior verification.
    e.verified_revision=nil
    if e.ack_revision~=e.revision and e.attempts>=M.MAX_ATTEMPTS then
      e.failed="attempt budget exhausted"
    end
  end
  return true
end
function M.status(s,name)
  local e=s.durable.entries[name]
  if not e or e.desired==nil then return "unmanaged" end
  if s.outstanding and s.outstanding.name==name and s.outstanding.revision==e.revision then return "outstanding" end
  if e.verified_revision==e.revision then return "verified" end
  if e.ack_revision==e.revision then return "acknowledged" end
  if e.failed then return "failed" end
  return "pending"
end
return M
