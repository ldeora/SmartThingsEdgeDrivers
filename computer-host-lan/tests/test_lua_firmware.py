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
            assert(F.compare('0.4.9-rc.5','0.4.10-rc.6')==-1)
            assert(F.compare('0.2.9','0.2.10')==-1)
            assert(F.compare('1.0.0-rc.2','1.0.0-rc.10')==-1)
            assert(F.compare('1.0.0-beta.9','1.0.0-rc.1')==-1)
            assert(F.compare('1.0.0-rc.1','1.0.0')==-1)
            assert(F.compare('1.0.0','1.0.0')==0)
            assert(F.compare('2.0.0','1.99.99')==1)
            assert(F.compare('99999999999999999.0.0','99999999999999998.0.0')==1)
            for _,v in ipairs({'','0.4','0.04.1','0.4.1-rc.01','v1.0.0',
                               '0.4.1-dev.1','1.0.0+build',string.rep('9',65)}) do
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
            -- Missing SDK capability must not disrupt existing driver.
            package.loaded['st.capabilities']={}
            package.loaded['computerhost.firmware']=nil
            local missing=require 'computerhost.firmware'
            assert(not missing.available())
            assert(not missing.publish(w,true))
            local empty={}
            missing.register_handlers(empty,function() error('unexpected') end)
            assert(next(empty)==nil)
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
