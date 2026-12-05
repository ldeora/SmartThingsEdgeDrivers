"""Real init/discovery/firmware integration; fake SDK, clock and LAN I/O."""
import unittest
import test_lua_hardware_policy as harness
import test_lua_firmware_lifecycle as lifecycle


INTEGRATION = r"""
local caps=package.loaded['st.capabilities']
caps.switch={ID='switch',switch=function(v) return {attribute='switch',value=v} end,
  commands={on={NAME='on'},off={NAME='off'}}}
caps.refresh={ID='refresh',commands={refresh={NAME='refresh'}}}
caps.momentary={ID='momentary',commands={push={NAME='push'}}}
package.loaded.log.warn=function() end
local debug_messages={}
package.loaded.log.debug=function(message) debug_messages[#debug_messages+1]=message end
package.loaded['st.mdns']={discover=function() return {found={}} end}
package.loaded['computerhost.telemetry']={status=function() return true end,metrics=function() end}
package.loaded['computerhost.power']={wake=function() error('unexpected wake') end,
  action=function() error('unexpected power action') end}
local template
package.loaded['st.driver']=function(_,t) template=t; return {run=function() end} end
local a,b='192.0.2.10','192.0.2.20'
local read_info,read_health=0,0
local responses={[a]=info('0.5.0-beta.2'),[b]=info('0.5.0-beta.3')}
local healths={[a]=id,[b]=id}
local on_info,on_health
package.loaded['computerhost.api']={
  fetch_health=function(host,port)
    read_health=read_health+1
    if on_health then on_health(host,port) end
    if not healths[host] then return nil,'HTTP transport failed: connection refused' end
    return {id=healths[host],platform='linux',status='running'}
  end,
  fetch_info=function(host,port)
    read_info=read_info+1
    if on_info then on_info(host,port) end
    return responses[host],'fixture unavailable'
  end,
  fetch_metrics=function() return {id=id} end}
local D=require 'computerhost.discovery'
require 'init'
local devices={}
local driver={get_devices=function() return devices end}
D.candidates=function() return {{host=a,port=8765},{host=b,port=9876}} end
local DEADLINE='Computer Host firmware deadline'
local HEALTH='Computer Host health'
local REC='computerhost_firmware_recovery_v1'
local END='computerhost_firmware_endpoint_v1'
local function new(saved,prefs,support)
  local d=device('linux',saved)
  d.fields[C.FIELD_HOST]=d.fields[C.FIELD_HOST] or a
  d.fields[C.FIELD_PORT]=d.fields[C.FIELD_PORT] or 8765
  d.preferences=prefs or {pollInterval=300}
  d.supported=support~=false
  d.timers={}
  d.cancelled={}
  d.thread={}
  function d.thread:call_with_delay(delay,fn,name)
    local t={delay=delay,fn=fn,name=name}
    d.timers[name]=t
    return t
  end
  function d.thread:cancel_timer(t)
    d.cancelled[t]=true
    if d.timers[t.name]==t then d.timers[t.name]=nil end
  end
  function d:supports_capability_by_id(capability,component)
    return component=='main' and (capability==C.NAMESPACE..'.computerHostStatus'
      or (capability=='firmwareUpdate' and self.supported))
  end
  function d:online() end
  function d:try_update_metadata() error('unexpected profile migration') end
  devices={d}
  template.lifecycle_handlers.init(driver,d)
  return d
end
local function health(d,n)
  for _=1,n or 1 do d.timers[HEALTH].fn() end
end
local function request(d)
  template.capability_handlers.firmwareUpdate.updateFirmware(driver,d,{})
end
local function check(d)
  template.capability_handlers.firmwareUpdate.checkForFirmwareUpdate(driver,d,{})
end
local function changed(d)
  template.lifecycle_handlers.infoChanged(driver,d)
end
local function restart(d,prefs)
  return new(d.persisted,prefs or d.preferences,d.supported)
end
"""


class FirmwareIntegrationTests(unittest.TestCase):
    def run_lua(self, body):
        harness.HardwarePolicyTests.run_lua(self, lifecycle.PRELUDE + INTEGRATION + body)

    def test_normal_cadence_and_supported_profile_gate(self):
        self.run_lua(r"""
          local d=new()
          assert(not d.status.currentVersion and read_info==0)
          health(d)
          assert(d.status.currentVersion=='0.5.0-beta.2' and not d.status.updateAvailable)
          assert(read_info==1 and d.timers[DEADLINE]==nil)
          assert(#d.persisted[END]==64 and not d.persisted[END]:find(a,1,true))
          health(d,18); assert(read_info==1)
          health(d); assert(read_info==2)
          check(d); assert(read_info==3)
          template.capability_handlers.refresh.refresh(driver,d,{})
          assert(read_info==3)
          partial()
          local plain=new(nil,nil,false)
          local before=read_info
          health(plain,40)
          assert(read_info==before+3)
          check(plain); request(plain)
          assert(read_info==before+3 and plain.persisted[OBS]==nil)
          assert(plain.persisted[END]==nil and plain.timers[DEADLINE]==nil)
          assert(plain.status.currentVersion==nil)
          assert(#errors==0)
        """)

    def test_deadline_duplicate_request_completion_and_stale_callback(self):
        self.run_lua(r"""
          partial()
          local d=new()
          health(d)
          assert(d.status.updateAvailable)
          request(d)
          local first=d.timers[DEADLINE]
          assert(first.delay==F.REQUEST_TIMEOUT and d.status.state=='updateInProgress')
          local record=d.persisted[REQ]
          now=now+5
          request(d)
          assert(d.timers[DEADLINE]==first and d.persisted[REQ]==record)
          local before=read_info
          now=now+300; health(d)
          assert(read_info==before+1 and d.status.state=='updateInProgress')
          responses[a]=info('0.5.0-beta.3')
          now=100000+F.REQUEST_TIMEOUT
          first.fn()
          assert(read_info==before+2 and d.status.currentVersion=='0.5.0-beta.3')
          assert(not d.status.updateAvailable and d.status.state=='normalOperation')
          assert(d.persisted[REQ]==nil and d.fields.computerhost_firmware_deadline_timer==nil)
          -- The callback may survive cancellation; it must not read or
          -- expire a replacement request.
          responses[a]=info('0.5.0-beta.2')
          check(d); request(d)
          local second=d.timers[DEADLINE]
          assert(second~=first and d.status.state=='updateInProgress')
          before=read_info
          first.fn()
          assert(read_info==before and d.timers[DEADLINE]==second)
          template.lifecycle_handlers.removed(driver,d)
          second.fn()
          assert(read_info==before and d.cancelled[second])
          assert(#errors==0)
        """)

    def test_restart_original_deadline_offline_and_overdue(self):
        self.run_lua(r"""
          partial()
          local d=new()
          health(d); request(d)
          local record=d.persisted[REQ]
          now=100500
          d=restart(d)
          assert(d.persisted[REQ]==record)
          local t=d.timers[DEADLINE]
          assert(t.delay==F.REQUEST_TIMEOUT-500)
          healths[a]=nil
          now=100000+F.REQUEST_TIMEOUT
          local before=read_info
          t.fn()
          assert(read_info==before and d.status.currentVersion=='0.5.0-beta.2')
          assert(d.status.updateAvailable and d.status.state=='normalOperation')
          assert(d.persisted[REQ]==nil)
          -- A later actual installation is observed, not inferred from expiry.
          healths[a]=id; responses[a]=info('0.5.0-beta.3')
          check(d); assert(not d.status.updateAvailable)
          responses[a]=info('0.5.0-beta.2')
          check(d); request(d)
          now=now+F.REQUEST_TIMEOUT+1
          responses[a]=info('0.5.0-beta.3')
          d=restart(d)
          t=d.timers[DEADLINE]
          assert(t.delay==0 and d.persisted[REQ])
          before=read_info
          t.fn()
          assert(read_info==before+1 and not d.status.updateAvailable)
          assert(d.status.currentVersion=='0.5.0-beta.3' and d.persisted[REQ]==nil)
          assert(#errors==0)
        """)

    def test_busy_expiry_and_failed_info_never_extend_request(self):
        self.run_lua(r"""
          partial()
          local d=new()
          health(d); request(d)
          now=100000+F.REQUEST_TIMEOUT
          local t=d.timers[DEADLINE]
          d.fields[C.FIELD_IN_PROGRESS]=true
          local before=read_info
          t.fn()
          assert(read_info==before and d.persisted[REQ]==nil)
          assert(d.status.updateAvailable and d.status.state=='normalOperation')
          assert(d.fields.computerhost_firmware_deadline_timer==nil)
          d.fields[C.FIELD_IN_PROGRESS]=false
          request(d)
          responses[a]=nil
          now=now+F.REQUEST_TIMEOUT
          before=read_info
          d.timers[DEADLINE].fn()
          assert(read_info==before+1 and d.persisted[REQ]==nil)
          assert(d.status.currentVersion=='0.5.0-beta.2' and d.status.updateAvailable)
          assert(d.status.state=='normalOperation')
          assert(#errors==0)
        """)

    def test_failed_deadline_preserves_next_ordinary_rediscovery(self):
        self.run_lua(r"""
          partial()
          local d=new(nil,{pollInterval=300,debugLogging=true})
          health(d); request(d)
          local boundary=C.REDISCOVERY_EVERY_FAILURES
          d.fields[C.FIELD_FAILURES]=boundary-1
          d.fields[C.FIELD_HOST_FAILURES]=boundary-1
          healths[a]=nil
          local scans=0
          D.rediscover=function(_,device,opts)
            assert(device==d and opts.known_failed)
            scans=scans+1
            return false,'fixture no matching endpoint'
          end
          now=now+F.REQUEST_TIMEOUT
          local before=read_health
          d.timers[DEADLINE].fn()
          assert(read_health==before+1 and scans==0)
          assert(d.fields[C.FIELD_FAILURES]==boundary-1)
          assert(d.fields[C.FIELD_HOST_FAILURES]==boundary-1)
          assert(d.fields[C.FIELD_LAST_OK]==false)
          assert(d.persisted[REQ]==nil and d.status.state=='normalOperation')
          assert(d.status.updateAvailable and d.status.currentVersion=='0.5.0-beta.2')
          health(d)
          assert(read_health==before+2 and scans==1)
          assert(d.fields[C.FIELD_FAILURES]==boundary)
          assert(#errors==0)
        """)

    def test_deadline_identity_conflict_still_invalidates_and_busy_tap_is_logged(self):
        self.run_lua(r"""
          partial()
          local d=new(nil,{pollInterval=300,debugLogging=true})
          health(d); request(d)
          local first=d.timers[DEADLINE]
          now=now+F.REQUEST_TIMEOUT
          d.fields[C.FIELD_IN_PROGRESS]=true
          local before=read_health
          request(d)
          assert(read_health==before and d.persisted[REQ]==nil)
          assert(d.status.state=='normalOperation' and d.cancelled[first])
          local found=false
          for _,message in ipairs(debug_messages) do
            if message:find('poll busy at expired request deadline',1,true) then found=true end
          end
          assert(found)
          d.fields[C.FIELD_IN_PROGRESS]=false
          request(d)
          healths[a]=other
          now=now+F.REQUEST_TIMEOUT
          local failures=d.fields[C.FIELD_FAILURES]
          d.timers[DEADLINE].fn()
          assert(d.fields[C.FIELD_IDENTITY_CONFLICT] and d.persisted[REC])
          assert(d.fields[C.FIELD_LAST_OK]==false and d.fields[C.FIELD_FAILURES]==failures)
          assert(d.status.currentVersion=='0.5.0-beta.2' and not d.status.updateAvailable)
          assert(d.persisted[REQ]==nil and d.status.state=='normalOperation')
          assert(#errors==0)
        """)

    def test_relocation_and_conflict_recovery_before_ordinary_cadence(self):
        self.run_lua(r"""
          partial()
          local d=new()
          health(d,5); request(d)
          local first=d.timers[DEADLINE]
          local setter=d.set_field
          function d:set_field(k,v,opts)
            if k==C.FIELD_HOST and v==b and self.fields[C.FIELD_HOST]~=b then
              assert(self.persisted[OBS]==id..':linux:0.5.0-beta.2:ineligible_hardware')
              assert(self.persisted[REQ]==nil)
            end
            return setter(self,k,v,opts)
          end
          healths[a]=nil
          assert(D.process_candidate(driver,{host=b,port=9876})==d)
          assert(d.fields[C.FIELD_ENDPOINT_UNCONFIRMED] and d.persisted[REC])
          assert(d.cancelled[first])
          local before=read_info
          first.fn(); assert(read_info==before)
          -- The discovery info alone was not a new firmware observation.
          assert(d.persisted[OBS]==id..':linux:0.5.0-beta.2:ineligible_hardware')
          health(d)
          assert(read_info==before+1 and d.status.currentVersion=='0.5.0-beta.3')
          assert(not d.status.updateAvailable and not d.fields[C.FIELD_ENDPOINT_UNCONFIRMED])
          -- Identity conflict off cadence retracts, then first matching
          -- health forces metadata instead of waiting for poll 20.
          healths[b]=other; health(d)
          assert(d.fields[C.FIELD_IDENTITY_CONFLICT])
          assert(not d.status.updateAvailable and d.persisted[REC])
          healths[b]=id; responses[b]=info('0.5.0-beta.2')
          before=read_info; health(d)
          assert(read_info==before+1 and d.status.updateAvailable)
          assert(not d.fields[C.FIELD_IDENTITY_CONFLICT] and not d.persisted[REC])
          health(d); assert(read_info==before+1)
          assert(#errors==0)
        """)

    def test_discovery_cannot_relocate_during_publication(self):
        self.run_lua(r"""
          partial()
          local d=new()
          local emit=d.emit_event
          local tried=false
          function d:emit_event(event)
            if event.attribute=='updateAvailable' and event.value==true then
              tried=true
              healths[a]=nil
              assert(D.process_candidate(driver,{host=b,port=9876})==self)
              assert(self.fields[C.FIELD_HOST]==a)
            end
            return emit(self,event)
          end
          health(d)
          assert(tried and d.status.updateAvailable and d.fields[C.FIELD_HOST]==a)
          assert(not F.busy(d) and not d.fields[C.FIELD_IN_PROGRESS])
          assert(D.process_candidate(driver,{host=b,port=9876})==d)
          assert(d.fields[C.FIELD_HOST]==b and d.fields[C.FIELD_ENDPOINT_UNCONFIRMED])
          assert(d.persisted[OBS]==id..':linux:0.5.0-beta.2:ineligible_hardware')
          assert(#errors==0)
        """)

    def test_override_change_during_read_and_across_restart(self):
        self.run_lua(r"""
          partial()
          local d=new()
          health(d); request(d)
          local old=d.timers[DEADLINE]
          on_info=function()
            d.preferences.hostOverride=b..':9876'
            changed(d)
          end
          check(d)
          on_info=nil
          assert(d.persisted[OBS]==id..':linux:0.5.0-beta.2:ineligible_hardware')
          assert(d.persisted[REQ]==nil and d.cancelled[old])
          assert(not d.status.updateAvailable and d.persisted[REC])
          health(d)
          assert(d.status.currentVersion=='0.5.0-beta.3' and not d.status.updateAvailable)
          assert(d.fields[C.FIELD_HOST]==a and d.fields[C.FIELD_PORT]==8765)
          responses[b]=info('0.5.0-beta.2')
          check(d); request(d)
          assert(d.status.updateAvailable)
          -- A preference changed while the driver was down cannot inherit
          -- the old endpoint's positive offer or pending request.
          d=restart(d,{pollInterval=300})
          assert(not d.status.updateAvailable and d.persisted[REQ]==nil)
          assert(d.persisted[REC])
          assert(d.status.currentVersion=='0.5.0-beta.2')
          health(d); assert(d.status.updateAvailable and not d.persisted[REC])
          assert(#errors==0)
        """)

    def test_recovery_failure_is_one_shot_and_wrong_info_never_completes(self):
        self.run_lua(r"""
          partial()
          local d=new()
          health(d,5); request(d)
          local wrong=info('0.5.0-beta.3'); wrong.id=other
          responses[a]=wrong
          health(d)
          assert(d.status.currentVersion=='0.5.0-beta.2' and not d.status.updateAvailable)
          assert(d.persisted[REQ]==nil and d.persisted[REC])
          local before=read_info
          health(d)
          assert(read_info==before+1 and not d.persisted[REC])
          health(d,2); assert(read_info==before+1)
          responses[a]=info('0.5.0-beta.3')
          check(d)
          assert(d.status.currentVersion=='0.5.0-beta.3')
          assert(not d.fields[C.FIELD_IDENTITY_CONFLICT])
          assert(#errors==0)
        """)


if __name__ == '__main__':
    unittest.main()
