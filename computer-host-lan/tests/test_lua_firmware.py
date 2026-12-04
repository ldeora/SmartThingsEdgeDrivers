"""Real Lua VM with a mocked firmwareUpdate SDK and device store."""
import ctypes
from lua_runtime import load_lua
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1] / 'edge-driver' / 'src'


class FirmwareTests(unittest.TestCase):
    def test_version_reporting_and_manual_update_lifecycle(self):
        lib = load_lua(self)
        lib.luaL_newstate.restype = ctypes.c_void_p
        lib.luaL_openlibs.argtypes = [ctypes.c_void_p]
        lib.luaL_loadstring.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
        lib.luaL_loadstring.restype = ctypes.c_int
        lib.lua_pcallk.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int,
                                   ctypes.c_int, ctypes.c_ssize_t, ctypes.c_void_p]
        lib.lua_pcallk.restype = ctypes.c_int
        lib.lua_tolstring.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p]
        lib.lua_tolstring.restype = ctypes.c_char_p
        lib.lua_close.argtypes = [ctypes.c_void_p]
        script = r'''
            package.path = %s..'/?.lua;'..package.path
            local errors={}
            package.loaded.log={info=function() end, error=function(e) errors[#errors+1]=e end}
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
            local targets=require 'computerhost.agent_update_targets'
            local F=require 'computerhost.firmware'
            local now=100000
            os.time=function() return now end
            local function device()
              local d={fields={},persisted={},events={},status={},supported=true}
              function d:supports_capability_by_id(id,component)
                return self.supported and id=='firmwareUpdate' and component=='main'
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
                if self.fail then error('injected emission error') end
                self.events[#self.events+1]=event
                self.status[event.attribute]=event.value
              end
              return d
            end
            assert(F.available())
            assert(F.compare('0.4.9-rc.5','0.4.10')==-1)
            assert(F.compare('0.4.0-dev.1','0.4.0-beta.1')==-1)
            assert(F.compare('0.2.0-alpha.1','0.2.0-beta.1')==-1)
            assert(F.compare('0.4.0','0.4.1-dev.1')==nil)
            assert(F.compare('0.2.0','0.2.1-alpha.1')==nil)
            assert(F.compare('0.2.9','0.2.10')==-1)
            assert(F.compare('1.0.0-rc.2','1.0.0-rc.10')==-1)
            assert(F.compare('1.0.0-beta.9','1.0.0-rc.1')==-1)
            assert(F.compare('1.0.0-rc.1','1.0.0')==-1)
            assert(F.compare('1.0.0','1.0.0')==0)
            assert(F.compare('2.0.0','1.99.99')==1)
            assert(F.compare('99999999999999999.0.0','99999999999999998.0.0')==1)
            for _,v in ipairs({'','0.4','0.04.1','0.4.1-rc.01','v1.0.0',
                               '0.4.1-dev.01','0.2.0-alpha.01','1.0.0+build',string.rep('9',65)}) do
              assert(F.compare(v,'1.0.0')==nil,v)
            end
            assert(F.compare({},'1.0.0')==nil)
            -- Pin fake targets independently of the current release manifest.
            targets.linux='0.4.10-rc.6'
            targets.windows='0.2.10-rc.5'
            local d=device()
            F.publish(d,true)
            assert(#d.events==0) -- do not invent an installed version
            F.observe(d,{platform='linux',agent_version='0.4.9-rc.5'})
            assert(F.publish(d,true))
            assert(d.status.currentVersion=='0.4.9-rc.5')
            assert(d.status.availableVersion=='0.4.10-rc.6')
            assert(d.status.updateAvailable==true)
            assert(d.status.state=='normalOperation')
            assert(d.status.supportedCommands[2]=='updateFirmware')
            assert(d.status.supportsProgressReports==false)
            local before=#d.events
            F.publish(d)
            assert(#d.events==before)
            F.request(nil,d,{})
            assert(d.status.state=='updateInProgress')
            assert(d.status.updateAvailable==true)
            local requested=d.persisted.computerhost_agent_update_request
            assert(type(requested)=='string')
            -- Failed/unavailable metadata and repeat polling never claim completion.
            F.observe(d,{platform='linux',agent_version='bogus'})
            F.publish(d)
            assert(d.status.currentVersion=='0.4.9-rc.5')
            assert(d.status.state=='updateInProgress')
            now=now+5
            F.request(nil,d,{})
            assert(d.persisted.computerhost_agent_update_request==requested)
            -- Simulate driver restart with persistent fields only.
            local restarted=device()
            for k,v in pairs(d.persisted) do restarted.fields[k]=v; restarted.persisted[k]=v end
            F.publish(restarted,true)
            assert(restarted.status.state=='updateInProgress')
            -- Real observed manual update, no restart required.
            F.observe(restarted,{platform='linux',agent_version='0.4.10-rc.6'})
            F.publish(restarted)
            assert(restarted.status.currentVersion=='0.4.10-rc.6')
            assert(restarted.status.updateAvailable==false)
            assert(restarted.status.state=='normalOperation')
            assert(restarted.persisted.computerhost_agent_update_request==nil)
            assert(restarted.events[#restarted.events].attribute=='state')
            -- A user who abandons the workflow can still retry after expiry.
            now=now+F.REQUEST_TIMEOUT
            F.publish(d)
            assert(d.status.state=='normalOperation')
            assert(d.status.updateAvailable==true)
            F.request(nil,d,{})
            assert(d.status.state=='updateInProgress')
            -- A different advertised target cannot inherit an old request.
            targets.linux='0.4.11-rc.7'
            F.publish(d)
            assert(d.status.state=='normalOperation' and d.status.updateAvailable==true)
            -- Never offer downgrade or stable-to-prerelease.
            F.observe(d,{platform='linux',agent_version='0.5.0-beta.1'})
            F.publish(d)
            assert(d.status.updateAvailable==false)
            F.observe(d,{platform='linux',agent_version='0.4.9'})
            F.publish(d)
            assert(d.status.updateAvailable==false)
            targets.linux='0.4.11'
            F.publish(d)
            assert(d.status.updateAvailable==true)
            -- Historical agent releases get notifications too.
            local legacy=device()
            F.observe(legacy,{platform='linux',agent_version='0.4.0-dev.1'})
            F.publish(legacy,true)
            assert(legacy.status.currentVersion=='0.4.0-dev.1')
            assert(legacy.status.updateAvailable==true)
            F.observe(legacy,{platform='windows',agent_version='0.2.0-alpha.1'})
            F.publish(legacy)
            assert(legacy.status.currentVersion=='0.2.0-alpha.1')
            assert(legacy.status.availableVersion==targets.windows)
            assert(legacy.status.updateAvailable==true)
            -- Independent Windows target and device state.
            local w=device()
            F.observe(w,{platform='windows',agent_version='0.2.9-rc.4'})
            F.publish(w,true)
            assert(w.status.availableVersion=='0.2.10-rc.5')
            assert(w.status.updateAvailable==true)
            assert(w.status.state=='normalOperation')
            w.fail=true
            assert(not F.publish(w,true))
            assert(#errors==1)
            w.fail=false
            w.supported=false
            assert(not F.publish(w,true))
            local handlers={}
            local checked=false
            F.register_handlers(handlers,function() checked=true end)
            handlers.firmwareUpdate.checkForFirmwareUpdate()
            assert(checked)
            assert(handlers.firmwareUpdate.updateFirmware==F.request)
            -- Drive the actual init.lua integration through the existing
            -- profile, health and identity-checked metadata refresh boundary.
            local capabilities=package.loaded['st.capabilities']
            capabilities.switch={ID='switch',switch=function(v) return {attribute='switch',value=v} end,
              commands={on={NAME='on'},off={NAME='off'}}}
            capabilities.refresh={ID='refresh',commands={refresh={NAME='refresh'}}}
            capabilities.momentary={ID='momentary',commands={push={NAME='push'}}}
            local logs=package.loaded.log
            logs.warn=function() end
            logs.debug=function() end
            local template
            package.loaded['st.driver']=function(_,t) template=t; return {run=function() end} end
            local id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
            local info_version='0.4.10-rc.6'
            local metadata_ok=true
            local health_ok=true
            local reads=0
            package.loaded['computerhost.api']={
              fetch_health=function()
                if not health_ok then return nil,'HTTP transport failed: connection refused' end
                return {id=id,status='running',uptime_seconds=42}
              end,
              fetch_metrics=function() return {id=id} end}
            package.loaded['computerhost.discovery']={
              handle_discovery=function() end,apply_pending=function() end,
              save_fields=function() end,
              refresh_fields=function()
                reads=reads+1
                if not metadata_ok then return nil,'installation ID mismatch in /v2/info' end
                return {platform='linux',agent_version=info_version}
              end}
            package.loaded['computerhost.telemetry']={status=function() return true end,metrics=function() end}
            package.loaded['computerhost.power']={}
            require 'init'
            local live=device()
            live.supported=false
            function live:supports_capability_by_id(capability,component)
              return component=='main' and (capability=='oceancircle09600.computerHostStatus'
                or (capability=='firmwareUpdate' and self.supported))
            end
            local migration,migrations=nil,0
            function live:try_update_metadata(data)
              migration=data.profile; migrations=migrations+1; return true
            end
            function live:online() end
            local timers={}
            live.thread={}
            function live.thread:call_with_delay(_,fn,name) timers[name]=fn; return fn end
            function live.thread:cancel_timer() end
            live.device_network_id='computer-host:'..id
            live.label='test'
            live.preferences={pollInterval=300}
            live.fields.computerhost_host='127.0.0.1'
            live.fields.computerhost_mac='00:11:22:33:44:55'
            live.fields.computerhost_platform='linux'
            template.lifecycle_handlers.init({},live)
            assert(migration=='computer-host-linux' and migrations==1)
            assert(live.status.currentVersion==nil)
            -- Repeated metadata/preference notifications cannot loop.
            for i=1,5 do template.lifecycle_handlers.infoChanged({},live) end
            assert(migrations==1)
            -- A restart loses the transient guard, but not the attempt.
            live.fields.computerhost_advanced_profile_update_sent=nil
            local attempt='computerhost_profile_migration_attempt_computer-host-linux'
            assert(live.persisted[attempt]~=nil)
            template.lifecycle_handlers.init({},live)
            assert(migrations==1)
            -- A genuinely new driver version is allowed one fresh attempt.
            local C=require 'computerhost.constants'
            local original_version=C.DRIVER_VERSION
            C.DRIVER_VERSION='test-next-version'
            template.lifecycle_handlers.infoChanged({},live)
            assert(migrations==2)
            template.lifecycle_handlers.infoChanged({},live)
            assert(migrations==2)
            C.DRIVER_VERSION=original_version
            live.supported=true
            template.lifecycle_handlers.infoChanged({},live)
            assert(live.status.currentVersion==nil)
            timers['Computer Host health']()
            assert(reads==1 and live.status.currentVersion==info_version)
            assert(live.status.updateAvailable==true)
            assert(live.status.state=='normalOperation')
            local registered=template.capability_handlers.firmwareUpdate
            -- Do not couple ordinary refresh/recovery metadata to firmware SDK.
            template.capability_handlers.refresh.refresh({},live,{})
            assert(reads==1)
            health_ok=false
            timers['Computer Host health']()
            health_ok=true
            timers['Computer Host health']()
            assert(reads==1)
            registered.checkForFirmwareUpdate({},live,{})
            assert(reads==2)
            registered.updateFirmware({},live,{})
            assert(reads==2 and live.status.state=='updateInProgress')
            -- An unverified response never completes the manual update.
            info_version=targets.linux
            metadata_ok=false
            now=now+300
            timers['Computer Host health']()
            assert(reads==3 and live.status.state=='updateInProgress')
            assert(live.status.currentVersion=='0.4.10-rc.6')
            metadata_ok=true
            now=now+300
            -- At the maximum polling interval the next scheduled health poll
            -- must detect installation, without refresh/restart or a failure.
            timers['Computer Host health']()
            assert(reads==4 and live.status.state=='normalOperation')
            assert(live.status.currentVersion==targets.linux)
            assert(live.status.updateAvailable==false)
            -- Expiry with an offline computer must not assert success.
            info_version='0.4.10-rc.6'
            registered.checkForFirmwareUpdate({},live,{})
            registered.updateFirmware({},live,{})
            assert(reads==5 and live.status.state=='updateInProgress')
            health_ok=false
            now=now+F.REQUEST_TIMEOUT
            timers['Computer Host health']()
            assert(reads==5 and live.status.state=='normalOperation')
            assert(live.status.updateAvailable==true)
            assert(live.status.currentVersion==info_version)
            -- At the expiry boundary, read metadata before expiring a request.
            health_ok=true
            registered.updateFirmware({},live,{})
            info_version=targets.linux
            now=now+F.REQUEST_TIMEOUT
            timers['Computer Host health']()
            assert(reads==6 and live.status.state=='normalOperation')
            assert(live.status.updateAvailable==false)
            -- No extra metadata reads on later ordinary polls.
            timers['Computer Host health']()
            assert(reads==6)
            assert(#errors==1) -- only the earlier deliberately injected emission error
            -- Missing SDK capability must not disrupt existing driver.
            package.loaded['st.capabilities']={}
            package.loaded['computerhost.firmware']=nil
            local missing=require 'computerhost.firmware'
            assert(not missing.available())
            assert(not missing.publish(w,true))
            local empty={}
            missing.register_handlers(empty,function() error('unexpected') end)
            assert(next(empty)==nil)
            assert(not missing.needs_metadata(live,'firmware check'))
            -- Re-load the actual driver without firmware SDK and compare the
            -- same ordinary refresh/recovery metadata cadence.
            capabilities.firmwareUpdate=nil
            package.loaded['st.capabilities']=capabilities
            package.loaded['init']=nil
            require 'init'
            assert(template.capability_handlers.firmwareUpdate==nil)
            template.lifecycle_handlers.infoChanged({},live)
            timers['Computer Host health']()
            assert(reads==7)
            template.capability_handlers.refresh.refresh({},live,{})
            assert(reads==7)
            health_ok=false
            timers['Computer Host health']()
            health_ok=true
            timers['Computer Host health']()
            assert(reads==7)
        ''' % repr(str(ROOT))
        vm = lib.luaL_newstate()
        try:
            lib.luaL_openlibs(vm)
            status = lib.luaL_loadstring(vm, script.encode())
            if status == 0:
                status = lib.lua_pcallk(vm, 0, 0, 0, 0, None)
            error = lib.lua_tolstring(vm, -1, None).decode(errors='replace') if status else ''
            self.assertEqual(status, 0, error)
        finally:
            lib.lua_close(vm)


if __name__ == '__main__':
    unittest.main()
