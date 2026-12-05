"""D8c2: actual Lua controller; final shapes derived from committed YAML."""
from pathlib import Path
import unittest

import yaml
import test_lua_hardware_policy as harness

ROOT = Path(__file__).resolve().parents[1]
PROFILES = ROOT / "edge-driver" / "profiles"
BASIC = "computer-host"
LINUX = "computer-host-linux"
WINDOWS = "computer-host-windows"
NOWAKE = "computer-host-linux-nowake"


def sdk_profile(name, final=False):
    """Build the documented SDK map from committed profile YAML."""
    raw = yaml.safe_load((PROFILES / (name + ".yaml")).read_text())
    components = {}
    for component in raw["components"]:
        cid = component["id"]
        caps = {c["id"]: {"id": c["id"], "version": c["version"]}
                for c in component["capabilities"]
                if final or c["id"] != "firmwareUpdate"}
        components[cid] = {"id": cid, "capabilities": caps}
    return {"id": "11111111-2222-4333-8444-555555555555", "components": components}


PRELUDE = r"""
local C=require 'computerhost.constants'
local M=require 'computerhost.profile_migration'
local id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
local other='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
local source_id='11111111-2222-4333-8444-555555555555'
local result_id='22222222-3333-4444-8555-666666666666'
local B,L,W,N='computer-host','computer-host-linux','computer-host-windows','computer-host-linux-nowake'
local R='computerhost_profile_nowake_identity_v1'
local J='computerhost_profile_migration_journal_v1'
local version='0.5.0-beta.3'
local function copy(t)
  if type(t)~='table' then return t end
  local result={}
  for k,v in pairs(t) do result[k]=copy(v) end
  return result
end
local function shape(name,final,new_id)
  local p=copy(profiles[name..(final and ':final' or ':legacy')])
  p.id=new_id or source_id
  return p
end
local function device(name,final,platform,persisted)
  local d={fields=copy(persisted or {}),persisted=copy(persisted or {}),
    device_network_id=C.DNI_PREFIX..id,preferences={controlKey='unchanged',hostOverride=''},
    profile=shape(name,final),calls=0}
  if not persisted then
    d.fields[C.FIELD_UUID]=id
    d.fields[C.FIELD_PLATFORM]=platform or 'linux'
    d.persisted[C.FIELD_UUID]=id
    d.persisted[C.FIELD_PLATFORM]=platform or 'linux'
  end
  function d:get_field(k) if self.fields[k]==nil then return end; return self.fields[k] end
  function d:set_field(k,v,opts)
    self.fields[k]=copy(v)
    if opts and opts.persist then self.persisted[k]=copy(v) end
  end
  function d:try_update_metadata(metadata)
    self.calls=self.calls+1
    assert(self.persisted[J][#self.persisted[J]].state=='requested')
    assert(self.persisted[J][#self.persisted[J]].target==metadata.profile)
    local count=0
    for _ in pairs(metadata) do count=count+1 end
    assert(count==1)
    self.requested=metadata.profile
    if self.on_request then return self.on_request(self) end
    -- nil is not a completion signal.
  end
  return d
end
local function info(platform,wol,suspend)
  return {id=id,platform=platform or 'linux',agent_version='0.5.0-beta.2',
    features={'hardware-capabilities-v1'},hardware={wake_on_lan=wol or 'supported',
      suspend=suspend or 'supported',architecture='amd64',architecture_state='supported',
      userspace_bits=64},power_actions={}}
end
local function pi()
  return info('linux','unsupported','unsupported')
end
local function legacy()
  return {id=id,platform='linux',agent_version='0.5.0-beta.1',features={'health','metrics'}}
end
local function finish(d,name)
  d.profile=shape(name,true,result_id)
  assert(M.reconcile(d,version)=='complete')
end
"""


class ProfileMigrationTests(unittest.TestCase):
    def run_lua(self, body):
        profiles = {name + (":final" if final else ":legacy"): sdk_profile(name, final)
                    for name in (BASIC, LINUX, WINDOWS, NOWAKE)
                    for final in (False, True) if name != NOWAKE or final}
        harness.HardwarePolicyTests.run_lua(
            self, "local profiles=" + harness.lua_value(profiles) + "\n" + PRELUDE + body)

    def test_exact_profile_shapes_and_malformed_sdk_maps(self):
        self.run_lua(r"""
          for _,name in ipairs({B,L,W,N}) do
            for _,final in ipairs({false,true}) do
              if name~=N or final then
                local actual,complete,pid=M.inspect(shape(name,final))
                assert(actual==name and complete==final and pid==source_id)
              end
            end
          end
          local function reject(mutator)
            local p=shape(L,true)
            mutator(p)
            assert(M.inspect(p)==nil)
          end
          reject(function(p) p.id=nil end)
          reject(function(p) p.id='not-a-profile-id' end)
          reject(function(p) p.components.main.id='wrong' end)
          reject(function(p) p.components.main.capabilities.switch.version=2 end)
          reject(function(p) p.components.main.capabilities.switch.id='wrong' end)
          reject(function(p) p.components.main.capabilities.refresh=nil end)
          reject(function(p) p.components.extra={id='extra',capabilities={}} end)
          reject(function(p) p.components.main.capabilities.extra={id='extra',version=1} end)
          reject(function(p) p.components.wake=nil end)
          -- A field called name is not evidence that the SDK shape matches.
          local p=shape(W,true); p.name=L
          assert(M.inspect(p)==W)
        """)

    def test_debug_projection_logs_structure_not_device_or_profile_values(self):
        self.run_lua(r"""
          local p=shape(L,false,source_id)
          p.preferences={controlKey='PRIVATE-CONTROL-KEY'}
          p.private_value='PRIVATE-PROFILE-VALUE'
          local rows={}
          assert(M.debug_projection(p,function(line) rows[#rows+1]=line end))
          local joined=table.concat(rows,'\n')
          assert(joined:find('profile_id=string:'..source_id,1,true))
          assert(joined:find('profile_name=nil:<no-value>',1,true))
          assert(joined:find('profile_key=string:preferences value_type=table',1,true))
          assert(joined:find('profile_key=string:private_value value_type=string',1,true))
          assert(not joined:find('PRIVATE-CONTROL-KEY',1,true))
          assert(not joined:find('PRIVATE-PROFILE-VALUE',1,true))
          assert(joined:find('END rows=',1,true))
          local malformed={}
          assert(M.debug_projection(malformed,function(line) rows[#rows+1]=line end))
          assert(rows[#rows]=='CHL_PROFILE_PROJECTION END incomplete')
        """)

    def test_missing_profile_projection_blocks_without_terminal_mismatch(self):
        self.run_lua(r"""
          local d=device(L,true)
          assert(M.ensure(d,pi(),version)=='requested')
          d.profile=nil
          assert(M.reconcile(d,version)=='blocked')
          assert(d.persisted[J][1].state=='requested')
        """)

    def test_single_coordinated_request_and_restart(self):
        self.run_lua(r"""
          local d=device(B,true)
          assert(M.reconcile(d,version)=='none' and d.calls==0)
          assert(M.ensure(d,pi(),version)=='requested')
          assert(d.calls==1 and d.requested==N and d.persisted[R]==id)
          assert(d.persisted[J][1].source==source_id)
          assert(d.persisted[J][1].state=='requested')
          assert(d.preferences.controlKey=='unchanged')
          assert(M.ensure(d,pi(),version)=='requested' and d.calls==1)
          local restarted=device(B,false,'linux',d.persisted)
          assert(M.reconcile(restarted,version)=='requested')
          assert(M.ensure(restarted,legacy(),version)=='requested' and restarted.calls==0)
          finish(restarted,N)
          assert(restarted.persisted[J][1].result==result_id)
          assert(M.ensure(restarted,legacy(),version)=='already_final')
          assert(restarted.calls==0 and restarted.persisted[R]==id)
          -- Rollback to a package with both profiles, and forward again:
          -- a consumed target/version cannot be requested twice.
          restarted.profile=shape(L,true)
          assert(M.ensure(restarted,pi(),version)=='blocked')
          assert(restarted.calls==0)
        """)

    def test_legacy_sources_defer_until_same_name_profile_is_final(self):
        self.run_lua(r"""
          for _,updated_id in ipairs({source_id,result_id}) do
            local d=device(L,false)
            assert(M.ensure(d,pi(),version)=='deferred')
            assert(M.ensure(d,pi(),version)=='deferred')
            assert(d.calls==0 and d.persisted[J]==nil)
            assert(d.persisted[R]==id)
            d.profile=shape(L,true,updated_id)
            assert(M.ensure(d,pi(),version)=='requested')
            assert(d.calls==1 and d.requested==N)
            local entry=d.persisted[J][1]
            assert(entry.source==updated_id and entry.source_name==L)
            assert(entry.source_final==true)
            finish(d,N)
            assert(M.ensure(d,pi(),version)=='already_final')
            assert(d.calls==1)
          end
          local basic=device(B,false)
          assert(M.ensure(basic,pi(),version)=='deferred')
          assert(basic.calls==0 and basic.persisted[J]==nil)
          basic.profile=shape(B,true,result_id)
          assert(M.ensure(basic,pi(),version)=='requested')
          assert(basic.persisted[J][1].source_name==B)
          assert(basic.persisted[J][1].source_final==true)
        """)

    def test_identity_and_explicit_restriction(self):
        self.run_lua(r"""
          local d=device(L,true)
          local wrong=pi(); wrong.id=other
          assert(M.ensure(d,wrong,version)=='blocked')
          d.fields[C.FIELD_ENDPOINT_UNCONFIRMED]=true
          assert(M.ensure(d,pi(),version)=='blocked')
          d.fields[C.FIELD_ENDPOINT_UNCONFIRMED]=nil
          d.fields[C.FIELD_IDENTITY_CONFLICT]=true
          assert(M.ensure(d,pi(),version)=='blocked')
          d.fields[C.FIELD_IDENTITY_CONFLICT]=nil
          d.fields[C.FIELD_UUID]=other
          assert(M.ensure(d,pi(),version)=='blocked')
          d.fields[C.FIELD_UUID]=id
          assert(d.calls==0 and d.persisted[R]==nil)
          local partial=info('linux','unsupported','supported')
          assert(M.ensure(d,partial,version)=='already_final')
          assert(d.persisted[R]==nil)
          assert(M.observe(d,pi()) and d.persisted[R]==id)
          assert(M.target(d,legacy())==N)
          assert(M.target(d,info())==N)
          assert(M.ensure(d,legacy(),version)=='requested' and d.requested==N)
          finish(d,N)
          assert(M.ensure(d,info(),version)=='already_final' and d.calls==1)
          local corrupt=device(N,true)
          corrupt.fields[R]=other
          assert(M.ensure(corrupt,pi(),version)=='blocked')
          local no_marker=device(N,true)
          assert(M.ensure(no_marker,info(),version)=='blocked')
          assert(no_marker.calls==0)
        """)

    def test_windows_basic_and_incompatible_sources(self):
        self.run_lua(r"""
          local w=device(B,true,'windows')
          assert(M.ensure(w,info('windows'),version)=='requested')
          assert(w.requested==W)
          finish(w,W)
          assert(M.ensure(w,info('windows'),version)=='already_final')
          local l=device(L,false)
          assert(M.ensure(l,legacy(),version)=='deferred' and l.calls==0)
          assert(l.persisted[J]==nil)
          -- Observe the platform's same-name update before considering migration.
          l.profile=shape(L,true)
          assert(M.ensure(l,legacy(),version)=='already_final' and l.calls==0)
          local wrong=device(W,true,'linux')
          assert(M.ensure(wrong,pi(),version)=='blocked' and wrong.calls==0)
          local unknown=device(B,false)
          unknown.profile.components.extra={}
          assert(M.ensure(unknown,legacy(),version)=='blocked')
          assert(M.ensure(unknown,legacy(),'bad-version')=='blocked')
        """)

    def test_failure_mismatch_and_unresolved_other_package(self):
        self.run_lua(r"""
          for _,failure in ipairs({'throw','false','nil-error'}) do
            local d=device(L,true)
            d.on_request=function()
              if failure=='throw' then error('sensitive fixture')
              elseif failure=='false' then return false
              else return nil,'refused' end
            end
            assert(M.ensure(d,pi(),version)=='failed')
            assert(d.persisted[J][1].state=='failed')
            local restarted=device(L,true,'linux',d.persisted)
            assert(M.ensure(restarted,pi(),version)=='failed' and restarted.calls==0)
          end
          local d=device(L,true)
          assert(M.ensure(d,pi(),version)=='requested')
          assert(M.ensure(d,pi(),'0.5.0-beta.2')=='blocked' and d.calls==1)
          d.profile=shape(W,true,result_id)
          assert(M.reconcile(d,version)=='mismatch')
          assert(M.ensure(d,pi(),version)=='mismatch' and d.calls==1)
          d.profile=shape(L,false,source_id)
          assert(M.ensure(d,pi(),'0.5.0-beta.4')=='mismatch' and d.calls==1)
          local e=device(L,true)
          assert(M.ensure(e,pi(),version)=='requested')
          e.profile=shape(L,true,result_id)
          assert(M.reconcile(e,version)=='mismatch')
          local f=device(L,true)
          assert(M.ensure(f,pi(),version)=='requested')
          -- Same ID but unexpected changed shape is not the original source.
          f.profile=shape(W,true,source_id)
          assert(M.reconcile(f,version)=='mismatch')
          local g=device(L,true)
          assert(M.ensure(g,pi(),version)=='requested')
          g.fields[R]=other
          g.profile=shape(N,true,result_id)
          assert(M.reconcile(g,version)=='blocked')
          assert(g.persisted[J][1].state=='requested')
        """)

    def test_newer_package_recovers_stalled_or_failed_same_target(self):
        self.run_lua(r"""
          local newer='0.5.0-beta.4'
          for _,failed in ipairs({false,true}) do
            local d=device(L,true)
            if failed then d.on_request=function() return false end end
            local initial=failed and 'failed' or 'requested'
            assert(M.ensure(d,pi(),version)==initial)
            local restarted=device(L,true,'linux',d.persisted)
            assert(M.ensure(restarted,pi(),version)==initial)
            assert(M.ensure(restarted,pi(),'0.5.0-beta.2')=='blocked')
            assert(restarted.calls==0)
            assert(M.ensure(restarted,legacy(),newer)=='requested')
            assert(restarted.calls==1 and restarted.requested==N)
            assert(#restarted.persisted[J]==2)
            assert(restarted.persisted[J][1].state=='superseded')
            assert(restarted.persisted[J][2].package==newer)
            assert(restarted.persisted[J][2].source==source_id)
            assert(M.ensure(restarted,pi(),newer)=='requested')
            assert(M.ensure(restarted,pi(),version)=='blocked')
            assert(restarted.calls==1)
            restarted.profile=shape(N,true,result_id)
            assert(M.reconcile(restarted,newer)=='complete')
            assert(M.ensure(restarted,pi(),newer)=='already_final')
            assert(restarted.preferences.controlKey=='unchanged')
          end
        """)

    def test_late_completion_across_package_upgrade_or_sdk_failure(self):
        self.run_lua(r"""
          for _,failed in ipairs({false,true}) do
            local d=device(L,true)
            if failed then d.on_request=function() error('late SDK failure') end end
            assert(M.ensure(d,pi(),version)==(failed and 'failed' or 'requested'))
            local restarted=device(N,true,'linux',d.persisted)
            restarted.profile.id=result_id
            local newer='0.5.0-beta.4'
            assert(M.reconcile(restarted,newer)=='complete')
            assert(restarted.persisted[J][1].package==version)
            assert(restarted.persisted[J][1].result==result_id)
            assert(M.ensure(restarted,pi(),newer)=='already_final' and restarted.calls==0)
          end
        """)

    def test_retry_refuses_changed_source_target_or_invalid_supersession(self):
        self.run_lua(r"""
          local newer='0.5.0-beta.4'
          local d=device(B,true)
          assert(M.ensure(d,legacy(),version)=='requested')
          -- Competing cloud requests for different targets can arrive out of
          -- order. Keep the durable restriction but do not submit another.
          assert(M.ensure(d,pi(),newer)=='blocked')
          assert(d.calls==1 and d.persisted[R]==id)
          assert(d.persisted[J][1].state=='requested')
          d.profile=shape(L,true,result_id)
          assert(M.reconcile(d,newer)=='complete')
          assert(M.ensure(d,pi(),newer)=='requested' and d.requested==N)
          assert(d.calls==2)

          local e=device(L,true)
          assert(M.ensure(e,pi(),version)=='requested')
          e.profile=shape(L,false,result_id)
          assert(M.ensure(e,pi(),newer)=='mismatch' and e.calls==1)

          local f=device(L,true)
          assert(M.ensure(f,pi(),version)=='requested')
          assert(M.ensure(f,pi(),newer)=='requested')
          local original=copy(f.persisted[J])
          for _,field in ipairs({'target','source','source_name','source_final','package'}) do
            local bad=copy(original)
            if field=='target' then bad[1].target=L
            elseif field=='source' then bad[1].source=result_id
            elseif field=='source_name' then bad[1].source_name=B
            elseif field=='source_final' then bad[1].source_final=false
            else bad[1].package='0.5.0-beta.5' end
            local corrupt=device(L,true,'linux',f.persisted)
            corrupt.fields[J]=bad
            assert(M.ensure(corrupt,pi(),'0.5.0-beta.6')=='blocked')
            assert(corrupt.calls==0)
          end
          local orphan=device(L,true,'linux',f.persisted)
          orphan.fields[J]={original[1]}
          assert(M.ensure(orphan,pi(),newer)=='blocked')
        """)

    def test_bounded_history_and_corruption(self):
        self.run_lua(r"""
          local d=device(B,true)
          for n=1,16 do
            local v='0.5.0-beta.'..n
            assert(M.ensure(d,legacy(),v)=='requested')
            d.profile=shape(L,true,result_id)
            assert(M.reconcile(d,v)=='complete')
            d.profile=shape(B,true,source_id)
          end
          assert(d.calls==16 and #d.persisted[J]==16)
          assert(M.ensure(d,legacy(),'0.5.0-beta.17')=='blocked')
          assert(M.ensure(d,legacy(),'0.5.0-beta.1')=='blocked')
          assert(d.calls==16)
          for _,bad in ipairs({false,'bad',{[2]=d.persisted[J][1]},
              {d.persisted[J][1],d.persisted[J][1]},
              {{id=other,package=version,target=N,source=source_id,
                source_name=L,source_final=false,state='requested'}}}) do
            local corrupt=device(B,true)
            corrupt.fields[J]=bad
            assert(M.ensure(corrupt,pi(),version)=='blocked')
            assert(corrupt.calls==0)
          end
        """)

    def test_storage_write_failure_never_calls_metadata_mutation(self):
        self.run_lua(r"""
          local d=device(L,true)
          local write=d.set_field
          function d:set_field(k,v,opts)
            if k==J then error('fixture journal persistence failure') end
            return write(self,k,v,opts)
          end
          assert(not pcall(M.ensure,d,pi(),version))
          assert(d.calls==0 and d.persisted[J]==nil)
          assert(d.persisted[R]==id)
          local e=device(L,true)
          assert(M.ensure(e,pi(),version)=='requested')
          local previous=copy(e.persisted[J])
          function e:set_field(k,v,opts)
            if k==J then error('fixture journal persistence failure') end
            return write(self,k,v,opts)
          end
          assert(not pcall(M.ensure,e,pi(),'0.5.0-beta.4'))
          assert(e.calls==1 and #e.persisted[J]==1)
          assert(e.persisted[J][1].state==previous[1].state)
          assert(e.persisted[J][1].package==version)
        """)

    def test_reentrant_metadata_callback_does_not_duplicate_request(self):
        self.run_lua(r"""
          local d=device(L,true)
          d.on_request=function(self)
            assert(M.ensure(self,pi(),version)=='requested')
            self.profile=shape(N,true,result_id)
            assert(M.reconcile(self,version)=='complete')
            return true
          end
          assert(M.ensure(d,pi(),version)=='complete')
          assert(d.calls==1 and d.persisted[J][1].state=='complete')
          local e=device(L,true)
          e.on_request=function(self)
            self.profile=shape(N,true,result_id)
            assert(M.reconcile(self,version)=='complete')
            error('late SDK failure')
          end
          assert(M.ensure(e,pi(),version)=='complete')
          assert(e.calls==1 and e.persisted[J][1].state=='complete')
        """)


if __name__ == '__main__':
    unittest.main()
