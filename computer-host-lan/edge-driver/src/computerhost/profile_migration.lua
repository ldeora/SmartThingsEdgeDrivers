-- D8c1/D8c2: durable, bounded migration controller. The live caller is
-- restricted to verified current-endpoint metadata and an exact D9 package pin.
-- Local recognition uses the SDK's actual component/capability map,
-- not a presumed profile.name. Cloud ID/name mapping is a qualification gate.
local C=require "computerhost.constants"
local U=require "computerhost.util"
local Policy=require "computerhost.wake_policy"
local Select=require "computerhost.profile_policy"
local Update=require "computerhost.update_policy"
local M={}
local RESTRICTED="computerhost_profile_nowake_identity_v1"
local JOURNAL="computerhost_profile_migration_journal_v1"
local MAX_ATTEMPTS=16
local N=C.NAMESPACE.."."
local BASIC=C.BASIC_PROFILE_NAME
local LINUX=C.PROFILE_NAME
local WINDOWS=C.WINDOWS_PROFILE_NAME
local NOWAKE=Select.NOWAKE_PROFILE

local function signature(name,final)
  local main={switch=true,refresh=true}
  if name~=WINDOWS then main.temperatureMeasurement=true end
  if name~=BASIC then
    for _,cap in ipairs({"computerHostStatus","computerCpuUsage",
        "computerMemoryUsage","computerDiskUsage","computerUptime"}) do
      main[N..cap]=true
    end
    if name~=WINDOWS then main[N.."linuxLoad"]=true end
  end
  if final then main.firmwareUpdate=true end
  local result={main=main,reboot={momentary=true}}
  if name~=NOWAKE then
    result.wake={momentary=true}
    result.suspend={momentary=true}
  end
  return result
end

local function matches(components,expected)
  if type(components)~="table" then return false end
  for component,entry in pairs(components) do
    local wanted=expected[component]
    if not wanted or type(entry)~="table" or entry.id~=component
        or type(entry.capabilities)~="table" then return false end
    for id,cap in pairs(entry.capabilities) do
      if not wanted[id] or type(cap)~="table" or cap.id~=id
          or cap.version~=1 then return false end
    end
    for id in pairs(wanted) do
      if not entry.capabilities[id] then return false end
    end
  end
  for component in pairs(expected) do
    if not components[component] then return false end
  end
  return true
end

-- Returns a known source/target shape, whether it is final, and observed
-- cloud ID. No claim that a shape alone proves the cloud's YAML name.
function M.inspect(profile)
  if type(profile)~="table" or not U.uuid_valid(profile.id) then return nil end
  for _,name in ipairs({BASIC,LINUX,WINDOWS,NOWAKE}) do
    if matches(profile.components,signature(name,true)) then
      return name,true,profile.id
    end
    if name~=NOWAKE and matches(profile.components,signature(name,false)) then
      return name,false,profile.id
    end
  end
  return nil
end

local function projection_value(value,uuid,version)
  local kind=type(value)
  if kind=="string" then
    local valid=#value>0 and #value<=128 and value:match("^[%w_.-]+$")
    if version then valid=valid and value:match("^%d+%.?%d*$") end
    if uuid then
      valid=valid and #value==36 and value:match(
        "^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$")
    end
    return valid and "string:"..value or "string:<redacted>"
  end
  if kind=="number" and value==value and value>-1000000000 and value<1000000000 then
    return "number:"..tostring(value)
  end
  if kind=="boolean" then return "boolean:"..tostring(value) end
  return kind..":<no-value>"
end

local function projection_rows(profile)
  if type(profile)~="table" then
    return {"BEGIN profile="..type(profile),"END incomplete"}
  end
  local components=profile.components
  local rows={"BEGIN profile_id="..projection_value(profile.id,true)..
    " components="..type(components).." profile_name="..projection_value(profile.name)}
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
  for key,value in pairs(profile) do
    if key~="id" and key~="components" then
      add("TOP profile_key="..projection_value(key).." value_type="..type(value))
    end
  end
  for key,component in pairs(components) do
    local prefix="component_key="..projection_value(key)
    if type(component)~="table" then
      add("COMP "..prefix.." entry="..type(component))
    else
      add("COMP "..prefix.." id="..projection_value(component.id)..
        " capabilities="..type(component.capabilities))
      if type(component.capabilities)=="table" then
        for capkey,capability in pairs(component.capabilities) do
          local cap="CAP "..prefix.." capability_key="..projection_value(capkey)
          if type(capability)=="table" then
            add(cap.." id="..projection_value(capability.id)..
              " version="..projection_value(capability.version,false,true))
          else
            add(cap.." entry="..type(capability))
          end
        end
      end
    end
  end
  local sorted={}
  for n=2,#rows do sorted[#sorted+1]=rows[n] end
  table.sort(sorted)
  for n,row in ipairs(sorted) do rows[n+1]=row end
  rows[#rows+1]="END rows="..count
  return rows
end

-- Read-only and deliberately narrow: callers pass only device.profile, never
-- the device object. The callback receives structural keys/types, not values.
function M.debug_projection(profile,write)
  if type(write)~="function" then return false end
  local ok,rows=pcall(projection_rows,profile)
  if not ok then
    pcall(write,"CHL_PROFILE_PROJECTION ERROR projection refused")
    return false
  end
  for _,row in ipairs(rows) do
    if not pcall(write,"CHL_PROFILE_PROJECTION "..row) then return false end
  end
  return true
end

local function bound_identity(device)
  local id=U.uuid_from_dni(device.device_network_id)
  if id and device:get_field(C.FIELD_UUID)==id then return id end
end

local function verified(device,info)
  local id=bound_identity(device)
  local platform=device:get_field(C.FIELD_PLATFORM)
  return id and C.PLATFORMS[platform] and type(info)=="table"
    and info.id==id and info.platform==platform
    and Policy.identity_matches(device,id,platform)
    and not Policy.endpoint_error(device)
end

-- Caller must supply fresh verified current-endpoint info. The restriction
-- is independent of firmware target eligibility or agent version.
function M.observe(device,info)
  if not verified(device,info) then return false,"unverified" end
  local id=bound_identity(device)
  local restriction=device:get_field(RESTRICTED)
  if restriction~=nil and restriction~=id then return false,"restriction_mismatch" end
  if Select.explicit_nowake(info) and restriction~=id then
    device:set_field(RESTRICTED,id,{persist=true})
  end
  return true
end

function M.target(device,info)
  local id=bound_identity(device)
  if not id or not verified(device,info) then return nil,"unverified" end
  local restriction=device:get_field(RESTRICTED)
  if restriction~=nil and restriction~=id then return nil,"restriction_mismatch" end
  local platform=device:get_field(C.FIELD_PLATFORM)
  if restriction==id and platform~="linux" then return nil,"restriction_mismatch" end
  return Select.select(platform,info,restriction==id)
end

local function target_valid(target)
  return target==LINUX or target==WINDOWS or target==NOWAKE
end

local function package_valid(version)
  return type(version)=="string" and Update.compare(version,version)==0
end

-- No eviction that could silently re-enable a consumed attempt. Bounded
-- total history; overflow/corruption stops for maintainer investigation.
local function journal(device,id)
  local raw=device:get_field(JOURNAL)
  if raw==nil then return {} end
  if type(raw)~="table" then return nil end
  local count,max_index=0,0
  local seen={}
  local copy={}
  for k,entry in pairs(raw) do
    if type(k)~="number" or k%1~=0 or k<1 or k>MAX_ATTEMPTS
        or type(entry)~="table" then return nil end
    count=count+1; max_index=math.max(max_index,k)
    for field in pairs(entry) do
      if field~="id" and field~="package" and field~="target"
          and field~="source" and field~="source_name" and field~="source_final"
          and field~="state" and field~="result" then return nil end
    end
    if entry.id~=id or not package_valid(entry.package) or not target_valid(entry.target)
        or not U.uuid_valid(entry.source)
        or (entry.source_name~=BASIC and entry.source_name~=LINUX and entry.source_name~=WINDOWS)
        or entry.source_final~=true
        or (entry.source_name==WINDOWS and entry.target~=WINDOWS)
        or (entry.source_name==LINUX and entry.target==WINDOWS)
        or (entry.source_name==entry.target and entry.source_final)
        or (entry.state~="requested" and entry.state~="failed" and entry.state~="complete"
            and entry.state~="mismatch" and entry.state~="superseded")
        or (entry.state=="complete" and not U.uuid_valid(entry.result))
        or (entry.state~="complete" and entry.result~=nil) then return nil end
    local key=entry.package..":"..entry.target
    if seen[key] then return nil end
    seen[key]=true
    copy[k]={id=entry.id,package=entry.package,target=entry.target,
      source=entry.source,source_name=entry.source_name,source_final=entry.source_final,
      state=entry.state,result=entry.result}
  end
  if count~=max_index then return nil end
  for k=1,count-1 do
    local previous,next_entry=copy[k],copy[k+1]
    local ordering=Update.compare(previous.package,next_entry.package)
    if not ordering or ordering>0 then return nil end
    if previous.state=="superseded" then
      if ordering~=-1 or previous.target~=next_entry.target
          or previous.source~=next_entry.source
          or previous.source_name~=next_entry.source_name
          or previous.source_final~=next_entry.source_final then return nil end
    elseif previous.state~="complete" then return nil end
  end
  if count>0 and copy[count].state=="superseded" then return nil end
  return copy
end

local function save(device,entries)
  device:set_field(JOURNAL,entries,{persist=true})
end

-- Verification only; can run at init/infoChanged without fresh agent info.
-- A pending request is NOT completion. An unrelated metadata callback with
-- the original shape/ID cannot trigger another request.
function M.reconcile(device,package)
  local id=bound_identity(device)
  if not id or not package_valid(package) then return "blocked" end
  local entries=journal(device,id)
  if not entries then return "blocked" end
  local last=entries[#entries]
  if not last then return "none" end
  if last.state~="requested" and last.state~="failed" then return last.state end
  -- Completion is an observed profile fact, not a package-version fact.
  -- An SDK failure does not prove that the asynchronous request did not land.
  if Policy.endpoint_error(device) then return "blocked" end
  local restriction=device:get_field(RESTRICTED)
  if restriction~=nil and restriction~=id then return "blocked" end
  local name,final,profile_id=M.inspect(device.profile)
  -- A temporarily unavailable profile projection is not evidence of a
  -- different profile. Keep the durable request pending for a later callback.
  if not profile_id then return "blocked" end
  if name==last.target and final then
    local platform=device:get_field(C.FIELD_PLATFORM)
    if (platform=="windows" and name==WINDOWS)
        or (platform=="linux" and (name==LINUX or name==NOWAKE)) then
      last.state="complete"; last.result=profile_id
      save(device,entries)
      return "complete"
    end
  end
  -- Same source ID may simply mean the asynchronous cloud request has not
  -- taken effect. Any different unexpected profile is a terminal mismatch.
  if profile_id==last.source and name==last.source_name and final==last.source_final then
    return last.state
  end
  last.state="mismatch"; save(device,entries)
  return "mismatch"
end

-- Make at most one asynchronous metadata request per exact release version
-- and target. The operator must qualify a unique package for each such
-- version; the actual platform package ID/version is recorded externally.
-- Do not run this function for a discovery candidate, unconfirmed endpoint
-- or on an ordinary offline init; only the verified metadata path may call.
function M.ensure(device,info,package)
  if not package_valid(package) then return "blocked" end
  local observed=M.observe(device,info)
  if not observed then return "blocked" end
  local target=M.target(device,info)
  if not target then return "blocked" end
  local id=bound_identity(device)
  local state=M.reconcile(device,package)
  if state=="blocked" or state=="mismatch" then return state end
  local name,final,profile_id=M.inspect(device.profile)
  if not name then return "blocked" end
  -- A package upload may update a same-name profile asynchronously. Do not
  -- race that implicit update with a different profile request. The source
  -- must already expose the exact final shape (including firmwareUpdate).
  -- This is deliberately a safe deferral: a later verified metadata poll
  -- retries after SmartThings reports the same-name profile update.
  if not final then return "deferred" end
  if name==target then return "already_final" end
  -- Never implicitly reverse nowake, or cross OS profiles. Rollback is a
  -- separately authorized and qualified operation, not a missing marker.
  if name==NOWAKE or (name~=BASIC and name~=C.profile_for(info.platform)) then
    return "blocked"
  end
  local entries=journal(device,id)
  if not entries or #entries>=MAX_ATTEMPTS then return "blocked" end
  local last=entries[#entries]
  if last then
    local ordering=Update.compare(last.package,package)
    if not ordering or ordering>0 then return "blocked" end
    if last.state=="requested" or last.state=="failed" then
      -- A later qualified package may retry the SAME target from the exact
      -- original source. Never issue competing targets while an earlier
      -- cloud request may still land; resolve that case with the maintainer.
      if ordering~=-1 or last.target~=target or last.source~=profile_id
          or last.source_name~=name or last.source_final~=final then
        if ordering==0 then return last.state end
        return "blocked"
      end
      last.state="superseded"
    elseif last.state~="complete" then return "blocked" end
  end
  for _,entry in ipairs(entries) do
    if entry.package==package and entry.target==target then return "blocked" end
  end
  if type(device.try_update_metadata)~="function" then return "blocked" end
  local entry={id=id,package=package,target=target,source=profile_id,
    source_name=name,source_final=final,state="requested"}
  entries[#entries+1]=entry
  -- Request persistent storage before mutation. The old attempt's
  -- supersession and the new attempt are written together. Hub crash
  -- durability/order must be established in physical qualification.
  save(device,entries)
  local ok,result,err=pcall(device.try_update_metadata,device,{profile=target})
  if not ok or result==false or (result==nil and err~=nil) then
    -- Re-read to avoid overwriting a reentrant completion callback.
    local current=journal(device,id)
    local latest=current and current[#current]
    if latest and latest.package==package and latest.target==target
        and latest.state=="requested" then
      latest.state="failed"; save(device,current)
    elseif latest and latest.package==package and latest.target==target
        and latest.state=="complete" then
      return "complete"
    end
    return "failed"
  end
  -- Some SDK versions return nil for an accepted request. Inspect only the
  -- actual subsequent profile, not the call's return value, for completion.
  return M.reconcile(device,package)
end

return M
