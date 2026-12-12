-- Pure orchestration: mode evidence and setting intent are separate but the
-- transaction gate must be updated atomically with a requested mode change.
local cfg = require "aqara_p100.configuration"
local mode = require "aqara_p100.mode"
local events = require "aqara_p100.events"
local M = {}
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
function M.snapshot(s)
  return {config=cfg.snapshot(s.config),mode=copy(s.mode)}
end
function M.request(s,name,value)
  local revision,reason=cfg.request(s.config,name,value)
  if revision and name=="deviceMode" then
    local entry=s.config.durable.entries[name]
    mode.begin_change(s.mode,entry.desired,revision)
    sync(s)
  end
  return revision,reason
end
function M.retry(s,name)
  local revision,reason=cfg.retry(s.config,name)
  if revision and name=="deviceMode" then
    mode.begin_change(s.mode,s.config.durable.entries[name].desired,revision)
  end
  return revision,reason
end
function M.declare(s,value)
  sync(s)
  return mode.declare(s.mode,value)
end
function M.ingest(s,record,trusted)
  local obs=events.classify(record)
  if obs.kind=="setting" then
    cfg.observe(s.config,obs.setting.name,obs.setting.value,trusted==true)
    sync(s)
  end
  local allowed=mode.consume(s.mode,obs)
  return events.emissions(obs,allowed),obs
end
function M.wake(s,now)
  local ok=cfg.wake(s.config,now); sync(s); return ok
end
function M.next(s,now)
  local item,reason=cfg.next(s.config,now,mode.authorized_mode(s.mode))
  sync(s); return item,reason
end
function M.reserve(s,item,seq,now)
  local tx,reason=cfg.reserve(s.config,item,seq,now,mode.authorized_mode(s.mode))
  sync(s); return tx,reason
end
function M.response(s,record,now)
  local tx,reason=cfg.response(s.config,record,now); sync(s); return tx,reason
end
function M.expire(s,now)
  local tx,reason=cfg.expire(s.config,now); sync(s); return tx,reason
end
function M.send_failed(s,tx,now)
  local ok=cfg.send_failed(s.config,tx,now); sync(s); return ok
end
return M
