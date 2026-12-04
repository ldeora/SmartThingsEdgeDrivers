-- One pure parser for the additive protocol-v2 extension. No I/O,
-- device fields, execution authorization or release-target selection here.
-- Callers must establish envelope, UUID and endpoint before using results.
local M={}
local MARKER="hardware-capabilities-v1"
local capabilities={supported=true,unsupported=true,unknown=true}
local targets={amd64=true,arm64=true}
local function exact(value,allowed)
  return type(value)=="string" and allowed[value]==true
end
local function malformed()
  return {classification="malformed-policy",policy_valid=false,target_state="invalid"}
end
local function legacy()
  return {classification="legacy",policy_valid=false,target_state="legacy"}
end
local function model_label(value)
  if type(value)~="string" or #value<1 or #value>255 then return nil end
  -- Byte-level ASCII validation, independent of Lua locale.
  if value:byte(1)==32 or value:byte(-1)==32 then return nil end
  for i=1,#value do
    local b=value:byte(i)
    if b<32 or b>126 then return nil end
  end
  return value
end
function M.parse(info)
  if type(info)~="table" then return malformed() end
  local features=info.features
  if features==nil then return legacy() end
  if type(features)~="table" then return malformed() end
  local marked=false
  local count,max_index=0,0
  for key,value in pairs(features) do
    if type(key)~="number" or key<1 or key%1~=0 or type(value)~="string" then
      return malformed()
    end
    count=count+1
    max_index=math.max(max_index,key)
    if value==MARKER then marked=true end
  end
  if count~=max_index then return malformed() end
  if not marked then return legacy() end
  local hw=info.hardware
  if type(hw)~="table" then return malformed() end
  for key in pairs(hw) do
    if type(key)~="string" then return malformed() end
  end
  if not exact(hw.wake_on_lan,capabilities) or not exact(hw.suspend,capabilities) then
    return malformed()
  end
  local result={classification="valid",policy_valid=true,
    wake_on_lan=hw.wake_on_lan,suspend=hw.suspend,
    target_state="unknown",architecture_state="unknown",model=model_label(hw.model)}
  local arch,state,bits=hw.architecture,hw.architecture_state,hw.userspace_bits
  -- Invalid optional update metadata cannot invalidate explicit WOL
  -- denial or otherwise valid policy. Never coerce malformed target data.
  local invalid=(arch~=nil and not exact(arch,targets))
    or (state~=nil and not exact(state,capabilities))
    or (bits~=nil and (type(bits)~="number" or (bits~=32 and bits~=64)))
    or (state=="supported" and arch==nil)
    or ((state=="unknown" or state=="unsupported") and arch~=nil)
  if invalid then
    result.classification="invalid-update-target"
    result.target_state="invalid"
    return result
  end
  -- An architecture without explicit recognition is not a recognised
  -- installer target. Do not expose an unrecognised hint to D8.
  if state=="supported" then result.architecture=arch end
  result.architecture_state=state or "unknown"
  result.userspace_bits=bits
  -- This is eligibility evidence only, not a package/track decision.
  -- D8 must check platform, actual supported ABI, published inventory
  -- and version ordering; unknown bitness is not positive qualification.
  if state=="unsupported" then
    result.target_state="unsupported"
  elseif bits==32 then
    result.target_state="out-of-scope"
  elseif state=="supported" then
    result.target_state="reported"
  end
  return result
end
return M
