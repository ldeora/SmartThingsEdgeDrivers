-- D8b2b1: native version reporting and manual update acknowledgement.
-- No live caller yet. Only identity/current-endpoint verified info may be
-- observed; integration must invalidate on endpoint/identity changes.
-- No installer, HTTP request, wake or power action is performed here.
local caps=require "st.capabilities"
local log=require "log"
local C=require "computerhost.constants"
local U=require "computerhost.util"
local Policy=require "computerhost.wake_policy"
local Update=require "computerhost.update_policy"
local inventory=require "computerhost.agent_update_targets"
local M={}
local ok,FW=pcall(function() return caps.firmwareUpdate end)
if not ok then FW=nil end

local OBSERVED="computerhost_firmware_observation_v1"
local REQUEST="computerhost_firmware_request_v1"
local PUBLISHED="computerhost_firmware_published_"
-- Write-ahead safety marker, NOT a durable event-deduplication cache.
-- Set before an offer can be emitted; clear only after successful retraction.
local RETRACTION="computerhost_firmware_retraction_required_v1"
M.REQUEST_TIMEOUT=30*60

function M.available()
  return FW~=nil
end

function M.supported(device)
  if not FW or type(device.supports_capability_by_id)~="function" then return false end
  local success,result=pcall(device.supports_capability_by_id,device,FW.ID,"main")
  return success and result==true
end

local function protect(fn)
  local success=pcall(fn)
  -- Never log raw SDK errors or agent metadata (may include private data).
  if not success then log.error("Computer Host firmware reporting failed") end
  return success
end

local function identity(device)
  local id=U.uuid_from_dni(device.device_network_id)
  if id and device:get_field(C.FIELD_UUID)==id then return id end
end

local function read_observation(device)
  local saved=device:get_field(OBSERVED)
  if type(saved)~="string" or #saved>160 then return nil end
  local id,platform,current,evidence=saved:match("^([^:]+):(%a+):([^:]+):([%w_]+)$")
  if not id or id~=identity(device) or platform~=device:get_field(C.FIELD_PLATFORM) then return nil end
  -- Keep a valid installed version, but normalize unknown/cross-platform
  -- stored classes to an explicitly ineligible member of the vocabulary.
  if not Update.evidence_valid(platform,evidence) then evidence="ineligible_hardware" end
  local observation={platform=platform,current=current,evidence=evidence}
  if not Update.resolve_observation(observation,nil) then return nil end
  return observation,id
end

local function save_observation(device,id,observation)
  local value=id..":"..observation.platform..":"..observation.current..":"..observation.evidence
  if device:get_field(OBSERVED)~=value then
    device:set_field(OBSERVED,value,{persist=true})
  end
end

local function clear_request(device)
  if device:get_field(REQUEST)~=nil then device:set_field(REQUEST,nil,{persist=true}) end
end

-- Preserve the last verified installed version for display but revoke the
-- old offer, even when fresh metadata has no valid version. No recovery of
-- an offer from cached evidence until another verified observation.
function M.invalidate(device)
  if not FW then return false end
  return protect(function()
    local previous,id=read_observation(device)
    if previous then
      previous.evidence="ineligible_hardware"
      save_observation(device,id,previous)
    elseif device:get_field(OBSERVED)~=nil then
      device:set_field(OBSERVED,nil,{persist=true})
    end
    clear_request(device)
  end)
end

function M.observe(device,info)
  if not M.supported(device) then return false end
  return protect(function()
    local id=identity(device)
    if type(info)~="table" or not id or info.id~=id
        or info.platform~=device:get_field(C.FIELD_PLATFORM)
        or not Policy.identity_matches(device,info.id,info.platform)
        or Policy.endpoint_error(device) then
      M.invalidate(device)
      return
    end
    local observation=Update.observation(info)
    if not observation then M.invalidate(device); return end
    save_observation(device,id,observation)
  end)
end

local function snapshot(device)
  local observation,id=read_observation(device)
  if not observation then return nil end
  local eligible=not Policy.endpoint_error(device)
  return Update.resolve_observation(observation,eligible and inventory or nil),observation.platform,id
end

local function waiting(device,result,platform,id)
  local request=device:get_field(REQUEST)
  if request==nil then return false end
  local rid,p,v,at
  if type(request)=="string" and #request<=160 then
    rid,p,v,at=request:match("^([^:]+):(%a+):([^:]+):(%d+)$")
  end
  local started=tonumber(at)
  local now=os.time()
  if not result or not result.upgrade or rid~=id or p~=platform or v~=result.target
      or not started or started%1~=0 or now<started or now-started>=M.REQUEST_TIMEOUT then
    clear_request(device)
    return false
  end
  return true
end

-- Call before publishing at the timeout boundary; a final verified metadata
-- read may establish completion. Ordinary polls must retain their cadence.
function M.needs_metadata(device,reason)
  return M.supported(device) and
    (reason=="firmware check" or device:get_field(REQUEST)~=nil)
end

function M.publish(device,force)
  if not M.supported(device) then return false end
  return protect(function()
    -- Conflict/unconfirmed endpoints cannot retain a previous offer. Normal
    -- transport failure alone is not evidence that the version changed.
    local had_request=device:get_field(REQUEST)~=nil
    if Policy.endpoint_error(device) then M.invalidate(device) end
    local result,platform,id=snapshot(device)
    local active=waiting(device,result,platform,id)
    local retract=device:get_field(RETRACTION)~=nil or had_request
      or device:get_field(PUBLISHED.."update")==true
      or device:get_field(PUBLISHED.."state")=="updateInProgress"
    local function mark_retraction()
      if device:get_field(RETRACTION)~="required" then
        device:set_field(RETRACTION,"required",{persist=true})
      end
    end
    local function clear_retraction()
      if device:get_field(RETRACTION)~=nil then
        device:set_field(RETRACTION,nil,{persist=true})
      end
    end
    local function emit(key,value,event,required)
      local field=PUBLISHED..key
      if required or force or device:get_field(field)~=value then
        device:emit_event(event())
        device:set_field(field,value)
      end
    end
    if not result then
      -- A damaged local observation must not leave a known stale offer or
      -- active request on screen. Never synthesize a replacement version.
      if retract then
        mark_retraction()
        emit("update",false,function() return FW.updateAvailable({value=false}) end,true)
        emit("state","normalOperation",function() return FW.state.normalOperation() end,true)
        clear_retraction()
      end
      return
    end
    -- Persist before emitting any positive availability, including when
    -- an emission succeeds but a subsequent event or driver restart fails.
    if result.upgrade or retract then mark_retraction() end
    emit("commands","check,update",function()
      return FW.supportedCommands({value={"checkForFirmwareUpdate","updateFirmware"}})
    end)
    emit("progress",false,function() return FW.supportsProgressReports({value=false}) end)
    emit("current",result.current,function() return FW.currentVersion({value=result.current}) end)
    emit("available",result.available,function() return FW.availableVersion({value=result.available}) end)
    local must_retract=retract and not result.upgrade
    emit("update",result.upgrade,function() return FW.updateAvailable({value=result.upgrade}) end,must_retract)
    local state=active and "updateInProgress" or "normalOperation"
    emit("state",state,function() return FW.state[state]() end,must_retract)
    if not result.upgrade then clear_retraction() end
  end)
end

-- Acknowledgement only; the user installs on the host. A duplicate request
-- does not extend the 30-minute window. Expiry is not successful completion.
function M.request(_,device,_command)
  if not M.supported(device) then return end
  protect(function()
    if Policy.endpoint_error(device) then M.invalidate(device) end
    local result,platform,id=snapshot(device)
    if result and result.upgrade then
      if not waiting(device,result,platform,id) then
        device:set_field(REQUEST,id..":"..platform..":"..result.target..":"..tostring(os.time()),
          {persist=true})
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
