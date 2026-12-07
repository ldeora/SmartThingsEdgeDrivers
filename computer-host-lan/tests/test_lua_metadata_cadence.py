"""Run actual Edge health polling and discovery metadata saves with mocked I/O."""
import ctypes
from pathlib import Path
import unittest
from lua_runtime import load_lua

ROOT = Path(__file__).resolve().parents[1] / 'edge-driver' / 'src'


class MetadataCadenceTests(unittest.TestCase):
    def test_bounded_refresh_and_diagnostic_transitions(self):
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
        script = r"""
          package.path=%s .. '/?.lua;' .. %s .. '/?/init.lua;' .. package.path
          local id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
          local other='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
          local mac='02:11:22:33:44:55'
          local a,b='192.0.2.10','192.0.2.20'
          local warnings={}
          package.loaded['log']={info=function() end, debug=function() end,
            warn=function(s) warnings[#warnings+1]=s end,
            error=function(s) error(s) end}
          package.loaded['st.mdns']={discover=function() return {found={}} end}
          local template
          package.loaded['st.driver']=function(_,t) template=t; return {run=function() end} end
          package.loaded['st.capabilities']={
            switch={ID='switch',commands={on={NAME='on'},off={NAME='off'}},switch=function(v) return v end},
            refresh={ID='refresh',commands={refresh={NAME='refresh'}}},
            momentary={ID='momentary',commands={push={NAME='push'}}}}
          package.loaded['computerhost.telemetry']={status=function() return true end,metrics=function() end}
          package.loaded['computerhost.wol']={send=function() error('no power in cadence tests') end}
          local info,health_id,on_info
          local info_calls,health_calls=0,0
          local calls={}
          package.loaded['computerhost.api']={
            fetch_health=function(host,port)
              health_calls=health_calls+1
              return {id=health_id,status='running',boot_id='boot'}
            end,
            fetch_info=function(host,port)
              info_calls=info_calls+1
              calls[#calls+1]={host,port}
              if on_info then on_info() end
              return info,'fixture metadata unavailable'
            end,
            fetch_metrics=function() return {id=id} end}
          local C=require 'computerhost.constants'
          local D=require 'computerhost.discovery'
          require 'init'
          local driver={}
          local fields,dev,timers
          local function new_device(response,override,cached)
            info=response; health_id=id; on_info=nil
            info_calls,health_calls=0,0; warnings={}; calls={}; timers={}
            fields={[C.FIELD_HOST]=a,[C.FIELD_PORT]=8765,[C.FIELD_MAC]=cached}
            dev={device_network_id=C.DNI_PREFIX..id,label='fixture',
                 preferences={debugLogging=true,wolMacOverride=override}}
            dev.thread={call_with_delay=function(_,_,fn,name) timers[name]=fn; return fn end,
                        cancel_timer=function() end}
            function dev:get_field(k) if fields[k]==nil then return end; return fields[k] end
            function dev:set_field(k,v,opts) fields[k]=v end
            function dev:online() end
            function dev:emit_event() end
            function dev:supports_capability_by_id() return true end
            template.lifecycle_handlers.init(driver,dev)
          end
          local function poll(n)
            for i=1,n do timers['Computer Host health']() end
          end
          local function count_warning(fragment)
            local n=0
            for _,line in ipairs(warnings) do
              assert(not line:find('set WOL MAC override',1,true),'obsolete override hint')
              if line:find(fragment,1,true) then n=n+1 end
            end
            return n
          end
          local function marked(wol,mac_value)
            return {id=id,platform='linux',features={'health','metrics','hardware-capabilities-v1'},
              hardware={wake_on_lan=wol,suspend='unsupported'},wol_mac=mac_value,power_actions={}}
          end
          -- Every case uses real init.lua and real discovery.lua, not a
          -- duplicate of their cadence condition. Debug mode adds no reads.
          for _,case in ipairs({
            {name='fresh Pi',response=marked('unsupported'),warn=0},
            {name='Pi contradictory invalid MAC',response=marked('unsupported','bad'),warn=0},
            {name='Wi-Fi-only marked',response=marked('unknown'),warn=1},
            {name='legacy missing',response={id=id,platform='linux'},warn=1},
            {name='malformed unmarked features',response={id=id,platform='linux',features={'health',false}},warn=0},
            {name='malformed marked policy',response={id=id,features={'hardware-capabilities-v1'},hardware={wake_on_lan='unknown'}},warn=0},
            {name='valid cached target',response={id=id},cached=mac,warn=0},
            {name='valid override',response={id=id},override=mac,warn=0},
          }) do
            new_device(case.response,case.override,case.cached)
            poll(1); assert(info_calls==1,case.name..' poll 1')
            poll(18); assert(info_calls==1,case.name..' polls 2..19')
            poll(1); assert(info_calls==2,case.name..' poll 20')
            poll(19); assert(info_calls==2,case.name..' polls 21..39')
            poll(1); assert(info_calls==3 and health_calls==40,case.name..' poll 40')
            assert(count_warning('WOL network metadata unavailable')==case.warn,case.name)
            assert(count_warning('invalid WOL MAC')==0,case.name)
            assert(fields[C.FIELD_LAST_OK],case.name..' monitoring stopped')
          end
          -- Manual Refresh is a single explicit verified metadata read;
          -- it neither changes scheduled cadence nor repeats on failure.
          new_device(marked('unknown'))
          poll(1); assert(info_calls==1)
          info.power_actions={'reboot'}
          template.capability_handlers.refresh.refresh(driver,dev)
          assert(info_calls==2 and fields[C.FIELD_POWER_ACTIONS]=='reboot')
          poll(1); assert(info_calls==2)
          info=nil
          template.capability_handlers.refresh.refresh(driver,dev)
          assert(info_calls==3 and fields[C.FIELD_LAST_OK] and fields[C.FIELD_FAILURES]==0)
          poll(1); assert(info_calls==3)
          -- Coalesce manual Refresh with the ordinary twentieth success.
          fields.computerhost_success_count=19
          info=marked('unknown')
          template.capability_handlers.refresh.refresh(driver,dev)
          assert(info_calls==4 and fields[C.FIELD_POWER_ACTIONS]=='')
          poll(1); assert(info_calls==4)
          -- A later valid MAC is acquired on an ordinary boundary, never
          -- by polling info on every successful health response.
          new_device(marked('unknown'))
          poll(1)
          info=marked('unknown',mac); info.wol_broadcast='192.0.2.255'
          poll(18); assert(fields[C.FIELD_MAC]==nil and info_calls==1)
          poll(1); assert(fields[C.FIELD_MAC]==mac and fields[C.FIELD_BROADCAST]=='192.0.2.255')
          info=marked('unknown')
          poll(20); assert(fields[C.FIELD_MAC]==mac and info_calls==3)
          assert(count_warning('WOL network metadata unavailable')==1)
          -- Invalid metadata warnings also follow diagnostic transitions.
          new_device(marked('unknown','bad'))
          poll(40); assert(info_calls==3 and count_warning('invalid WOL MAC')==1)
          info=marked('unknown',mac); poll(20)
          info=marked('unknown','bad'); poll(20)
          assert(count_warning('invalid WOL MAC')==2 and fields[C.FIELD_MAC]==mac)
          -- Successful Pi diagnostic suppresses later legacy/malformed hints.
          new_device(marked('unsupported')); poll(1)
          info={id=id}; poll(39)
          assert(info_calls==3 and count_warning('WOL network metadata unavailable')==0)
          -- Failed info is not failed health and never adds per-poll retry.
          new_device(nil); poll(40)
          assert(info_calls==3 and fields[C.FIELD_LAST_OK] and fields[C.FIELD_FAILURES]==0)
          assert(count_warning('metadata refresh failed')==3)
          -- Wrong UUID health never supplies metadata. Migration refreshes
          -- immediately after identity confirmation, even off cadence.
          new_device({id=id,wol_mac=mac}); poll(5)
          fields[C.FIELD_HOST]=b; fields[C.FIELD_PORT]=9876
          fields[C.FIELD_ENDPOINT_UNCONFIRMED]=true
          health_id=other; poll(1)
          assert(info_calls==1 and fields[C.FIELD_ENDPOINT_UNCONFIRMED])
          health_id=id; info={id=id,wol_mac='02:aa:bb:cc:dd:ee'}; poll(1)
          assert(info_calls==2 and calls[2][1]==b and calls[2][2]==9876)
          assert(not fields[C.FIELD_ENDPOINT_UNCONFIRMED] and fields[C.FIELD_MAC]=='02:aa:bb:cc:dd:ee')
          poll(1); assert(info_calls==2)
          -- First/periodic/migration triggers coalesce, and a wrong info UUID
          -- cannot change the prior MAC even after matching health.
          fields.computerhost_success_count=19
          fields[C.FIELD_ENDPOINT_UNCONFIRMED]=true
          info={id=other,wol_mac='02:ff:ff:ff:ff:ff'}; poll(1)
          assert(info_calls==3 and fields[C.FIELD_MAC]=='02:aa:bb:cc:dd:ee')
          assert(count_warning('metadata refresh failed')==1)
          assert(fields[C.FIELD_IDENTITY_CONFLICT])
          -- Manual preference change keeps the existing first-poll refresh.
          dev.preferences.hostOverride=a..':8765'; info={id=id,wol_mac=mac}
          template.lifecycle_handlers.infoChanged(driver,dev); poll(1)
          assert(info_calls==4 and calls[4][1]==a and fields[C.FIELD_HOST]==b)
          assert(not fields[C.FIELD_IDENTITY_CONFLICT])
          -- A refresh whose endpoint changes while yielding cannot promote
          -- its metadata or log a new diagnostic based on stale evidence.
          new_device({id=id,wol_mac=mac}); poll(1)
          info={id=id,wol_mac='bad'}
          on_info=function() dev.preferences.hostOverride=b..':9876' end
          poll(19)
          assert(info_calls==2 and fields[C.FIELD_MAC]==mac)
          assert(count_warning('invalid WOL MAC')==0)
        """ % (repr(str(ROOT)), repr(str(ROOT)))
        vm = lib.luaL_newstate()
        try:
            lib.luaL_openlibs(vm)
            status = lib.luaL_loadstring(vm, script.encode())
            if status == 0:
                status = lib.lua_pcallk(vm, 0, 0, 0, 0, None)
            message = lib.lua_tolstring(vm, -1, None).decode(errors='replace') if status else ''
            self.assertEqual(status, 0, message)
        finally:
            lib.lua_close(vm)


if __name__ == '__main__':
    unittest.main()
