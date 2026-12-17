"""Exercise real discovery + WOL modules with a mocked Edge device and network."""
import ctypes
from lua_runtime import load_lua
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1] / 'edge-driver' / 'src'

class MetadataRecoveryTests(unittest.TestCase):
    def test_wol_recovery_uses_matching_agent_uuid_and_persists_mac(self):
        lib = load_lua(self)
        lib.luaL_newstate.restype = ctypes.c_void_p
        lib.luaL_openlibs.argtypes = [ctypes.c_void_p]
        lib.luaL_loadstring.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
        lib.luaL_loadstring.restype = ctypes.c_int
        lib.lua_pcallk.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_ssize_t, ctypes.c_void_p]
        lib.lua_pcallk.restype = ctypes.c_int
        lib.lua_tolstring.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p]
        lib.lua_tolstring.restype = ctypes.c_char_p
        lib.lua_close.argtypes = [ctypes.c_void_p]
        script = r'''
            package.path = %s .. '/?.lua;' .. %s .. '/?/init.lua;' .. package.path
            local log_messages={}
            package.loaded['log']={
              info=function(s) log_messages[#log_messages+1]=s end,
              warn=function(s) log_messages[#log_messages+1]=s end,
              error=function(s) log_messages[#log_messages+1]=s end,
            }
            package.loaded['st.mdns']={discover=function() return {found={}} end}
            local sent={}
            package.loaded['cosock']={socket={udp=function()
              return {
                settimeout=function() end,
                setoption=function(_,k,v) assert(k=='broadcast' and v); return 1 end,
                sendto=function(_,packet,host,port)
                  assert(#packet==102)
                  sent[#sent+1]={host=host,port=port}
                  return #packet
                end,
                close=function() end,
              }
            end}}
            local valid='11111111-2222-4333-8444-555555555555'
            local info={id=valid,wol_mac='02:42:ac:11:00:05',
              wol_broadcast='192.168.50.255',hostname='examplehost',power_actions={'shutdown'}}
            local api_calls=0
            package.loaded['computerhost.api']={fetch_info=function(host,port)
              api_calls=api_calls+1
              assert(host=='192.168.50.123')
              assert(port==8765)
              if not info then return nil,'connection refused' end
              return info
            end}
            local C=require 'computerhost.constants'
            local D=require 'computerhost.discovery'
            local Power=require 'computerhost.power'
            local fields={[C.FIELD_HOST]='192.168.50.123',[C.FIELD_PORT]=8765}
            local persisted={}
            local dev={device_network_id='computer-host:'..valid,label='Linux examplehost',preferences={}}
            function dev:get_field(key)
              if fields[key]==nil then return end -- Edge can return zero values
              return fields[key]
            end
            function dev:set_field(key,value,opts)
              fields[key]=value
              if opts and opts.persist then persisted[key]=value end
            end
            -- Newly-created device has address but NO stored WOL metadata.
            assert(fields[C.FIELD_MAC]==nil)
            assert(Power.wake(dev))
            assert(api_calls==1)
            assert(fields[C.FIELD_MAC]=='02:42:ac:11:00:05')
            assert(persisted[C.FIELD_MAC]=='02:42:ac:11:00:05')
            assert(persisted[C.FIELD_BROADCAST]=='192.168.50.255')
            assert(#sent==3 and sent[1].host=='192.168.50.255' and sent[1].port==9)
            -- Once metadata has been cached, sending WOL must work with host OFF.
            info=nil
            local before=api_calls
            assert(Power.wake(dev))
            assert(api_calls==before)
            assert(#sent==6)
            -- A recycled DHCP address belonging to a different Linux agent
            -- must NEVER be allowed to supply our WOL MAC.
            fields[C.FIELD_MAC]=nil
            info={id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
              wol_mac='00:11:22:33:44:55',wol_broadcast='192.168.50.255'}
            local ok,err=Power.wake(dev)
            assert(not ok and err:find('identity',1,true))
            assert(fields[C.FIELD_MAC]==nil and persisted[C.FIELD_IDENTITY_CONFLICT])
            assert(#sent==6)
            -- A verified association can still use its configured target
            -- without querying the conflicting HTTP endpoint.
            dev.preferences.wolMacOverride='02:42:ac:11:00:05'
            before=api_calls
            assert(Power.wake(dev) and #sent==9 and api_calls==before)
            assert(fields[C.FIELD_IDENTITY_CONFLICT])
            -- Re-establish the original identity through confirmed info.
            info={id=valid,power_actions={'shutdown'}}
            assert(D.refresh_fields(dev,'192.168.50.123',8765))
            assert(not fields[C.FIELD_IDENTITY_CONFLICT])
            -- Explicit override works while agent is offline.
            info=nil
            dev.preferences.wolMacOverride='02:42:ac:11:00:05'
            assert(Power.wake(dev))
            assert(#sent==12)
            -- Invalid override should be rejected instead of silently replaced.
            dev.preferences.wolMacOverride='ff:ff:ff:ff:ff:ff'
            ok,err=Power.wake(dev)
            assert(not ok and err:find('override is invalid',1,true))
            assert(#sent==12)
            -- Power actions: the Windows agent answers 409 both when its
            -- dispatcher is busy (e.g. a pending suspend) and for
            -- ERROR_SHUTDOWN_IN_PROGRESS, which also covers a reboot. A 409
            -- is therefore never an accepted shutdown and records nothing.
            dev.preferences.allowPowerCommands=true
            dev.preferences.controlKey=string.rep('a',64)
            fields[C.FIELD_POWER_ACTIONS]='reboot,shutdown,suspend'
            local control_result
            local control_calls=0
            package.loaded['computerhost.api'].control=function()
              control_calls=control_calls+1
              return control_result[1],control_result[2]
            end
            for _,advertised in ipairs({'notshutdown','shutdown-extra','reboot,suspend',''}) do
              info={id=valid,power_actions={advertised}}
              fields[C.FIELD_POWER_ACTIONS]=advertised
              fields[C.FIELD_PENDING_ACTION]=nil
              ok,err=Power.action(dev,'shutdown')
              assert(not ok and err:find('does not advertise',1,true))
              assert(control_calls==0 and fields[C.FIELD_PENDING_ACTION]==nil)
            end
            info={id=valid,power_actions={'reboot,shutdown','notshutdown',{},'suspend'}}
            assert(D.refresh_fields(dev,'192.168.50.123',8765))
            assert(fields[C.FIELD_POWER_ACTIONS]=='')
            ok,err=Power.action(dev,'shutdown')
            assert(not ok and control_calls==0)
            fields[C.FIELD_POWER_ACTIONS]='reboot,shutdown,suspend'
            for _,reason in ipairs({
              'HTTP status 409 (power operation already pending)',
              'HTTP status 409 (Windows shutdown or reboot is already in progress)',
              'HTTP status 503 (Service Unavailable)',
              'HTTP transport failed: timeout'}) do
              control_result={nil,reason}
              fields[C.FIELD_PENDING_ACTION]=nil
              ok,err=Power.action(dev,'shutdown')
              assert(not ok and err==reason)
              assert(fields[C.FIELD_PENDING_ACTION]==nil)
            end
            control_result={true,nil}
            assert(Power.action(dev,'shutdown')==true)
            assert(fields[C.FIELD_PENDING_ACTION]=='shutdown')
        ''' % (repr(str(ROOT)),repr(str(ROOT)))
        state = lib.luaL_newstate()
        try:
            lib.luaL_openlibs(state)
            rc = lib.luaL_loadstring(state, script.encode())
            if rc == 0:
                rc = lib.lua_pcallk(state, 0, 0, 0, 0, None)
            msg = lib.lua_tolstring(state, -1, None).decode(errors='replace') if rc else ''
            self.assertEqual(rc, 0, msg)
        finally:
            lib.lua_close(state)

    def test_explicit_command_refreshes_cached_negative_without_replaying(self):
        import test_lua_hardware_policy as harness
        harness.HardwarePolicyTests.run_lua(self, r"""
          local id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
          local other='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
          local a,b='192.0.2.10','192.0.2.20'
          package.loaded.log={info=function() end,warn=function() end,error=function() end}
          package.loaded['st.mdns']={discover=function() error('unexpected scan') end}
          package.loaded['computerhost.wol']={send=function() error('unexpected WOL') end}
          local info,on_info,on_challenge,read_error,control_error,control_status
          local reads,challenges,posts=0,0,0
          package.loaded['computerhost.api']={
            fetch_info=function(host,port)
              assert(host==a and port==8765)
              reads=reads+1
              if on_info then on_info() end
              return info,read_error
            end,
            control=function(host,port,wanted,key,action,guard)
              assert(host==a and port==8765 and wanted==id and #key==64)
              challenges=challenges+1
              if on_challenge then on_challenge() end
              local ok,reason=guard()
              if not ok then return nil,reason end
              posts=posts+1
              if control_error then return nil,control_error,control_status end
              return true
            end}
          local C=require 'computerhost.constants'
          local Power=require 'computerhost.power'
          local function response(platform,actions)
            return {id=id,platform=platform,features={'health','metrics'},power_actions=actions}
          end
          local function fixture(platform,cached)
            reads,challenges,posts=0,0,0
            on_info,on_challenge,read_error,control_error,control_status=nil,nil,nil,nil,nil
            info=response(platform,{'shutdown','reboot','suspend'})
            local f={[C.FIELD_HOST]=a,[C.FIELD_PORT]=8765,[C.FIELD_UUID]=id,
              [C.FIELD_PLATFORM]=platform,[C.FIELD_POWER_ACTIONS]=cached}
            local d={device_network_id=C.DNI_PREFIX..id,label='fixture',
              preferences={allowPowerCommands=true,controlKey=string.rep('a',64)}}
            function d:get_field(k) if f[k]~=nil then return f[k] end end
            function d:set_field(k,v) f[k]=v end
            return d,f
          end
          local function refused(d,f,action,r,c,p)
            local ok,reason,status=Power.action(d,action)
            assert(not ok and type(reason)=='string',tostring(reason))
            assert(reads==r and challenges==c and posts==p,'unexpected I/O count')
            assert(not f[C.FIELD_POWER_BUSY] and f[C.FIELD_PENDING_ACTION]==nil)
            return reason,status
          end
          for _,platform in ipairs({'linux','windows'}) do
            for _,action in ipairs({'shutdown','reboot','suspend'}) do
              local d,f=fixture(platform,'')
              assert(Power.action(d,action))
              assert(reads==1 and challenges==1 and posts==1)
              assert(f[C.FIELD_PENDING_ACTION]==action and not f[C.FIELD_POWER_BUSY])
              assert(f[C.FIELD_POWER_ACTIONS]=='shutdown,reboot,suspend')
            end
          end
          local d,f=fixture('linux',nil)
          assert(Power.action(d,'reboot') and reads==1 and posts==1)
          d,f=fixture('linux','shutdown')
          assert(Power.action(d,'shutdown') and reads==0 and posts==1)
          for _,actions in ipairs({{}, {'reboot'}, {'notshutdown'},
            {'reboot,shutdown'}, {'shutdown',false}, {[1]='shutdown',[3]='reboot'}, 'shutdown'}) do
            d,f=fixture('linux','')
            info.power_actions=actions
            refused(d,f,'shutdown',1,0,0)
          end
          d,f=fixture('linux',''); info.power_actions=nil
          refused(d,f,'shutdown',1,0,0)
          d,f=fixture('linux',''); info=nil; read_error='timeout'
          refused(d,f,'shutdown',1,0,0)
          d,f=fixture('linux',''); info.id=other
          refused(d,f,'shutdown',1,0,0)
          assert(f[C.FIELD_IDENTITY_CONFLICT])
          d,f=fixture('linux',''); info.platform='windows'
          refused(d,f,'shutdown',1,0,0)
          assert(f[C.FIELD_IDENTITY_CONFLICT])
          d,f=fixture('linux',''); f[C.FIELD_ENDPOINT_UNCONFIRMED]=true
          refused(d,f,'shutdown',0,0,0)
          d,f=fixture('linux',''); f[C.FIELD_IDENTITY_CONFLICT]=true
          refused(d,f,'shutdown',0,0,0)
          d,f=fixture('linux',''); d.preferences.allowPowerCommands=false
          refused(d,f,'shutdown',0,0,0)
          d,f=fixture('linux',''); d.preferences.controlKey='invalid'
          refused(d,f,'shutdown',0,0,0)
          d,f=fixture('linux',''); f[C.FIELD_IN_PROGRESS]=true
          refused(d,f,'shutdown',0,0,0)
          d,f=fixture('linux','')
          on_info=function() d.preferences.hostOverride=b..':9876' end
          refused(d,f,'shutdown',1,0,0)
          assert(f[C.FIELD_POWER_ACTIONS]=='')
          d,f=fixture('linux','')
          on_info=function() d.preferences.allowPowerCommands=false end
          refused(d,f,'shutdown',1,0,0)
          d,f=fixture('linux','')
          on_info=function() d.preferences.controlKey=string.rep('b',64) end
          refused(d,f,'shutdown',1,0,0)
          d,f=fixture('linux','')
          on_info=function()
            assert(not Power.action(d,'reboot'),'reentrant command must refuse')
          end
          assert(Power.action(d,'shutdown') and reads==1 and posts==1)
          d,f=fixture('linux','')
          on_challenge=function() d.preferences.allowPowerCommands=false end
          refused(d,f,'shutdown',1,1,0)
          d,f=fixture('linux','')
          on_challenge=function() f[C.FIELD_POWER_ACTIONS]='' end
          refused(d,f,'shutdown',1,1,0)
          -- A stale positive is still refused by the host. An uncertain
          -- POST or any other HTTP failure never triggers another control.
          for _,status in ipairs({401,403,409,503,0}) do
            d,f=fixture('linux','shutdown')
            control_error='fixture rejection or timeout'
            control_status=status~=0 and status or nil
            local reason,observed=refused(d,f,'shutdown',0,1,1)
            assert(reason==control_error and observed==control_status)
          end
          d,f=fixture('linux','')
          control_error='uncertain POST'
          refused(d,f,'shutdown',1,1,1)
        """)


if __name__ == '__main__':
    unittest.main()
