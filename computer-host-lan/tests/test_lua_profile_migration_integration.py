"""D8c2 live init/discovery wiring with fake SDK and LAN observations."""
import unittest

import test_lua_hardware_policy as harness


PRELUDE = r"""
local C=require 'computerhost.constants'
C.DRIVER_VERSION='0.5.0-beta.3'
C.PROFILE_MIGRATION_VERSION=nil
local id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
local source_id='11111111-2222-4333-8444-555555555555'
local result_id='22222222-3333-4444-8555-666666666666'
local final_id='33333333-4444-4555-8666-777777777777'
local B,L,W,N='computer-host','computer-host-linux',
  'computer-host-windows','computer-host-linux-nowake'
local R='computerhost_profile_nowake_identity_v1'
local J='computerhost_profile_migration_journal_v1'
local logs,timers,devices={}, {}, {}
package.loaded.log={
  info=function(s) logs[#logs+1]=s end,
  warn=function(s) logs[#logs+1]=s end,
  error=function(s) logs[#logs+1]=s end,
  debug=function(s) logs[#logs+1]=s end}
local switch={ID='switch',commands={on={NAME='on'},off={NAME='off'}},
  switch=function(v) return {kind='switch',value=v} end}
package.loaded['st.capabilities']={
  switch=switch,
  refresh={ID='refresh',commands={refresh={NAME='refresh'}}},
  momentary={ID='momentary',commands={push={NAME='push'}}}}
local template
package.loaded['st.driver']=function(_,t)
  template=t
  return {run=function() end}
end
package.loaded['st.mdns']={discover=function() return {found={}} end}
package.loaded['computerhost.telemetry']={
  status=function() return true end,metrics=function() return true end}
package.loaded['computerhost.power']={
  wake=function() return false,'not used' end,
  action=function() return false,'not used' end}
local active_id,active_info
package.loaded['computerhost.api']={
  fetch_health=function()
    return {id=active_id,platform=active_info.platform,status='running',
      boot_id='boot-one',uptime_seconds=10}
  end,
  fetch_info=function() return active_info end,
  fetch_metrics=function() return {id=active_id} end}
local function cap(name) return {id=name,version=1} end
local function component(name,caps)
  return {id=name,capabilities=caps}
end
local function shape(name,final,pid)
  local main={switch=cap('switch'),refresh=cap('refresh')}
  if name~=W then main.temperatureMeasurement=cap('temperatureMeasurement') end
  if name~=B then
    for _,key in ipairs({'computerHostStatus','computerCpuUsage',
        'computerMemoryUsage','computerDiskUsage','computerUptime'}) do
      main['oceancircle09600.'..key]=cap('oceancircle09600.'..key)
    end
    if name~=W then main['oceancircle09600.linuxLoad']=cap('oceancircle09600.linuxLoad') end
  end
  if final then main.firmwareUpdate=cap('firmwareUpdate') end
  local result={id=pid or source_id,components={
    main=component('main',main),
    reboot=component('reboot',{momentary=cap('momentary')})}}
  if name~=N then
    result.components.wake=component('wake',{momentary=cap('momentary')})
    result.components.suspend=component('suspend',{momentary=cap('momentary')})
  end
  return result
end
local function info(uuid,platform,wol,suspend,marked)
  local result={id=uuid,platform=platform,agent_version='0.5.0-beta.2',
    power_actions={},hostname='fixture'}
  if marked then
    result.features={'hardware-capabilities-v1'}
    result.hardware={wake_on_lan=wol,suspend=suspend,
      architecture='amd64',architecture_state='supported',userspace_bits=64}
  else
    result.features={'health','metrics'}
  end
  return result
end
local function pi(uuid)
  return info(uuid,'linux','unsupported','unsupported',true)
end
local function make_device(uuid,platform,profile,debug)
  if debug then
    profile.preferences={controlKey='PRIVATE-PROFILE-KEY'}
    profile.private_value='PRIVATE-PROFILE-VALUE'
  end
  local d={device_network_id=C.DNI_PREFIX..uuid,label='migration fixture',
    fields={[C.FIELD_UUID]=uuid,[C.FIELD_PLATFORM]=platform,
      [C.FIELD_HOST]='192.0.2.10',[C.FIELD_PORT]=8765},
    persisted={},profile=profile,events={},calls=0,
    preferences={debugLogging=debug==true,controlKey='PRIVATE-CONTROL-KEY',
      allowPowerCommands=false}}
  function d:get_field(k) return self.fields[k] end
  function d:set_field(k,v,opts)
    self.fields[k]=v
    if opts and opts.persist then
      if v==nil then self.persisted[k]=false else self.persisted[k]=v end
    end
  end
  function d:emit_event(e) self.events[#self.events+1]=e end
  function d:online() self.is_online=true end
  function d:supports_capability_by_id() return false end
  function d:try_update_metadata(metadata)
    self.calls=self.calls+1
    self.request=metadata
    local journal=self.persisted[J]
    assert(type(journal)=='table' and journal[#journal].state=='requested',
      'journal must be persisted before SDK mutation')
    if self.expected_restricted then
      assert(self.persisted[R]==uuid,'restriction must precede profile mutation')
    end
    return true
  end
  d.thread={}
  function d.thread:call_with_delay(delay,fn,name)
    local token={delay=delay,fn=fn,name=name}
    timers[name]=token
    return token
  end
  function d.thread:cancel_timer(token) end
  return d
end
local driver={
  get_devices=function() return devices end,
  try_create_device=function(_,spec) devices[#devices+1]=spec; return true end}
require 'init'
local function run_case(uuid,platform,profile_name,observation,expected_target,
    restricted,debug,final)
  active_id=uuid; active_info=observation
  local d=make_device(uuid,platform,
    shape(profile_name,final~=false,source_id),debug)
  d.expected_restricted=restricted
  devices={d}
  template.lifecycle_handlers.init(driver,d)
  assert(d.calls==0,'init must never initiate a new migration')
  if debug then
    local projection=table.concat(logs,'\n')
    assert(projection:find('CHL_PROFILE_PROJECTION BEGIN',1,true))
    assert(projection:find('profile_name=nil:<no-value>',1,true))
    assert(not projection:find('PRIVATE-CONTROL-KEY',1,true))
    assert(not projection:find('PRIVATE-PROFILE-KEY',1,true))
    assert(not projection:find('PRIVATE-PROFILE-VALUE',1,true))
  end
  template.capability_handlers.refresh.refresh(driver,d)
  if expected_target then
    assert(d.calls==1 and d.request.profile==expected_target)
    assert(d.persisted[J][1].package==C.PROFILE_MIGRATION_VERSION)
    assert(d.persisted[J][1].state=='requested')
  else
    assert(d.calls==0 and d.persisted[J]==nil)
  end
  if restricted then assert(d.persisted[R]==uuid)
  else assert(d.persisted[R]==nil) end
  return d
end
"""


class ProfileMigrationIntegrationTests(unittest.TestCase):
    def run_lua(self, body):
        harness.HardwarePolicyTests.run_lua(self, PRELUDE + body)

    def test_verified_admission_version_gate_and_platform_matrix(self):
        self.run_lua(r"""
          assert(C.PROFILE_MIGRATION_VERSION==nil,
            'D8c2 must remain inactive until D9 pins a new package')
          local gated='abababab-abab-4bab-8bab-abababababab'
          local deferred=run_case(gated,'linux',L,
            pi(gated),nil,true,true,false)
          assert(deferred.persisted[J]==nil and deferred.persisted[R]==gated)
          assert(table.concat(logs,'\n'):find('migration disabled by package version gate',1,true))
          assert(not table.concat(logs,'\n'):find('deferred until the same-name',1,true))

          C.PROFILE_MIGRATION_VERSION=C.DRIVER_VERSION
          -- A final Linux source plus explicit double denial requests no-wake.
          local pi_id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
          local d=run_case(pi_id,'linux',L,pi(pi_id),N,true,false,true)
          assert(d.fields[C.FIELD_WOL_POLICY]=='denied')

          -- A single denial remains on the already-final full Linux profile.
          local partial='cccccccc-cccc-4ccc-8ccc-cccccccccccc'
          local p=run_case(partial,'linux',L,
            info(partial,'linux','unsupported','supported',true),nil,false,false,true)
          assert(p.fields[C.FIELD_WOL_POLICY]=='denied')

          -- Legacy and malformed policy continue monitoring without mutation.
          local legacy='dddddddd-dddd-4ddd-8ddd-dddddddddddd'
          run_case(legacy,'linux',L,info(legacy,'linux',nil,nil,false),nil,false,true,true)
          assert(table.concat(logs,'\n'):find('migration not admitted by verified hardware/platform policy',1,true))
          -- A historical basic-profile device is not unconditionally promoted
          -- by init; without marked Linux policy it remains untouched.
          local basic='d1d1d1d1-d1d1-41d1-81d1-d1d1d1d1d1d1'
          run_case(basic,'linux',B,info(basic,'linux',nil,nil,false),nil,false,false,false)
          local malformed='eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee'
          run_case(malformed,'linux',L,
            {id=malformed,platform='linux',features={'hardware-capabilities-v1'},
             hardware={wake_on_lan='unsupported'},power_actions={}},nil,false,false,true)

          -- Windows source support exists, but live migration remains gated.
          local windows='ffffffff-ffff-4fff-8fff-ffffffffffff'
          run_case(windows,'windows',W,
            info(windows,'windows','supported','supported',true),nil,false,false,true)

          -- The exact migration package version must match the driver version.
          C.PROFILE_MIGRATION_VERSION='0.5.0-beta.2'
          local mismatch='12121212-1212-4212-8212-121212121212'
          local held=run_case(mismatch,'linux',L,pi(mismatch),nil,true,false,true)
          assert(held.persisted[J]==nil and held.persisted[R]==mismatch)
        """)

    def test_same_name_source_update_is_observed_before_migration_request(self):
        self.run_lua(r"""
          C.PROFILE_MIGRATION_VERSION=C.DRIVER_VERSION
          local uuid='abababab-abab-4bab-8bab-abababababab'
          active_id=uuid
          active_info=pi(uuid)
          local d=make_device(uuid,'linux',shape(L,false,source_id),true)
          d.expected_restricted=true
          devices={d}

          template.lifecycle_handlers.init(driver,d)
          template.capability_handlers.refresh.refresh(driver,d)
          assert(d.persisted[R]==uuid,'hardware restriction must be durable immediately')
          assert(d.calls==0,'legacy source must not race the implicit profile update')
          assert(d.persisted[J]==nil,'deferred source must not create a migration journal')
          assert(table.concat(logs,'\n'):find('deferred until the same-name source profile is final',1,true))

          -- SmartThings completes its same-name profile update. Use a changed
          -- UUID here; the controller must bind the request to the observed
          -- final source rather than assume the UUID was preserved.
          d.profile=shape(L,true,result_id)
          template.lifecycle_handlers.infoChanged(driver,d)
          template.capability_handlers.refresh.refresh(driver,d)
          assert(d.calls==1 and d.request.profile==N)
          assert(d.persisted[J][1].source==result_id)
          assert(d.persisted[J][1].source_name==L)
          assert(d.persisted[J][1].source_final==true)
          assert(d.persisted[J][1].state=='requested')

          -- Only the observed final no-wake shape completes the request.
          d.profile=shape(N,true,final_id)
          template.lifecycle_handlers.infoChanged(driver,d)
          assert(d.calls==1)
          assert(d.persisted[J][1].state=='complete')
          assert(d.persisted[J][1].result==final_id)
          assert(table.concat(logs,'\n'):find('migration journal records completion',1,true))
        """)

    def test_reconciliation_on_init_and_discovery_selection(self):
        self.run_lua(r"""
          C.PROFILE_MIGRATION_VERSION=C.DRIVER_VERSION
          -- Init may reconcile a previously requested transition, but never
          -- creates another metadata request.
          local completed='13131313-1313-4313-8313-131313131313'
          local done=make_device(completed,'linux',shape(N,true,result_id),false)
          local record={id=completed,package=C.PROFILE_MIGRATION_VERSION,target=N,
            source=source_id,source_name=L,source_final=true,state='requested'}
          done.fields[J]={record}; done.persisted[J]={record}
          devices={done}; active_id=completed; active_info=pi(completed)
          template.lifecycle_handlers.init(driver,done)
          assert(done.calls==0 and done.persisted[J][1].state=='complete')
          assert(done.persisted[J][1].result==result_id)

          -- Fresh discovery selects no-wake before creation from verified
          -- marked Pi metadata; legacy/unmarked Linux keeps the full profile.
          local fresh='14141414-1414-4414-8414-141414141414'
          active_id=fresh; active_info=pi(fresh)
          devices={}
          local D=require 'computerhost.discovery'
          D.process_candidate(driver,{host='192.0.2.44',port=8765})
          assert(#devices==1 and devices[1].profile==N)

          local old='15151515-1515-4515-8515-151515151515'
          active_id=old; active_info=info(old,'linux',nil,nil,false)
          devices={}
          D.process_candidate(driver,{host='192.0.2.45',port=8765})
          assert(#devices==1 and devices[1].profile==L)
        """)


    def test_beta3_completed_history_survives_beta4(self):
        self.run_lua(r"""
          C.DRIVER_VERSION='0.5.0-beta.4'
          C.PROFILE_MIGRATION_VERSION=C.DRIVER_VERSION
          local uuid='16161616-1616-4616-8616-161616161616'
          local d=make_device(uuid,'linux',shape(N,true,result_id),true)
          local old={id=uuid,package='0.5.0-beta.3',target=N,
            source=source_id,source_name=L,source_final=true,
            state='complete',result=result_id}
          d.fields[J]={old}; d.persisted[J]=d.fields[J]
          d.fields[R]=uuid; d.persisted[R]=uuid
          local journal=d.fields[J]
          active_id=uuid; active_info=pi(uuid); devices={d}
          template.lifecycle_handlers.init(driver,d)
          template.capability_handlers.refresh.refresh(driver,d)
          active_info.agent_version='0.5.0-beta.4'
          template.capability_handlers.refresh.refresh(driver,d)
          assert(d.calls==0 and d.request==nil)
          assert(d.fields[J]==journal and d.persisted[J]==journal)
          assert(#journal==1 and journal[1]==old and old.package=='0.5.0-beta.3')
          assert(old.state=='complete' and old.result==result_id)
          assert(d.profile.id==result_id and d.fields[R]==uuid)
          assert(table.concat(logs,'\n'):find('migration journal records completion',1,true))

          -- Fresh final no-wake devices do not acquire a migration entry
          -- merely because the package version changes.
          local fresh='17171717-1717-4717-8717-171717171717'
          local f=make_device(fresh,'linux',shape(N,true,result_id),false)
          active_id=fresh; active_info=pi(fresh); devices={f}
          template.lifecycle_handlers.init(driver,f)
          template.capability_handlers.refresh.refresh(driver,f)
          assert(f.calls==0 and f.persisted[J]==nil and f.fields[R]==fresh)
        """)


if __name__ == '__main__':
    unittest.main()
