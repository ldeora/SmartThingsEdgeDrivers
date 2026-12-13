-- Pure orchestration: mode evidence and setting intent are separate but the
-- transaction gate must be updated atomically with a requested mode change.
local cfg = require "aqara_p100.configuration"
local mode = require "aqara_p100.mode"
local events = require "aqara_p100.events"
local settings = require "aqara_p100.settings"
local M = { RESPONSE_TIMEOUT = cfg.RESPONSE_TIMEOUT }
local function copy(t)
  if type(t)~="table" then return t end
  local out={}; for k,v in pairs(t) do out[k]=copy(v) end; return out
end
local function sync(s)
  local tr=s.mode.transition
  if not tr or tr.resolved then return end
  if s.config.outstanding and s.config.outstanding.name=="deviceMode" then return end
  local status=cfg.status(s.config,"deviceMode")
  if status~="pending" and status~="outstanding" then
    mode.finish_change(s.mode,tr.revision,status)
  end
end
function M.new(saved)
  local s={config=cfg.new(saved and saved.config), mode=mode.new()}
  if saved and saved.mode then
    s.mode=copy(saved.mode)
    -- Do not carry live inferred evidence over a restart. Explicit declaration,
    -- a conflict latch and an unresolved transition remain commissioning state.
    if s.mode.source=="inferred-live-report" then
      s.mode.mode,s.mode.source,s.mode.observed=nil,"unknown",nil
    elseif not s.mode.transition then s.mode.observed=nil end
  end
  sync(s)
  return s
end
function M.outstanding(s)
  local tx=s.config.outstanding
  if not tx then return nil end
  return {
    name=tx.name,
    attempt=tx.attempt,
    revision=tx.revision,
    deadline=tx.deadline
  }
end

function M.snapshot(s)
  return {config=cfg.snapshot(s.config),mode=copy(s.mode)}
end
function M.checkpoint(s)
  return {config=cfg.checkpoint(s.config),mode=copy(s.mode)}
end
function M.restore(checkpoint)
  return {config=cfg.restore(checkpoint.config),mode=copy(checkpoint.mode)}
end
function M.request(s,name,value)
  local revision,reason=cfg.request(s.config,name,value)
  if revision and name=="deviceMode" and s.mode.transition then
    -- A prior possible send already made the active mode uncertain.
    -- Supersede its intent without reopening the old mode.
    local entry=s.config.durable.entries[name]
    mode.begin_change(s.mode,entry.desired,revision)
    sync(s)
  end
  return revision,reason
end
function M.retry(s,name)
  local revision,reason=cfg.retry(s.config,name)
  if revision and name=="deviceMode" and s.mode.transition then
    mode.begin_change(s.mode,s.config.durable.entries[name].desired,revision)
  end
  return revision,reason
end
-- Explicit retry applies only to failed, still-managed requests. It never
-- creates intent from displayed preferences or includes calibration.
function M.retry_pending(s)
  local retried={}
  for _,name in ipairs(settings.order) do
    local revision=M.retry(s,name)
    if revision then retried[#retried+1]=name end
  end
  sync(s)
  if #retried==0 then return false,"no failed managed settings" end
  return true,retried
end
function M.declare(s,value)
  sync(s)
  local status=cfg.status(s.config,"deviceMode")
  if status=="pending" or status=="outstanding" then return false,"mode change pending" end
  return mode.declare(s.mode,value)
end
function M.ingest(s,record,trusted)
  local obs=events.classify(record)
  if obs.kind=="setting" then
    cfg.observe(s.config,obs.setting.name,obs.setting.value,trusted==true)
    sync(s)
  end
  local allowed=mode.consume(s.mode,obs)
  return events.emissions(obs,allowed),obs,events.wake_eligible(obs)
end
function M.wake(s,now)
  local ok=cfg.wake(s.config,now); sync(s); return ok
end
function M.consume_wake(s,now)
  local ok,reason=cfg.consume_wake(s.config,now); sync(s); return ok,reason
end
function M.next(s,now)
  local item,reason=cfg.next(s.config,now,mode.authorized_mode(s.mode))
  sync(s); return item,reason
end
function M.reserve(s,item,seq,now)
  local tx,reason=cfg.reserve(s.config,item,seq,now,mode.authorized_mode(s.mode))
  if tx and tx.name=="deviceMode" then mode.begin_change(s.mode,tx.value,tx.revision) end
  sync(s); return tx,reason
end
function M.response(s,record,now)
  local tx,reason=cfg.response(s.config,record,now); sync(s); return tx,reason
end
-- Keep transaction status separate from the human-readable wait reason.
function M.status(s,name)
  local status=cfg.status(s.config,name)
  if status=="pending" then
    local item=cfg.candidate(s.config,name,mode.authorized_mode(s.mode))
    if not item then return status,"waiting for mode declaration or matching mode" end
    if s.config.outstanding then return status,"waiting for outstanding transaction" end
    if cfg.response_guarded(s.config,item,s.config.last_time) then
      return status,"waiting for late response guard"
    end
    return status,"waiting for wake opportunity"
  end
  return status
end
function M.expire(s,now,expected)
  local tx,reason=cfg.expire(s.config,now,expected); sync(s); return tx,reason
end
function M.send_failed(s,tx,now)
  local ok=cfg.send_failed(s.config,tx,now); sync(s); return ok
end
return M
