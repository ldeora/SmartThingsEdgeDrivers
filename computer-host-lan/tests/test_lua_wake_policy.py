"""Run real Edge discovery, policy, power, UDP and handlers with fake I/O."""
import json
import unittest
import test_lua_hardware_policy as harness


class WakePolicyTests(unittest.TestCase):
    def test_persistent_denial_and_legacy_compatibility(self):
        harness.HardwarePolicyTests.run_lua(self, r"""
          local id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
          local other='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
          local a,b='192.0.2.10','192.0.2.20'
          local mac='02:11:22:33:44:55'
          local newer='02:aa:bb:cc:dd:ee'
          local info,health,on_info,on_option,on_send
          local reads,packets,controls=0,0,0
          local transmissions={}
          local statuses,events,errors,logs={},{},{},{}
          package.loaded['log']={
            info=function(s) logs[#logs+1]=s end, warn=function(s) logs[#logs+1]=s end,
            error=function(s) errors[#errors+1]=s end, debug=function() end}
          package.loaded['st.mdns']={discover=function() return {found={}} end}
          package.loaded['computerhost.api']={
            fetch_info=function()
              reads=reads+1
              if on_info then on_info() end
              return info,'fixture unavailable'
            end,
            fetch_health=function() return health,'fixture unavailable' end,
            fetch_metrics=function() return {id=id} end,
            control=function(host,port,wanted,key,action)
              assert(wanted==id and #key==64)
              controls=controls+1
              return true
            end}
          package.loaded['cosock']={socket={udp=function()
            return {settimeout=function() end,
              setoption=function()
                if on_option then on_option() end
                return true
              end,
              sendto=function(_,payload,host,port)
                assert(#payload==102 and port==9)
                packets=packets+1
                transmissions[packets]={payload=payload,host=host,port=port}
                if on_send then on_send() end
                return #payload
              end,close=function() end}
          end}}
          local template
          package.loaded['st.driver']=function(_,t) template=t; return {run=function() end} end
          package.loaded['st.capabilities']={
            switch={ID='switch',commands={on={NAME='on'},off={NAME='off'}},switch=function(v) return v end},
            refresh={ID='refresh',commands={refresh={NAME='refresh'}}},
            momentary={ID='momentary',commands={push={NAME='push'}}}}
          package.loaded['computerhost.telemetry']={
            status=function(_,v) statuses[#statuses+1]=v; return true end,
            metrics=function() end}
          local C=require 'computerhost.constants'
          local D=require 'computerhost.discovery'
          local Policy=require 'computerhost.wake_policy'
          local Power=require 'computerhost.power'
          require 'init'
          local driver={get_devices=function() return {} end}
          local function new_device(saved,prefs)
            local fields,persisted,history={},{},{}
            for k,v in pairs(saved or {}) do fields[k]=v; persisted[k]=v end
            local dev={device_network_id=C.DNI_PREFIX..id,label='fixture',
              preferences=prefs or {},thread={call_with_delay=function(_,_,fn) return fn end,
                cancel_timer=function() end}}
            function dev:get_field(k) if fields[k]==nil then return end; return fields[k] end
            function dev:set_field(k,v,opts)
              fields[k]=v
              if opts and opts.persist then
                persisted[k]=v
                history[#history+1]={key=k,value=v}
              end
            end
            function dev:online() end
            function dev:emit_event(v) events[#events+1]=v end
            function dev:supports_capability_by_id() return true end
            return dev,fields,persisted,history
          end
          local function marked(wol,suspend,mac_value,actions)
            return {id=id,platform='linux',features={'health','metrics','hardware-capabilities-v1','wol-metadata'},
              hardware={wake_on_lan=wol,suspend=suspend,architecture_state='supported',architecture='amd64'},
              wol_mac=mac_value,wol_broadcast='192.0.2.255',power_actions=actions or {}}
          end
          local function legacy(mac_value)
            return {id=id,platform='linux',features={'health','metrics','wol-metadata'},
              wol_mac=mac_value,wol_broadcast='192.0.2.255',power_actions={'shutdown','reboot','suspend'}}
          end
          local function save(dev,response)
            info=response
            assert(D.refresh_fields(dev,dev:get_field(C.FIELD_HOST),8765))
          end
          local function no_wake(dev,f)
            local before=packets
            local ok,reason=Power.wake(dev)
            assert(not ok and type(reason)=='string' and packets==before,'wake refusal')
            assert(not f[C.FIELD_POWER_BUSY] and f[C.FIELD_PENDING_ACTION]~='wake')
          end
          local initial={[C.FIELD_HOST]=a,[C.FIELD_PORT]=8765,[C.FIELD_UUID]=id,
            [C.FIELD_PLATFORM]='linux'}
          local old={}
          for k,v in pairs(initial) do old[k]=v end
          old[C.FIELD_MAC]=mac; old[C.FIELD_BROADCAST]='192.0.2.255'
          local dev,f,persisted,writes=new_device(old,{allowPowerCommands=true,controlKey=string.rep('a',64)})
          -- Historical cache works immediately after driver upgrade while off.
          info=nil
          assert(Power.wake(dev) and packets==3 and reads==0)
          local denial=marked('unsupported','unsupported',newer,{'shutdown','reboot'})
          denial.wol_broadcast='198.51.100.255'
          denial.hardware.architecture='invalid-target'
          local offset=#writes
          save(dev,denial)
          assert(persisted[C.FIELD_WOL_POLICY]=='denied')
          assert(f[C.FIELD_MAC]==mac and f[C.FIELD_BROADCAST]=='192.0.2.255')
          assert(f[C.FIELD_PENDING_ACTION]==nil)
          local seen=false
          for i=offset+1,#writes do
            local w=writes[i]
            if w.key==C.FIELD_WOL_POLICY then assert(w.value=='denied'); seen=true end
            assert(w.key~=C.FIELD_MAC and w.key~=C.FIELD_BROADCAST)
          end
          assert(seen)
          no_wake(dev,f)
          for _,response in ipairs({legacy(newer),marked('unknown','unknown',newer),
            marked('supported','supported',newer),
            {id=id,platform='linux',features={'hardware-capabilities-v1'},hardware={},wol_mac=newer}}) do
            save(dev,response)
            assert(f[C.FIELD_WOL_POLICY]=='denied' and f[C.FIELD_MAC]==mac)
            no_wake(dev,f)
          end
          -- Restart from persisted fields only, including legacy rollback.
          dev,f,persisted=new_device(persisted,{wolMacOverride=newer,wolBroadcastOverride='198.51.100.255',
            allowPowerCommands=true,controlKey=string.rep('a',64)})
          template.lifecycle_handlers.init(driver,dev)
          save(dev,legacy(newer))
          no_wake(dev,f)
          f[C.FIELD_LAST_SWITCH]='off'; f[C.FIELD_LAST_STATUS]='stopped'
          local count=#statuses
          local n=reads
          template.capability_handlers.switch.on(driver,dev)
          template.capability_handlers.momentary.push(driver,dev,{component='wake'})
          assert(packets==3 and reads==n and #statuses==count and events[#events]=='off')
          assert(f[C.FIELD_PENDING_ACTION]==nil and f[C.FIELD_LAST_SWITCH]=='off')
          -- Reachable Pi is also rejected locally, no speculative refresh.
          f[C.FIELD_LAST_OK]=true; f[C.FIELD_LAST_SWITCH]='on'
          template.capability_handlers.switch.on(driver,dev)
          template.capability_handlers.momentary.push(driver,dev,{component='wake'})
          assert(packets==3 and reads==n and #statuses==count and events[#events]=='on')
          -- Denial does not gate independent HTTP actions. Advisory
          -- suspend conflict must not become a second authorization list.
          save(dev,marked('unsupported','unsupported',newer,{'shutdown','reboot','suspend'}))
          assert(Power.action(dev,'suspend') and controls==1)
          f[C.FIELD_PENDING_ACTION]=nil
          template.capability_handlers.switch.off(driver,dev)
          assert(controls==2 and f[C.FIELD_PENDING_ACTION]=='shutdown' and statuses[#statuses]=='stopping')
          for _,bad in ipairs({{'shutdown',false},{[1]='shutdown',[3]='reboot'},'shutdown',false}) do
            local response=legacy(newer); response.power_actions=bad
            save(dev,response)
            assert(f[C.FIELD_POWER_ACTIONS]=='')
            assert(not Power.action(dev,'shutdown') and controls==2)
          end
          local missing=legacy(newer); missing.power_actions=nil
          save(dev,missing)
          assert(not Power.action(dev,'shutdown') and controls==2)
          local tokens=legacy(newer); tokens.power_actions={'reboot,shutdown','unknown','reboot'}
          save(dev,tokens)
          assert(f[C.FIELD_POWER_ACTIONS]=='reboot' and not Power.action(dev,'shutdown'))
          -- Fresh device: no target is copied from explicit denial.
          dev,f,persisted=new_device(initial,{wolMacOverride=mac})
          save(dev,denial)
          assert(f[C.FIELD_MAC]==nil and f[C.FIELD_BROADCAST]==nil and persisted[C.FIELD_WOL_POLICY]=='denied')
          no_wake(dev,f)
          -- A fresh marked unknown (classification not finished) may not
          -- promote a configured override without network evidence.
          dev,f,persisted=new_device({[C.FIELD_HOST]=a,[C.FIELD_PORT]=8765},{wolMacOverride=mac})
          local unknown=marked('unknown','unknown')
          unknown.features={'health','metrics','hardware-capabilities-v1'}
          unknown.wol_broadcast=nil
          save(dev,unknown)
          assert(f[C.FIELD_WOL_POLICY]=='unverified' and f[C.FIELD_MAC]==nil)
          no_wake(dev,f)
          save(dev,marked('unknown','unknown',mac))
          assert(f[C.FIELD_WOL_POLICY]=='compatible')
          assert(Power.wake(dev) and packets==6)
          -- Existing verified override-only legacy device is usable offline.
          dev,f=new_device(initial,{wolMacOverride=mac})
          info=nil; n=reads
          assert(Power.wake(dev) and packets==9 and reads==n)
          -- Unassociated override cannot cause speculative packets.
          dev,f=new_device({[C.FIELD_HOST]=a,[C.FIELD_PORT]=8765},{wolMacOverride=mac})
          info=nil; no_wake(dev,f)
          local malformed={id=id,platform='linux',features={'hardware-capabilities-v1'},
            hardware={wake_on_lan='unknown'},wol_mac=newer}
          save(dev,malformed)
          assert(f[C.FIELD_WOL_POLICY]=='unverified' and f[C.FIELD_MAC]==nil)
          no_wake(dev,f)
          -- Last verified compatible target survives malformed policy;
          -- it must not be overwritten by the untrusted new target.
          dev,f,persisted=new_device(old,{})
          save(dev,malformed)
          assert(f[C.FIELD_WOL_POLICY]=='compatible' and f[C.FIELD_MAC]==mac)
          assert(Power.wake(dev) and packets==12)
          -- A is off, B now answers A's old DHCP address. Exercise the
          -- actual poll, then restart using only persisted fields.
          save(dev,legacy(mac))
          assert(f[C.FIELD_POWER_ACTIONS]:find('shutdown',1,true))
          local wrong=legacy(newer); wrong.id=other; info=wrong
          health={id=other,platform='linux',status='running'}
          template.lifecycle_handlers.init(driver,dev)
          template.capability_handlers.refresh.refresh(driver,dev)
          assert(f[C.FIELD_IDENTITY_CONFLICT] and persisted[C.FIELD_IDENTITY_CONFLICT])
          assert(f[C.FIELD_MAC]==mac and f[C.FIELD_BROADCAST]=='192.0.2.255')
          local saved_conflict={}
          for k,v in pairs(persisted) do saved_conflict[k]=v end
          saved_conflict[C.FIELD_PENDING_ACTION]=nil
          saved_conflict[C.FIELD_PENDING_AT]=nil
          dev,f=new_device(saved_conflict,{allowPowerCommands=true,controlKey=string.rep('a',64)})
          assert(f[C.FIELD_IDENTITY_CONFLICT])
          local function offline_wake(device,fields)
            local before,requests=packets,reads
            assert(Power.wake(device) and packets==before+3 and reads==requests)
            local expected=require('computerhost.wol').packet(mac)
            for i=before+1,packets do
              assert(transmissions[i].payload==expected and transmissions[i].host=='192.0.2.255')
            end
            assert(fields[C.FIELD_PENDING_ACTION]=='wake')
            local ok,reason=Power.action(device,'shutdown')
            assert(not ok and controls==2)
            assert(reason:find('identity',1,true) or reason:find('not yet confirmed',1,true))
          end
          offline_wake(dev,f)
          assert(f[C.FIELD_IDENTITY_CONFLICT])
          -- Recovery is not allowed to contact B, even when no target
          -- has been learned; a verified configured override still works.
          f[C.FIELD_MAC]=nil; f[C.FIELD_PENDING_ACTION]=nil
          n=reads; no_wake(dev,f); assert(reads==n)
          dev.preferences.wolMacOverride=mac
          offline_wake(dev,f)
          dev.preferences.wolMacOverride=nil; f[C.FIELD_MAC]=mac
          wrong.id=id; wrong.platform='windows'; info=wrong
          assert(not D.refresh_fields(dev,a,8765) and f[C.FIELD_MAC]==mac)
          save(dev,legacy(mac))
          assert(not f[C.FIELD_IDENTITY_CONFLICT])
          -- New discovered endpoint is not yet confirmed. Cached UDP
          -- target is independent of the pending HTTP address.
          f[C.FIELD_HOST]=b; f[C.FIELD_ENDPOINT_UNCONFIRMED]=true
          offline_wake(dev,f)
          f[C.FIELD_MAC]=nil; f[C.FIELD_PENDING_ACTION]=nil
          n=reads; no_wake(dev,f); assert(reads==n)
          f[C.FIELD_MAC]=mac
          -- A corrupt stored UUID is not a mere network endpoint conflict.
          f[C.FIELD_UUID]=other
          no_wake(dev,f); assert(reads==n)
          f[C.FIELD_UUID]=id; f[C.FIELD_ENDPOINT_UNCONFIRMED]=nil
          -- Denial remains absolute even when the endpoint is conflicting.
          dev,f=new_device(saved_conflict,{wolMacOverride=mac})
          f[C.FIELD_WOL_POLICY]='denied'
          no_wake(dev,f)
          local after_offline=packets
          -- Metadata recovery can itself disclose denial. No new target
          -- or packet, even when a valid override becomes available.
          dev,f=new_device({[C.FIELD_HOST]=a,[C.FIELD_PORT]=8765},{})
          info=denial
          on_info=function() dev.preferences.wolMacOverride=mac end
          no_wake(dev,f)
          on_info=nil
          assert(f[C.FIELD_WOL_POLICY]=='denied' and f[C.FIELD_MAC]==nil)
          -- Endpoint changes while a recovery yields: stale response
          -- cannot promote a target or denial for the replacement endpoint.
          dev,f=new_device({[C.FIELD_HOST]=a,[C.FIELD_PORT]=8765},{})
          info=denial
          on_info=function() dev.preferences.hostOverride=b end
          no_wake(dev,f)
          on_info=nil
          assert(f[C.FIELD_WOL_POLICY]==nil and f[C.FIELD_MAC]==nil)
          -- Actual UDP module rechecks immediately before each packet.
          dev,f=new_device(old,{})
          on_option=function() save(dev,denial) end
          no_wake(dev,f)
          on_option=nil
          assert(f[C.FIELD_WOL_POLICY]=='denied' and packets==after_offline)
          -- A packet submitted before denial cannot be recalled, but
          -- the remaining two packets and optimistic acceptance are blocked.
          dev,f=new_device(old,{})
          on_send=function() save(dev,denial) end
          assert(not Power.wake(dev) and packets==after_offline+1)
          assert(f[C.FIELD_WOL_POLICY]=='denied' and f[C.FIELD_PENDING_ACTION]==nil)
          on_send=nil
        """)

    def test_shared_vectors_actual_discovery_consumer(self):
        cases = json.loads((harness.ROOT / "shared/hardware-capabilities-v1-fixtures.json").read_text())["cases"]
        harness.HardwarePolicyTests.run_lua(self, "local cases=" + harness.lua_value(cases) + r"""
          package.loaded['log']={info=function() end,warn=function() end,error=function() end}
          package.loaded['st.mdns']={}
          package.loaded['computerhost.api']={}
          local C=require 'computerhost.constants'
          local D=require 'computerhost.discovery'
          local Policy=require 'computerhost.wake_policy'
          for _,case in ipairs(cases) do
            local info=case.info
            local fields,persisted={},{}
            local dev={device_network_id=C.DNI_PREFIX..info.id,preferences={}}
            function dev:get_field(k) if fields[k]==nil then return end; return fields[k] end
            function dev:set_field(k,v,opts)
              fields[k]=v
              if opts and opts.persist then persisted[k]=v end
            end
            assert(D.save_fields(dev,'192.0.2.10',8765,info.id,info.hostname,info),case.name)
            local policy=P.parse(info)
            local denied=policy.policy_valid and policy.wake_on_lan=='unsupported'
            assert(Policy.denied(dev)==denied,case.name..' denial')
            if denied then
              assert(persisted[C.FIELD_WOL_POLICY]=='denied' and fields[C.FIELD_MAC]==nil
                and fields[C.FIELD_BROADCAST]==nil,case.name..' contradictory target')
            elseif policy.classification=='malformed-policy' then
              assert(fields[C.FIELD_WOL_POLICY]=='unverified' and fields[C.FIELD_MAC]==nil
                and fields[C.FIELD_BROADCAST]==nil,case.name..' malformed target')
            end
            local expected={}
            for _,action in ipairs(info.power_actions or {}) do
              if C.POWER_ACTIONS[action] then expected[#expected+1]=action end
            end
            assert(fields[C.FIELD_POWER_ACTIONS]==table.concat(expected,','),case.name..' action advertisement')
          end
        """)


if __name__ == "__main__":
    unittest.main()
