-- Pure D8a target policy, based on the version comparison from draft #241.
-- No SDK, I/O, persistence, installation or update notification here.
-- Callers must verify the info envelope, identity and current endpoint.
-- Inventory must come from the exact package's separately verified build
-- input; the resolver never infers publication from release.json or a tag.
local Hardware = require "computerhost.hardware_policy"
local M = {}

local function decimal(s)
  return s and (s == "0" or s:sub(1,1) ~= "0")
end

local function parse(v,observed)
  if type(v) ~= "string" or #v > 64 then return nil end
  local a,b,c = v:match("^(%d+)%.(%d+)%.(%d+)$")
  local rank,n = 5,"0"
  if not a then
    local suffix
    a,b,c,suffix,n = v:match("^(%d+)%.(%d+)%.(%d+)%-(%a+)%.(%d+)$")
    rank = ({beta=3,rc=4})[suffix or ""]
    if observed and not rank then rank=({dev=1,alpha=2})[suffix or ""] end
  end
  if not rank or not decimal(a) or not decimal(b) or not decimal(c)
      or not decimal(n) then return nil end
  return {a,b,c,tostring(rank),n},rank
end

-- Compare an installed version (dev/alpha allowed) with a release target
-- (dev/alpha forbidden); this is not a symmetric installed-version comparator.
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

local platforms = {linux={amd64=true,arm64=true},windows={amd64=true}}

-- Strict, bounded inventory shape. A missing architecture means no
-- verified published installer for that architecture. An empty inventory
-- is valid (display only). The build/publication evidence gate will own
-- constructing this table; no runtime network lookup or raw asset input.
local function inventory_valid(inventory)
  if type(inventory)~="table" or type(inventory.targets)~="table"
      or (inventory.track~="stable" and inventory.track~="beta" and inventory.track~="rc") then return false end
  for k in pairs(inventory) do
    if k~="track" and k~="targets" then return false end
  end
  for platform,targets in pairs(inventory.targets) do
    local allowed=platforms[platform]
    if not allowed or type(targets)~="table" then return false end
    for arch,version in pairs(targets) do
      if not allowed[arch] then return false end
      local parsed,rank=parse(version,false)
      if not parsed or (inventory.track=="stable" and rank~=5)
          or (inventory.track=="beta" and rank~=3)
          or (inventory.track=="rc" and rank~=4) then return false end
    end
  end
  -- RC advertising is always a complete, verified release. A malformed
  -- partial RC inventory cannot enable even an architecture-specific offer.
  if inventory.track=="rc" then
    local linux,windows=inventory.targets.linux,inventory.targets.windows
    if not linux or not windows or not linux.amd64 or not linux.arm64
        or linux.amd64~=linux.arm64 or not windows.amd64 then return false end
  end
  return true
end
M.inventory_valid=inventory_valid

-- Normalize decoded evidence into a finite, non-sensitive class. This is
-- also the only eligibility evidence that a device may persist. Never
-- persist the raw hardware object, feature list, model or endpoint.
local function evidence_class(platform,policy)
  if policy.target_state=="reported" then
    if policy.userspace_bits~=64 or not platforms[platform][policy.architecture] then
      return "unsupported_or_unverified_abi"
    end
    return policy.architecture=="amd64" and "reported_amd64" or "reported_arm64"
  end
  if policy.target_state=="legacy" and platform=="windows" then
    return "legacy_windows"
  end
  if platform=="linux" and (policy.target_state=="legacy" or policy.target_state=="unknown") then
    return "complete_linux"
  end
  return "ineligible_hardware"
end

function M.observation(info)
  if type(info)~="table" or not platforms[info.platform]
      or not parse(info.agent_version,true) then return nil end
  return {platform=info.platform,current=info.agent_version,
    evidence=evidence_class(info.platform,Hardware.parse(info))}
end

-- A persisted class must belong to this finite vocabulary and platform.
function M.evidence_valid(platform,evidence)
  if not platforms[platform] then return false end
  return evidence=="reported_amd64"
    or (evidence=="reported_arm64" and platform=="linux")
    or (evidence=="legacy_windows" and platform=="windows")
    or (evidence=="complete_linux" and platform=="linux")
    or evidence=="unsupported_or_unverified_abi"
    or evidence=="ineligible_hardware"
end

local function target_for(platform,evidence,targets)
  if evidence=="reported_amd64" then return targets.amd64,"reported" end
  if evidence=="reported_arm64" and platform=="linux" then return targets.arm64,"reported" end
  if evidence=="legacy_windows" and platform=="windows" then return targets.amd64,"legacy_windows" end
  if evidence=="complete_linux" and platform=="linux" then
    if targets.amd64 and targets.amd64==targets.arm64 then
      return targets.amd64,"complete_linux"
    end
    return nil,"incomplete_linux"
  end
  if evidence=="unsupported_or_unverified_abi" then return nil,evidence end
  return nil,"ineligible_hardware"
end

-- Valid installed versions remain displayable without an eligible target.
-- A corrupt or cross-platform stored class cannot enable an offer.
function M.resolve_observation(observation,inventory)
  if type(observation)~="table" or not platforms[observation.platform] then return nil end
  local current=observation.current
  local parsed,rank=parse(current,true)
  if not parsed then return nil end
  local result={current=current,available=current,upgrade=false,reason="no_inventory"}
  if not inventory_valid(inventory) then return result end
  local evidence=M.evidence_valid(observation.platform,observation.evidence)
    and observation.evidence or "ineligible_hardware"
  local target,reason=target_for(observation.platform,evidence,
    inventory.targets[observation.platform] or {})
  result.reason=reason
  if not target then return result end
  result.target=target
  local _,target_rank=parse(target,false)
  if rank==5 and target_rank<5 then
    result.reason="stable_to_prerelease"
  elseif M.compare(current,target)<0 then
    result.available=target
    result.upgrade=true
  else
    result.reason="equal_or_newer"
  end
  return result
end

function M.resolve(info,inventory)
  return M.resolve_observation(M.observation(info),inventory)
end

return M
