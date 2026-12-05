-- Pure D8a profile decision; no metadata mutation or live callers yet.
-- Selection requires verified info. Activation must coordinate firmwareUpdate
-- and persist the restricted classification before requesting migration.
local C=require "computerhost.constants"
local Hardware=require "computerhost.hardware_policy"
local M={}
M.NOWAKE_PROFILE="computer-host-linux-nowake"

-- No architecture/model heuristic or inference from disabled power.
-- Invalid optional update metadata does not erase valid hardware policy.
function M.explicit_nowake(info)
  if type(info)~="table" or info.platform~="linux" then return false end
  local policy=Hardware.parse(info)
  return policy.policy_valid and policy.wake_on_lan=="unsupported"
    and policy.suspend=="unsupported"
end

-- A previously verified restriction must survive missing/legacy metadata,
-- offline restarts and later contradictory observations. Reclassification
-- requires the separately qualified rollback/recovery path, not this function.
-- prior_nowake is an already identity-bound durable fact, NOT an app setting.
-- Return nil on unknown platform; do not guess Linux for migration.
function M.select(platform,verified_info,prior_nowake)
  if not C.PLATFORMS[platform] then return nil end
  if platform=="linux" and (prior_nowake==true or M.explicit_nowake(verified_info)) then
    return M.NOWAKE_PROFILE
  end
  return C.profile_for(platform)
end

-- Beta/private migration admission is stricter than profile selection.
-- Unmarked or malformed Linux metadata retains the existing profile. Windows
-- remains disabled until its real-hub SDK capture and continuity acceptance.
function M.migration_admissible(info)
  if type(info)~="table" or info.platform~="linux" then return false end
  return Hardware.parse(info).policy_valid
end

return M
