local log=require "log"
local API=require "computerhost.api"
local C=require "computerhost.constants"
local U=require "computerhost.util"
local WOL=require "computerhost.wol"
local Discovery=require "computerhost.discovery"
local Policy=require "computerhost.wake_policy"
local M={}
local function address(device)
  local override=U.host_override(device)
  if override then return U.parse_host_port(override,device:get_field(C.FIELD_PORT) or C.DEFAULT_PORT) end
  return device:get_field(C.FIELD_HOST),device:get_field(C.FIELD_PORT) or C.DEFAULT_PORT
end
local function wake(device)
  local blocked=Policy.wake_error(device)
  if blocked then return false,blocked end
  local start_host,start_port=address(device)
  local mac=U.wol_mac(device)
  -- After device recreation or driver updates, persistent WOL metadata can
  -- be temporarily unavailable. Recover it from the already-identified agent
  -- *while the host is running* rather than requiring users to re-pair.
  if not U.valid_wol_mac(mac) or not Policy.associated(device) then
    local override=device.preferences and device.preferences.wolMacOverride
    if U.nonempty(override) and not U.valid_wol_mac(mac) then
      return false,"WOL MAC override is invalid; expected 6-byte Ethernet MAC"
    end
    -- Never query a known conflicting/unconfirmed HTTP endpoint just
    -- to recover a WOL target. Ordinary verified polling may resolve it.
    local recovery_blocked=Policy.endpoint_error(device)
    if recovery_blocked then return false,recovery_blocked end
    local host,port=address(device)
    if host then
      local info,refresh_err=Discovery.refresh_fields(device,host,port)
      if not info then
        log.warn("Computer Host WOL metadata recovery failed: "..tostring(refresh_err))
      end
      mac=U.wol_mac(device)
    end
  end
  blocked=Policy.wake_error(device)
  if blocked then return false,blocked end
  -- Recovery may have discovered an identity conflict. Without a usable
  -- verified target, report that refusal rather than attempting a send.
  if not U.valid_wol_mac(mac) or not Policy.associated(device) then
    local recovery_blocked=Policy.endpoint_error(device)
    if recovery_blocked then return false,recovery_blocked end
  end
  if not Policy.associated(device) then return false,"WOL target association not verified" end
  local current_host,current_port=address(device)
  if current_host~=start_host or current_port~=start_port then return false,"endpoint changed during wake recovery" end
  if not U.valid_wol_mac(mac) then
    return false,"WOL MAC unavailable: reconnect the running computer agent or configure WOL MAC override"
  end
  local broadcast,port=U.wol_broadcast(device),U.wol_port(device)
  local function still_allowed()
    local err=Policy.wake_error(device)
    if err then return false,err end
    local host,http_port=address(device)
    if host~=start_host or http_port~=start_port or not Policy.associated(device)
        or U.wol_mac(device)~=mac or U.wol_broadcast(device)~=broadcast or U.wol_port(device)~=port then
      return false,"wake target or endpoint changed before transmission"
    end
    return true
  end
  local permitted,reason=still_allowed()
  if not permitted then return false,reason end
  local ok,err=WOL.send(mac,broadcast,port,still_allowed)
  if not ok then
    log.error("Computer Host WOL transmission refused or incomplete: "..tostring(err))
    return false,err
  end
  permitted,reason=still_allowed()
  if not permitted then return false,reason end
  device:set_field(C.FIELD_PENDING_ACTION,"wake",{persist=true})
  device:set_field(C.FIELD_PENDING_AT,os.time(),{persist=true})
  log.info("Computer Host magic packet sent (network identifiers omitted)")
  return true
end
local function advertised(device,action)
  local declared=device:get_field(C.FIELD_POWER_ACTIONS)
  if type(declared)=="string" then
    for token in declared:gmatch("[^,]+") do
      if token==action then return true end
    end
  end
  return false
end

local function action(device,action)
  if not C.POWER_ACTIONS[action] then return false,"invalid power action" end
  local blocked=Policy.endpoint_error(device)
  if blocked then return false,blocked end
  if not U.boolean_pref(device,"allowPowerCommands") then
    return false,"power commands disabled in device settings"
  end
  local key=U.key(device)
  if not key then return false,"missing/invalid 64-character control key" end
  local host,port=address(device)
  if not U.nonempty(host) then return false,"unknown agent address" end
  local uuid=U.uuid_from_dni(device.device_network_id)
  local override=U.host_override(device)

  local function still_allowed()
    local err=Policy.endpoint_error(device)
    if err then return false,err end
    local current,current_port=address(device)
    if current~=host or current_port~=port or U.host_override(device)~=override
        or U.uuid_from_dni(device.device_network_id)~=uuid then
      return false,"endpoint or identity changed during power command"
    end
    if not U.boolean_pref(device,"allowPowerCommands") then
      return false,"power commands disabled in device settings"
    end
    if U.key(device)~=key then return false,"control key changed during power command" end
    if not advertised(device,action) then
      return false,"agent does not advertise power control: "..action
    end
    return true
  end

  -- A cached negative can outlive an explicit host configuration change.
  -- One read on this user's command, under the power guard; never scan,
  -- queue a delayed command, or retry a challenge/POST. The ordinary
  -- refresh_fields path verifies current endpoint and installation identity
  -- before saving the exact action allowlist and hardware policy.
  if not advertised(device,action) then
    if device:get_field(C.FIELD_IN_PROGRESS) then
      return false,"metadata polling already in progress; try the command again"
    end
    local info,refresh_err=Discovery.refresh_fields(device,host,port)
    if not info then return false,"power capability refresh failed: "..tostring(refresh_err) end
    if device:get_field(C.FIELD_IN_PROGRESS) then
      return false,"metadata polling already in progress; try the command again"
    end
  end
  local permitted,reason=still_allowed()
  if not permitted then return false,reason end
  -- The challenge yields too; repeat the local checks before the single
  -- authenticated POST. No POST is sent after a known local revocation.
  local ok,err,status=API.control(host,port,uuid,key,action,still_allowed)
  if not ok then return false,err,status end
  device:set_field(C.FIELD_PENDING_ACTION,action,{persist=true})
  device:set_field(C.FIELD_PENDING_AT,os.time(),{persist=true})
  log.info("Computer Host accepted "..action.." command for "..tostring(device.label))
  return true
end
-- Discovery may run while challenge/POST or WOL recovery yields. Keep
-- selection stable for the complete command; always clear the transient
-- guard even if an unexpected runtime exception escapes the operation.
local function guarded(device,fn,...)
  if device:get_field(C.FIELD_POWER_BUSY) then return false,"power command already in progress" end
  device:set_field(C.FIELD_POWER_BUSY,true)
  local ok,a,b,c=pcall(fn,device,...)
  device:set_field(C.FIELD_POWER_BUSY,false)
  if not ok then error(a,0) end
  return a,b,c
end
function M.wake(device) return guarded(device,wake) end
function M.action(device,which) return guarded(device,action,which) end
return M
