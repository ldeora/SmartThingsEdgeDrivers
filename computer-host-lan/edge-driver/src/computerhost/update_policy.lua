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
      or (inventory.track~="stable" and inventory.track~="beta") then return false end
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
          or (inventory.track=="beta" and rank~=3) then return false end
    end
  end
  return true
end
M.inventory_valid=inventory_valid

local function target_for(platform,policy,targets)
  if policy.target_state=="reported" then
    -- Canonical architecture alone is not sufficient ABI evidence.
    if policy.userspace_bits~=64 or not platforms[platform][policy.architecture] then
      return nil,"unsupported_or_unverified_abi"
    end
    return targets[policy.architecture],"reported"
  end
  if policy.target_state=="legacy" and platform=="windows" then
    -- Historical publication scope: only x64 Windows installers.
    return targets.amd64,"legacy_windows"
  end
  if platform=="linux" and (policy.target_state=="legacy" or policy.target_state=="unknown") then
    -- A platform-wide manual offer, never a binary choice. Incomplete
    -- inventory or unequal versions cannot support unknown Linux.
    if targets.amd64 and targets.amd64==targets.arm64 then
      return targets.amd64,"complete_linux"
    end
    return nil,"incomplete_linux"
  end
  return nil,"ineligible_hardware"
end

-- Valid installed versions remain displayable without an eligible target.
-- Returns nil only for invalid platform/version, never substitutes a
-- driver version. "target" is an eligible package version (not a URL).
function M.resolve(info,inventory)
  if type(info)~="table" or not platforms[info.platform] then return nil end
  local current=info.agent_version
  local parsed,rank=parse(current,true)
  if not parsed then return nil end
  local result={current=current,available=current,upgrade=false,reason="no_inventory"}
  if not inventory_valid(inventory) then return result end
  local policy=Hardware.parse(info)
  local target,reason=target_for(info.platform,policy,inventory.targets[info.platform] or {})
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

return M
