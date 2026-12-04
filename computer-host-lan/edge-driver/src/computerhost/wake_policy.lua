-- Durable device policy, separate from the pure decoded-wire parser.
-- No automatic reclassification of a confirmed explicit denial.
local C=require "computerhost.constants"
local U=require "computerhost.util"
local M={}

function M.denied(device)
  return device:get_field(C.FIELD_WOL_POLICY)=="denied"
end

function M.clear_denied_pending_wake(device)
  if M.denied(device) and device:get_field(C.FIELD_PENDING_ACTION)=="wake" then
    device:set_field(C.FIELD_PENDING_ACTION,nil,{persist=true})
    device:set_field(C.FIELD_PENDING_AT,nil,{persist=true})
  end
end

function M.identity_matches(device,id,platform)
  local wanted=U.uuid_from_dni(device.device_network_id)
  local stored=device:get_field(C.FIELD_UUID)
  local known_platform=device:get_field(C.FIELD_PLATFORM)
  return wanted~=nil and wanted==id and (stored==nil or stored==wanted)
    and (platform==nil or (C.PLATFORMS[platform]
      and (known_platform==nil or known_platform==platform)))
end

function M.conflict(device)
  device:set_field(C.FIELD_IDENTITY_CONFLICT,true,{persist=true})
end

function M.clear_conflict(device)
  if device:get_field(C.FIELD_IDENTITY_CONFLICT) then
    device:set_field(C.FIELD_IDENTITY_CONFLICT,nil,{persist=true})
  end
end

function M.endpoint_error(device)
  local wanted=U.uuid_from_dni(device.device_network_id)
  if not wanted or not M.identity_matches(device,wanted,nil)
      or device:get_field(C.FIELD_IDENTITY_CONFLICT) then
    return "installation identity not verified or conflicting"
  end
  if device:get_field(C.FIELD_ENDPOINT_UNCONFIRMED) and not U.host_override(device) then
    return "discovered endpoint not yet confirmed by health polling"
  end
end

-- Old drivers persisted MAC only on a verified info path. An associated
-- legacy device with a saved platform/endpoint can also use its valid
-- user-configured override. UUID alone is not evidence (init sets it).
function M.associated(device)
  local state=device:get_field(C.FIELD_WOL_POLICY)
  if state~=nil then return state=="compatible" end
  local wanted=U.uuid_from_dni(device.device_network_id)
  if not wanted or not M.identity_matches(device,wanted,nil) then return false end
  if U.valid_wol_mac(device:get_field(C.FIELD_MAC)) then return true end
  return device:get_field(C.FIELD_UUID)==wanted
    and C.PLATFORMS[device:get_field(C.FIELD_PLATFORM)]==true
    and (U.nonempty(device:get_field(C.FIELD_HOST)) or U.host_override(device)~=nil)
end

local function network_evidence(info)
  if U.valid_wol_mac(info.wol_mac) then return true end
  -- D3 withholds wol-metadata while Pi classification is inconclusive.
  for _,feature in ipairs(info.features or {}) do
    if feature=="wol-metadata" then return true end
  end
  return false
end

-- Called only after verified identity/current endpoint, before any WOL
-- target or platform writes. Return whether this read may save targets.
function M.observe(device,info,parsed)
  local previous=device:get_field(C.FIELD_WOL_POLICY)
  if M.denied(device) or (parsed.policy_valid and parsed.wake_on_lan=="unsupported") then
    if previous~="denied" then
      device:set_field(C.FIELD_WOL_POLICY,"denied",{persist=true})
    end
    M.clear_denied_pending_wake(device)
    return false
  end
  local associated=M.associated(device)
  local legacy=parsed.classification=="legacy"
  if not legacy and not parsed.policy_valid then
    if previous==nil then
      device:set_field(C.FIELD_WOL_POLICY,associated and "compatible" or "unverified",{persist=true})
    end
    return false
  end
  -- Unknown new hardware with no network evidence cannot bootstrap
  -- a fresh override-only association. A prior verified PC is retained.
  if legacy or associated or network_evidence(info) then
    if previous~="compatible" then
      device:set_field(C.FIELD_WOL_POLICY,"compatible",{persist=true})
    end
    return true
  end
  if previous==nil then device:set_field(C.FIELD_WOL_POLICY,"unverified",{persist=true}) end
  return false
end

function M.wake_error(device)
  if M.denied(device) then return "Wake-on-LAN unsupported by verified hardware policy" end
  -- The HTTP endpoint may have been reassigned while the PC was off.
  -- A verified device-bound MAC does not depend on that IP's identity.
  -- Stored UUID/DNI corruption is different: the association itself is
  -- untrustworthy, so even offline wake must refuse.
  local wanted=U.uuid_from_dni(device.device_network_id)
  if not wanted or not M.identity_matches(device,wanted,nil) then
    return "installation identity not verified or conflicting"
  end
end

return M
