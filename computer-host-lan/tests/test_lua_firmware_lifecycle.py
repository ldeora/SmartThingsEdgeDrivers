"""Real Lua tests of D8 firmware reporting; SDK and storage are mocked."""
import unittest
import test_lua_hardware_policy as harness


PRELUDE = r"""
local errors={}
package.loaded.log={info=function() end,error=function(e) errors[#errors+1]=e end}
local fw={ID='firmwareUpdate',commands={
  checkForFirmwareUpdate={NAME='checkForFirmwareUpdate'},
  updateFirmware={NAME='updateFirmware'}},state={}}
for _,a in ipairs({'supportedCommands','supportsProgressReports',
                  'currentVersion','availableVersion','updateAvailable'}) do
  fw[a]=function(v) return {attribute=a,value=v.value} end
end
for _,s in ipairs({'normalOperation','updateInProgress'}) do
  fw.state[s]=function() return {attribute='state',value=s} end
end
package.loaded['st.capabilities']={firmwareUpdate=fw}
local C=require 'computerhost.constants'
local F=require 'computerhost.firmware'
local targets=require 'computerhost.agent_update_targets'
local id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
local other='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
local OBS='computerhost_firmware_observation_v1'
local REQ='computerhost_firmware_request_v1'
local RET='computerhost_firmware_retraction_required_v1'
local now=100000
os.time=function() return now end
local function device(platform,saved)
  local d={fields={},persisted={},events={},status={},supported=true,
    device_network_id=C.DNI_PREFIX..id,preferences={}}
  for k,v in pairs(saved or {}) do d.fields[k]=v; d.persisted[k]=v end
  d.fields[C.FIELD_UUID]=id
  d.fields[C.FIELD_PLATFORM]=platform or 'linux'
  function d:supports_capability_by_id(capability,component)
    return self.supported and capability=='firmwareUpdate' and component=='main'
  end
  function d:get_field(key)
    if self.fields[key]==nil then return end
    return self.fields[key]
  end
  function d:set_field(key,value,opts)
    self.fields[key]=value
    if opts and opts.persist then self.persisted[key]=value end
  end
  function d:emit_event(event)
    if self.fail or self.fail_attribute==event.attribute then error('private fixture SDK error') end
    self.events[#self.events+1]=event
    self.status[event.attribute]=event.value
  end
  return d
end
local function info(version,arch,platform)
  return {id=id,platform=platform or 'linux',agent_version=version,
    features={'hardware-capabilities-v1','private-feature'},
    hardware={wake_on_lan='unsupported',suspend='unsupported',
      architecture=arch or 'arm64',architecture_state='supported',userspace_bits=64,
      model='private-model'},hostname='private-host',control_key='private-key'}
end
local function partial()
  targets.track='beta'; targets.targets={linux={arm64='0.5.0-beta.3'}}
end
local function observe(d,i)
  assert(F.observe(d,i)); assert(F.publish(d))
end
"""


class FirmwareLifecycleTests(unittest.TestCase):
    def run_lua(self, body):
        harness.HardwarePolicyTests.run_lua(self, PRELUDE + body)

    def test_empty_inventory_and_normalized_observation(self):
        self.run_lua(r"""
          local d=device()
          assert(F.available())
          assert(F.publish(d,true) and #d.events==0)
          observe(d,info('0.5.0-beta.2'))
          assert(d.status.currentVersion=='0.5.0-beta.2')
          assert(d.status.availableVersion==d.status.currentVersion)
          assert(not d.status.updateAvailable and d.status.state=='normalOperation')
          assert(d.status.supportsProgressReports==false)
          assert(d.status.supportedCommands[2]=='updateFirmware')
          assert(d.persisted[OBS]==id..':linux:0.5.0-beta.2:reported_arm64')
          local n=#d.events
          F.publish(d); assert(#d.events==n)
          F.request(nil,d,{}); assert(d.persisted[REQ]==nil)
          partial()
          F.publish(d)
          assert(d.status.updateAvailable and d.status.availableVersion=='0.5.0-beta.3')
          -- Raw hostname, model, feature and credential strings were never saved.
          for _,value in pairs(d.persisted) do
            assert(type(value)=='string' and not value:find('private',1,true))
          end
        """)

    def test_manual_request_restart_completion_expiry_and_target_change(self):
        self.run_lua(r"""
          partial()
          local d=device()
          observe(d,info('0.5.0-beta.2'))
          F.request(nil,d,{})
          assert(d.status.state=='updateInProgress' and d.status.updateAvailable)
          local req=d.persisted[REQ]
          assert(req==id..':linux:0.5.0-beta.3:'..now)
          assert(F.needs_metadata(d,'scheduled'))
          now=now+5
          F.request(nil,d,{})
          assert(d.persisted[REQ]==req)
          local restarted=device('linux',d.persisted)
          assert(F.publish(restarted,true))
          assert(restarted.status.state=='updateInProgress')
          -- At the timeout boundary an actual caller must read metadata first.
          now=100000+F.REQUEST_TIMEOUT
          assert(F.needs_metadata(restarted,'scheduled'))
          observe(restarted,info('0.5.0-beta.3'))
          assert(restarted.status.currentVersion=='0.5.0-beta.3')
          assert(not restarted.status.updateAvailable and restarted.persisted[REQ]==nil)
          assert(restarted.status.state=='normalOperation')
          assert(restarted.events[#restarted.events].attribute=='state')
          -- No successful read at expiry: retain old version/offer, not success.
          F.publish(d)
          assert(d.status.currentVersion=='0.5.0-beta.2' and d.status.updateAvailable)
          assert(d.status.state=='normalOperation' and d.persisted[REQ]==nil)
          assert(not F.needs_metadata(d,'scheduled'))
          assert(F.needs_metadata(d,'firmware check'))
          F.request(nil,d,{})
          assert(d.persisted[REQ]~=req)
          targets.targets.linux.arm64='0.5.0-beta.4'
          F.publish(d)
          assert(d.status.state=='normalOperation' and d.status.updateAvailable)
          assert(d.persisted[REQ]==nil)
          F.request(nil,d,{})
          now=now-1
          F.publish(d)
          assert(d.status.state=='normalOperation' and d.persisted[REQ]==nil)
        """)

    def test_rc_replaces_beta_offer_and_acknowledges_manual_upgrade(self):
        self.run_lua(r"""
          partial()
          local d=device()
          observe(d,info('0.5.0-beta.2'))
          F.request(nil,d,{})
          assert(d.status.state=='updateInProgress')
          targets.track='rc'
          targets.targets={linux={amd64='0.5.0-rc.1',arm64='0.5.0-rc.1'},
            windows={amd64='0.3.0-rc.1'}}
          local restarted=device('linux',d.persisted)
          assert(F.publish(restarted,true))
          assert(restarted.status.updateAvailable and restarted.status.availableVersion=='0.5.0-rc.1')
          assert(restarted.status.state=='normalOperation' and restarted.persisted[REQ]==nil)
          observe(restarted,info('0.5.0-beta.4'))
          F.request(nil,restarted,{})
          assert(restarted.status.state=='updateInProgress')
          assert(restarted.persisted[REQ]==id..':linux:0.5.0-rc.1:'..now)
          observe(restarted,info('0.5.0-rc.1'))
          assert(restarted.status.currentVersion=='0.5.0-rc.1')
          assert(not restarted.status.updateAvailable and restarted.persisted[REQ]==nil)
          assert(restarted.status.state=='normalOperation')
          local w=device('windows')
          observe(w,info('0.3.0-beta.5','amd64','windows'))
          assert(w.status.updateAvailable and w.status.availableVersion=='0.3.0-rc.1')
          observe(w,info('0.3.0','amd64','windows'))
          assert(not w.status.updateAvailable)
        """)

    def test_hardware_invalidates_offer_without_losing_version(self):
        self.run_lua(r"""
          partial()
          local d=device()
          local valid=info('0.5.0-beta.2')
          observe(d,valid); F.request(nil,d,{})
          assert(d.status.updateAvailable and d.persisted[REQ])
          local bad=info('0.5.0-beta.2')
          bad.hardware.architecture='private-invalid'
          observe(d,bad)
          assert(d.status.currentVersion=='0.5.0-beta.2' and not d.status.updateAvailable)
          assert(d.persisted[REQ]==nil and not d.persisted[OBS]:find('private',1,true))
          observe(d,valid); F.request(nil,d,{})
          bad.agent_version='private-invalid'
          observe(d,bad)
          assert(d.status.currentVersion=='0.5.0-beta.2' and not d.status.updateAvailable)
          assert(d.status.state=='normalOperation' and d.persisted[REQ]==nil)
          local restarted=device('linux',d.persisted)
          F.publish(restarted,true); assert(not restarted.status.updateAvailable)
          observe(restarted,valid); assert(restarted.status.updateAvailable)
          -- A corrupted or cross-platform class never enables a target.
          restarted.fields[OBS]=id..':linux:0.5.0-beta.2:legacy_windows'
          F.publish(restarted); assert(not restarted.status.updateAvailable)
          restarted.fields[OBS]=id..':linux:0.5.0-beta.2:arbitrary'
          F.publish(restarted); assert(not restarted.status.updateAvailable)
        """)

    def test_identity_conflict_unconfirmed_and_explicit_invalidation(self):
        self.run_lua(r"""
          partial()
          local d=device()
          local valid=info('0.5.0-beta.2')
          observe(d,valid); F.request(nil,d,{})
          d.fields[C.FIELD_IDENTITY_CONFLICT]=true
          F.publish(d)
          assert(d.status.currentVersion=='0.5.0-beta.2' and not d.status.updateAvailable)
          assert(d.persisted[REQ]==nil)
          d.fields[C.FIELD_IDENTITY_CONFLICT]=nil
          F.publish(d); assert(not d.status.updateAvailable)
          observe(d,valid); assert(d.status.updateAvailable)
          d.fields[C.FIELD_ENDPOINT_UNCONFIRMED]=true
          F.publish(d); assert(not d.status.updateAvailable)
          d.fields[C.FIELD_ENDPOINT_UNCONFIRMED]=nil
          F.publish(d); assert(not d.status.updateAvailable)
          observe(d,valid)
          F.invalidate(d); F.publish(d); assert(not d.status.updateAvailable)
          observe(d,valid)
          local wrong=info('0.5.0-beta.3'); wrong.id=other
          observe(d,wrong)
          assert(d.status.currentVersion=='0.5.0-beta.2' and not d.status.updateAvailable)
          observe(d,valid)
          local foreign=device('windows',d.persisted)
          F.publish(foreign,true); assert(#foreign.events==2)
          assert(foreign.status.updateAvailable==false and foreign.status.currentVersion==nil)
          local corrupt=device('linux',d.persisted)
          corrupt.fields[C.FIELD_UUID]=other
          F.publish(corrupt,true); assert(#corrupt.events==2)
          assert(corrupt.status.updateAvailable==false and corrupt.status.currentVersion==nil)
          assert(corrupt.persisted[OBS]==nil)
        """)

    def test_legacy_and_windows_target_rules_survive_persistence(self):
        self.run_lua(r"""
          partial()
          local d=device()
          observe(d,{id=id,platform='linux',agent_version='0.5.0-beta.1'})
          assert(not d.status.updateAvailable)
          targets.targets.linux.amd64='0.5.0-beta.3'
          F.publish(d); assert(d.status.updateAvailable)
          targets.targets.linux.amd64=nil
          F.publish(d); assert(not d.status.updateAvailable)
          targets.track='stable'
          targets.targets={windows={amd64='0.3.0'},linux={amd64='0.5.0',arm64='0.5.0'}}
          local w=device('windows')
          observe(w,{id=id,platform='windows',agent_version='0.2.0-alpha.1'})
          assert(w.status.updateAvailable and w.status.availableVersion=='0.3.0')
          local unknown=info('0.2.10','amd64','windows')
          unknown.hardware.architecture=nil; unknown.hardware.architecture_state='unknown'
          observe(w,unknown); assert(not w.status.updateAvailable)
          observe(w,info('0.2.10','amd64','windows'))
          assert(w.status.updateAvailable)
          observe(w,info('0.3.1','amd64','windows')); assert(not w.status.updateAvailable)
          targets.track='beta'; targets.targets={windows={amd64='0.4.0-beta.1'}}
          F.publish(w); assert(not w.status.updateAvailable)
        """)

    def test_damaged_observation_retracts_previously_published_offer(self):
        self.run_lua(r"""
          partial()
          local d=device()
          observe(d,info('0.5.0-beta.2'))
          F.request(nil,d,{})
          assert(d.status.updateAvailable and d.status.state=='updateInProgress')
          d.fields[OBS]=string.rep('x',161)
          local previous=d.status.currentVersion
          F.publish(d)
          assert(not d.status.updateAvailable and d.status.state=='normalOperation')
          assert(d.status.currentVersion==previous and d.persisted[REQ]==nil)
          -- A restart with an unreadable observation but a pending record
          -- can retract availability without inventing a version.
          local restarted=device('linux',{[OBS]='invalid',[REQ]=id..':linux:0.5.0-beta.3:'..now})
          F.publish(restarted,true)
          assert(restarted.status.currentVersion==nil and restarted.status.updateAvailable==false)
          assert(restarted.status.state=='normalOperation' and restarted.persisted[REQ]==nil)
        """)

    def test_restart_retracts_unreadable_offer_without_pending_request(self):
        self.run_lua(r"""
          partial()
          local d=device()
          observe(d,info('0.5.0-beta.2'))
          assert(d.status.updateAvailable and d.persisted[REQ]==nil)
          assert(d.persisted[RET]=='required')
          -- The application retains the events; only durable device fields
          -- survive restart. None of the event caches survives.
          for _,scenario in ipairs({'damaged','missing','platform','uuid','dni','invalidated'}) do
            local restarted=device('linux',d.persisted)
            for k,v in pairs(d.status) do restarted.status[k]=v end
            if scenario=='damaged' then restarted.fields[OBS]=string.rep('x',161)
            elseif scenario=='missing' then restarted.fields[OBS]=nil
            elseif scenario=='platform' then restarted.fields[C.FIELD_PLATFORM]='windows'
            elseif scenario=='uuid' then restarted.fields[C.FIELD_UUID]=other
            elseif scenario=='dni' then restarted.device_network_id=C.DNI_PREFIX..other
            else
              restarted.fields[C.FIELD_PLATFORM]='windows'
              F.invalidate(restarted)
            end
            assert(restarted.fields.computerhost_firmware_published_update==nil)
            assert(F.publish(restarted))
            assert(#restarted.events==2,scenario)
            assert(restarted.events[1].attribute=='updateAvailable')
            assert(restarted.events[2].attribute=='state')
            assert(not restarted.status.updateAvailable and restarted.status.state=='normalOperation')
            assert(restarted.status.currentVersion=='0.5.0-beta.2')
            assert(restarted.persisted[RET]==nil)
            F.publish(restarted); assert(#restarted.events==2)
          end
        """)

    def test_retraction_marker_survives_partial_emission_and_restart(self):
        self.run_lua(r"""
          partial()
          local d=device()
          assert(F.observe(d,info('0.5.0-beta.2')))
          -- Positive availability succeeds; the following state event fails.
          d.fail_attribute='state'
          assert(not F.publish(d,true))
          assert(d.status.updateAvailable and d.persisted[RET]=='required')
          local restarted=device('linux',d.persisted)
          restarted.fields[OBS]=nil
          restarted.persisted[OBS]=nil
          restarted.fail_attribute='state'
          assert(not F.publish(restarted))
          assert(restarted.status.updateAvailable==false and restarted.persisted[RET]=='required')
          local retry=device('linux',restarted.persisted)
          assert(F.publish(retry))
          assert(retry.status.updateAvailable==false and retry.status.state=='normalOperation')
          assert(retry.persisted[RET]==nil and #retry.events==2)
          -- Valid no-offer observation also clears the marker only after
          -- both retraction events succeed.
          local valid=device('linux',d.persisted)
          targets.targets={}
          valid.fail_attribute='state'
          assert(not F.publish(valid,true) and valid.persisted[RET]=='required')
          valid.fail_attribute=nil
          assert(F.publish(valid) and valid.persisted[RET]==nil)
          local n=#valid.events
          F.publish(valid); assert(#valid.events==n)
          -- A new device with no observation must stay silent.
          local fresh=device()
          F.publish(fresh,true); assert(#fresh.events==0 and fresh.persisted[RET]==nil)
        """)

    def test_stored_evidence_vocabulary_is_explicit(self):
        self.run_lua(r"""
          local Update=require 'computerhost.update_policy'
          for _,platform in ipairs({'linux','windows'}) do
            for _,evidence in ipairs({'reported_amd64','reported_arm64','legacy_windows',
                'complete_linux','unsupported_or_unverified_abi','ineligible_hardware','arbitrary'}) do
              local expected=evidence=='reported_amd64' or evidence=='unsupported_or_unverified_abi'
                or evidence=='ineligible_hardware' or (platform=='linux' and
                  (evidence=='reported_arm64' or evidence=='complete_linux'))
                or (platform=='windows' and evidence=='legacy_windows')
              assert(Update.evidence_valid(platform,evidence)==expected)
            end
          end
          partial()
          local d=device()
          observe(d,info('0.5.0-beta.2'))
          d.fields[OBS]=id..':linux:0.5.0-beta.2:arbitrary'
          F.publish(d)
          assert(not d.status.updateAvailable and d.status.currentVersion=='0.5.0-beta.2')
          F.invalidate(d)
          assert(d.persisted[OBS]==id..':linux:0.5.0-beta.2:ineligible_hardware')
        """)

    def test_sdk_missing_support_and_event_failure(self):
        self.run_lua(r"""
          partial()
          local d=device()
          d.supported=false
          assert(not F.observe(d,info('0.5.0-beta.2')))
          assert(not F.publish(d,true) and not F.needs_metadata(d,'firmware check'))
          F.request(nil,d,{})
          assert(next(d.persisted)==nil and #d.events==0)
          d.supported=true
          F.observe(d,info('0.5.0-beta.2'))
          d.fail=true
          assert(not F.publish(d,true))
          assert(#errors==1 and not errors[1]:find('private',1,true))
          d.fail=false
          assert(F.publish(d) and d.status.updateAvailable)
          local checked=false
          local handlers={}
          F.register_handlers(handlers,function() checked=true end)
          handlers.firmwareUpdate.checkForFirmwareUpdate()
          assert(checked and handlers.firmwareUpdate.updateFirmware==F.request)
          package.loaded['st.capabilities']={}
          package.loaded['computerhost.firmware']=nil
          local missing=require 'computerhost.firmware'
          assert(not missing.available() and not missing.supported(d))
          assert(not missing.publish(d,true) and not missing.needs_metadata(d,'firmware check'))
          local empty={}
          missing.register_handlers(empty,function() error('unexpected') end)
          assert(next(empty)==nil)
        """)


if __name__ == '__main__':
    unittest.main()
