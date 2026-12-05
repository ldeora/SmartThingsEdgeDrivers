-- Developer-only diagnostic. Inspect only the profile projection.
-- Never serialize the whole device, preferences, network data or SDK errors.
local M={}
local function typed(value,uuid,version)
  local kind=type(value)
  if kind=="string" then
    -- IDs are structural tokens, not arbitrary strings. Flag unusual
    -- bytes/types without printing them; the capture is not acceptable
    -- evidence until any redaction is independently investigated.
    local valid=#value>0 and #value<=128 and value:match("^[%w_.-]+$")
    if version then valid=valid and value:match("^%d+%.?%d*$") end
    if uuid then
      valid=valid and #value==36 and value:match("^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$")
    end
    return valid and "string:"..value or "string:<redacted>"
  end
  if kind=="number" and value==value and value>-1000000000 and value<1000000000 then
    return "number:"..tostring(value)
  end
  if kind=="boolean" then return "boolean:"..tostring(value) end
  return kind..":<no-value>"
end

function M.lines(profile)
  if type(profile)~="table" then
    return {"BEGIN profile="..type(profile),"END incomplete"}
  end
  local id=typed(profile.id,true)
  local components=profile.components
  -- Read name explicitly, including an SDK-provided __index value.
  -- Enumeration alone cannot establish that the property is absent.
  local rows={"BEGIN profile_id="..id.." components="..type(components)..
    " profile_name="..typed(profile.name)}
  if type(components)~="table" then
    rows[#rows+1]="END incomplete"
    return rows
  end
  local count=0
  local function add(row)
    count=count+1
    if count>96 or #row>640 then error("projection limit") end
    rows[#rows+1]=row
  end
  -- Top-level keys are evidence of the SDK representation, not an
  -- invitation to serialize their values. Only name above is exposed.
  for key,value in pairs(profile) do
    if key~="id" and key~="components" then
      add("TOP profile_key="..typed(key).." value_type="..type(value))
    end
  end
  for key,component in pairs(components) do
    local prefix="component_key="..typed(key)
    if type(component)~="table" then
      add("COMP "..prefix.." entry="..type(component))
    else
      add("COMP "..prefix.." id="..typed(component.id)..
        " capabilities="..type(component.capabilities))
      if type(component.capabilities)=="table" then
        for capkey,capability in pairs(component.capabilities) do
          local cap="CAP "..prefix.." capability_key="..typed(capkey)
          if type(capability)=="table" then
            add(cap.." id="..typed(capability.id).." version="..typed(capability.version,false,true))
          else
            add(cap.." entry="..type(capability))
          end
        end
      end
    end
  end
  -- Sort structural records, keeping the begin/end framing independent of
  -- pairs() traversal order. Retain all unexpected component/capability keys.
  local sorted={}
  for n=2,#rows do sorted[#sorted+1]=rows[n] end
  table.sort(sorted)
  for n,row in ipairs(sorted) do rows[n+1]=row end
  rows[#rows+1]="END rows="..count
  return rows
end

function M.capture(device,write)
  local ok,rows=pcall(function() return M.lines(device.profile) end)
  if not ok then
    write("CHL_PROFILE_CAPTURE ERROR projection refused")
    return false
  end
  for _,row in ipairs(rows) do write("CHL_PROFILE_CAPTURE "..row) end
  return true
end
return M
