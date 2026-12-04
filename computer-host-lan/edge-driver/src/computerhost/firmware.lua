-- Native version reporting and manual update notification. No installation,
-- download, wake, power action or Internet request is performed here.
local caps = require "st.capabilities"
local log = require "log"
local targets = require "computerhost.agent_update_targets"
local M = {}
local ok, FW = pcall(function() return caps.firmwareUpdate end)
if not ok then FW = nil end

local OBSERVED = "computerhost_agent_version_observed"
local REQUEST = "computerhost_agent_update_request"
local PUBLISHED = "computerhost_firmware_published_"
M.REQUEST_TIMEOUT = 30 * 60

-- Release targets accept stable, beta.N and rc.N only. Historical installed
-- agents can additionally report dev.N and alpha.N. Compare decimal
-- components without floating-point conversion.
local function decimal(s)
  return s and (s == "0" or s:sub(1, 1) ~= "0")
end

local function parse(v,observed)
  if type(v) ~= "string" or #v > 64 then return nil end
  local a,b,c = v:match("^(%d+)%.(%d+)%.(%d+)$")
  local rank, n = 5, "0"
  if not a then
    local suffix
    a,b,c,suffix,n = v:match("^(%d+)%.(%d+)%.(%d+)%-(%a+)%.(%d+)$")
    rank = ({beta=3, rc=4})[suffix or ""]
    if observed and not rank then rank=({dev=1, alpha=2})[suffix or ""] end
  end
  if not rank or not decimal(a) or not decimal(b) or not decimal(c)
      or not decimal(n) then return nil end
  return {a,b,c,tostring(rank),n}, rank
end

function M.compare(a,b)
  local left,right = parse(a,true),parse(b,false)
  if not left or not right then return nil end
  for i=1,5 do
    local x,y=left[i],right[i]
    if #x ~= #y then return #x < #y and -1 or 1 end
    if x ~= y then return x < y and -1 or 1 end
  end
  return 0
end

function M.available()
  return FW ~= nil
end

function M.supported(device)
  if not FW or type(device.supports_capability_by_id) ~= "function" then return false end
  local success,result=pcall(device.supports_capability_by_id,device,FW.ID,"main")
  return success and result == true
end

local function protect(fn)
  local success,err=pcall(fn)
  if not success then log.error("Computer Host firmware reporting failed: "..tostring(err)) end
  return success
end

-- Caller must supply the already identity-checked /v2/info response.
-- Never persist arbitrary strings from the agent or substitute driver version.
function M.observe(device,info)
  if not FW then return end
  protect(function()
    if type(info) ~= "table" or not targets[info.platform] or not parse(info.agent_version,true) then
      return
    end
    local value=info.platform..":"..info.agent_version
    if device:get_field(OBSERVED) ~= value then
      device:set_field(OBSERVED,value,{persist=true})
    end
  end)
end

local function snapshot(device)
  local saved=device:get_field(OBSERVED)
  if type(saved) ~= "string" then return nil end
  local platform,current=saved:match("^(%a+):(.+)$")
  local target=targets[platform or ""]
  local cmp=M.compare(current,target)
  if cmp==nil then return nil end
  local _,current_rank=parse(current,true)
  local _,target_rank=parse(target)
  -- A stable installation must not be prompted to install a prerelease.
  local upgrade=cmp < 0 and not (current_rank==5 and target_rank<5)
  -- Do not present an older target as an available upgrade.
  local available=upgrade and target or current
  return current,available,upgrade,platform
end

local function waiting(device,platform,target,upgrade)
  local request=device:get_field(REQUEST)
  if request==nil then return false end
  local p,v,at
  if type(request)=="string" then p,v,at=request:match("^(%a+):([^:]+):(%d+)$") end
  local started=tonumber(at)
  local now=os.time()
  if not upgrade or p~=platform or v~=target or not started
      or now<started or now-started>=M.REQUEST_TIMEOUT then
    device:set_field(REQUEST,nil,{persist=true})
    return false
  end
  return true
end

-- Only firmware-related checks accelerate existing metadata reads. A pending
-- record gets one final read at the timeout boundary before publish expires it.
-- Failed health/identity checks never reach this path.
function M.needs_metadata(device,reason)
  return M.supported(device) and
    (reason=="firmware check" or device:get_field(REQUEST)~=nil)
end

function M.publish(device,force)
  if not M.supported(device) then return false end
  return protect(function()
    local current,target,upgrade,platform=snapshot(device)
    -- No verified version yet: do not claim that the agent is up to date.
    if not current then return end
    local active=waiting(device,platform,target,upgrade)
    local function emit(key,value,event)
      local field=PUBLISHED..key
      if force or device:get_field(field)~=value then
        device:emit_event(event())
        device:set_field(field,value)
      end
    end
    emit("commands","check,update",function()
      return FW.supportedCommands({value={"checkForFirmwareUpdate","updateFirmware"}})
    end)
    emit("progress",false,function() return FW.supportsProgressReports({value=false}) end)
    emit("current",current,function() return FW.currentVersion({value=current}) end)
    emit("available",target,function() return FW.availableVersion({value=target}) end)
    emit("update",upgrade,function() return FW.updateAvailable({value=upgrade}) end)
    -- End the update screen only after reporting the observed new version and
    -- availability, or after the bounded manual-installation waiting period.
    local state=active and "updateInProgress" or "normalOperation"
    emit("state",state,function() return FW.state[state]() end)
  end)
end

function M.request(_,device,_command)
  if not M.supported(device) then return end
  protect(function()
    local _,target,upgrade,platform=snapshot(device)
    if upgrade then
      if not waiting(device,platform,target,upgrade) then
        device:set_field(REQUEST,platform..":"..target..":"..tostring(os.time()),{persist=true})
      end
      log.info("Computer Host manual agent update requested; install on the computer")
    end
    M.publish(device,true)
  end)
end

function M.register_handlers(handlers,check)
  if not FW then return end
  handlers[FW.ID]={
    [FW.commands.checkForFirmwareUpdate.NAME]=check,
    [FW.commands.updateFirmware.NAME]=M.request,
  }
end

return M
