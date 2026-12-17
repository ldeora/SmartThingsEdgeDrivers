"""D8a pure policy tests; no SDK, real offers, profile mutation or I/O."""
import json
from pathlib import Path
import unittest

import test_lua_hardware_policy as hardware_tests

lua_value = hardware_tests.lua_value

ROOT = Path(__file__).resolve().parents[1]


class UpdateProfilePolicyTests(unittest.TestCase):
    def run_lua(self, body):
        # Reuse the existing real Lua VM runner without importing a TestCase
        # class into unittest's module discovery namespace.
        hardware_tests.HardwarePolicyTests.run_lua(self, """
          local U=require 'computerhost.update_policy'
          local Q=require 'computerhost.profile_policy'
        """ + body)

    def test_version_ordering_from_manual_update_draft(self):
        self.run_lua(r"""
          assert(U.compare('0.4.9-rc.5','0.4.10')==-1)
          assert(U.compare('0.4.0-dev.1','0.4.0-beta.1')==-1)
          assert(U.compare('0.2.0-alpha.1','0.2.0-beta.1')==-1)
          assert(U.compare('0.2.9','0.2.10')==-1)
          assert(U.compare('1.0.0-rc.2','1.0.0-rc.10')==-1)
          assert(U.compare('1.0.0-beta.9','1.0.0-rc.1')==-1)
          assert(U.compare('1.0.0-rc.1','1.0.0')==-1)
          assert(U.compare('1.0.0','1.0.0')==0)
          assert(U.compare('2.0.0','1.99.99')==1)
          assert(U.compare('99999999999999999.0.0','99999999999999998.0.0')==1)
          for _,v in ipairs({'','0.4','0.04.1','0.4.1-rc.01','v1.0.0',
                              '0.4.1-dev.01','0.2.0-alpha.01','1.0.0+build',string.rep('9',65)}) do
            assert(U.compare(v,'1.0.0')==nil,v)
          end
          assert(U.compare({},'1.0.0')==nil)
          assert(U.compare('0.4.0','0.4.1-dev.1')==nil)
          assert(U.compare('0.2.0','0.2.1-alpha.1')==nil)
        """)

    def test_target_matrix(self):
        self.run_lua(r"""
          local stable={track='stable',targets={linux={amd64='0.5.0',arm64='0.5.0'},windows={amd64='0.3.0'}}}
          local partial={track='beta',targets={linux={arm64='0.5.0-beta.2'}}}
          local uneven={track='stable',targets={linux={amd64='0.5.0',arm64='0.5.1'}}}
          local legacy={platform='linux',agent_version='0.4.9-rc.5'}
          local function new(platform,arch,state,bits,version)
            return {platform=platform,agent_version=version or '0.4.9-rc.5',
              features={'hardware-capabilities-v1'},hardware={
                wake_on_lan='unsupported',suspend='unsupported',
                architecture=arch,architecture_state=state,userspace_bits=bits}}
          end
          local function expect(info,inventory,available,upgrade,reason)
            local r=assert(U.resolve(info,inventory))
            assert(r.current==info.agent_version and r.available==available and r.upgrade==upgrade,
              tostring(r.reason)..' '..tostring(r.available))
            if reason then assert(r.reason==reason,tostring(r.reason)) end
          end
          expect(legacy,stable,'0.5.0',true,'complete_linux')
          expect(legacy,partial,legacy.agent_version,false,'incomplete_linux')
          expect(legacy,uneven,legacy.agent_version,false,'incomplete_linux')
          expect(legacy,nil,legacy.agent_version,false,'no_inventory')
          expect({platform='windows',agent_version='0.2.10-rc.5'},stable,'0.3.0',true,'legacy_windows')
          expect({platform='windows',agent_version='0.2.10-rc.5'},partial,'0.2.10-rc.5',false)
          -- Synthetic marked D3+ agent, not the published legacy beta.1 pilot.
          local later={track='beta',targets={linux={arm64='0.5.0-beta.3'}}}
          expect(new('linux','arm64','supported',64,'0.5.0-beta.2'),later,'0.5.0-beta.3',true,'reported')
          expect(new('linux','amd64','supported',64),partial,'0.4.9-rc.5',false)
          expect(new('linux','amd64','supported',64),uneven,'0.5.0',true,'reported')
          expect(new('linux','arm64','supported',64),uneven,'0.5.1',true,'reported')
          expect(new('linux',nil,'unknown',64),stable,'0.5.0',true,'complete_linux')
          expect(new('linux',nil,nil,nil),stable,'0.5.0',true,'complete_linux')
          expect(new('linux','amd64',nil,64),stable,'0.5.0',true,'complete_linux')
          expect(new('linux',nil,'unknown',32),stable,'0.4.9-rc.5',false,'ineligible_hardware')
          expect(new('linux','arm64','supported',32),stable,'0.4.9-rc.5',false,'ineligible_hardware')
          expect(new('linux','arm64','supported',nil),stable,'0.4.9-rc.5',false,'unsupported_or_unverified_abi')
          expect(new('linux',nil,'unsupported',64),stable,'0.4.9-rc.5',false,'ineligible_hardware')
          expect(new('linux','x86','supported',64),stable,'0.4.9-rc.5',false,'ineligible_hardware')
          expect(new('linux','arm64','unknown',64),stable,'0.4.9-rc.5',false,'ineligible_hardware')
          expect(new('windows','arm64','supported',64,'0.2.10'),stable,'0.2.10',false)
          expect(new('windows',nil,'unknown',64,'0.2.10'),stable,'0.2.10',false)
          expect(new('windows','amd64','supported',64,'0.2.10'),stable,'0.3.0',true)
          expect(new('linux','arm64','supported',64,'0.4.9'),partial,'0.4.9',false,'stable_to_prerelease')
          expect(new('linux','arm64','supported',64,'0.5.0'),stable,'0.5.0',false,'equal_or_newer')
          expect(new('linux','arm64','supported',64,'0.5.1'),stable,'0.5.1',false,'equal_or_newer')
          expect({platform='linux',agent_version='0.4.9',features={'hardware-capabilities-v1'}},
                 stable,'0.4.9',false,'ineligible_hardware')
          assert(U.resolve({platform='other',agent_version='0.4.9'},stable)==nil)
          assert(U.resolve({platform='linux',agent_version='bogus'},stable)==nil)
        """)

    def test_published_beta1_pilot_requires_complete_inventory(self):
        # Frozen feffc36 info() advertises health, metrics and wol-metadata,
        # without the D3 marker. This is a minimal fixture of that wire shape,
        # not a live capture or proof of the machine's architecture.
        self.run_lua(r"""
          local pilot={platform='linux',agent_version='0.5.0-beta.1',
            features={'health','metrics','wol-metadata'},power_actions={}}
          local partial={track='beta',targets={linux={arm64='0.5.0-beta.2'}}}
          local complete={track='beta',targets={linux={
            amd64='0.5.0-beta.2',arm64='0.5.0-beta.2'}}}
          assert(P.parse(pilot).target_state=='legacy')
          assert(Q.select('linux',pilot,false)=='computer-host-linux')
          assert(not Q.migration_admissible(pilot))
          local r=assert(U.resolve(pilot,partial))
          assert(r.current=='0.5.0-beta.1' and r.available==r.current
            and not r.upgrade and not r.target and r.reason=='incomplete_linux')
          r=assert(U.resolve(pilot,complete))
          assert(r.current=='0.5.0-beta.1' and r.available=='0.5.0-beta.2'
            and r.upgrade and r.target==r.available and r.reason=='complete_linux')
        """)

    def test_rc_target_matrix(self):
        self.run_lua(r"""
          local rc={track='rc',targets={linux={amd64='0.5.0-rc.1',arm64='0.5.0-rc.1'},
            windows={amd64='0.3.0-rc.1'}}}
          assert(U.inventory_valid(rc))
          for _,p in ipairs({'linux','windows'}) do
            local base=p=='linux' and '0.5.0' or '0.3.0'
            local arches=p=='linux' and {'amd64','arm64'} or {'amd64'}
            for _,arch in ipairs(arches) do
              for _,suffix in ipairs({'-beta.4','-beta.5','-rc.1','-rc.2',''}) do
                local info={platform=p,agent_version=base..suffix,
                  features={'hardware-capabilities-v1'},hardware={
                    wake_on_lan='unsupported',suspend='unsupported',
                    architecture=arch,architecture_state='supported',userspace_bits=64}}
                local r=assert(U.resolve(info,rc))
                local eligible=suffix=='-beta.4' or suffix=='-beta.5'
                assert(r.upgrade==eligible and r.available==(eligible and base..'-rc.1' or info.agent_version))
                if suffix=='' then assert(r.reason=='stable_to_prerelease') end
                info.hardware.userspace_bits=32
                assert(not U.resolve(info,rc).upgrade)
                info.hardware.userspace_bits=nil
                assert(not U.resolve(info,rc).upgrade)
              end
            end
          end
          assert(not U.resolve({platform='linux',agent_version='0.4.9'},rc).upgrade)
          assert(not U.resolve({platform='windows',agent_version='0.2.10'},rc).upgrade)
          assert(U.resolve({platform='linux',agent_version='0.5.0-beta.4'},rc).upgrade)
          assert(U.resolve({platform='windows',agent_version='0.3.0-beta.4'},rc).upgrade)
          assert(U.resolve({platform='linux',agent_version='bogus'},rc)==nil)
          local malformed={platform='linux',agent_version='0.5.0-beta.4',
            features={'hardware-capabilities-v1'}}
          assert(not U.resolve(malformed,rc).upgrade)
          rc.targets.linux.arm64='0.5.0-rc.2'
          assert(not U.inventory_valid(rc))
          rc.targets.linux.arm64='0.5.0-beta.5'
          assert(not U.inventory_valid(rc))
          rc.targets.linux.arm64=nil
          assert(not U.inventory_valid(rc))
        """)

    def test_malformed_and_wrong_track_inventory(self):
        self.run_lua(r"""
          assert(U.inventory_valid({track='stable',targets={}}))
          assert(U.inventory_valid({track='beta',targets={linux={arm64='0.5.0-beta.2'}}}))
          local cases={
            {}, {track='rc',targets={}}, {track='stable',targets=false},
            {track='stable',targets={linux={amd64='0.5.0-beta.1'}}},
            {track='beta',targets={linux={amd64='0.5.0'}}},
            {track='beta',targets={linux={arm64='0.5.0-rc.1'}}},
            {track='stable',targets={windows={arm64='0.3.0'}}},
            {track='stable',targets={linux={amd64='0.05.0'}}},
            {track='stable',targets={linux={amd64={version='0.5.0'}}}},
            {track='stable',targets={other={amd64='0.5.0'}}},
            {track='stable',targets={},verified=true},
          }
          for _,inventory in ipairs(cases) do
            assert(not U.inventory_valid(inventory))
            local r=U.resolve({platform='linux',agent_version='0.4.9'},inventory)
            assert(r.current=='0.4.9' and r.available=='0.4.9' and not r.upgrade and not r.target)
          end
        """)

    def test_profile_selection_shared_policy_vectors(self):
        cases = json.loads((ROOT / "shared/hardware-capabilities-v1-fixtures.json").read_text())["cases"]
        for case in cases:
            with self.subTest(case=case["name"]):
                info = case["info"]
                valid = case["classification"] in ("valid", "invalid-update-target")
                hw = info.get("hardware", {}) if valid else {}
                nowake = (info.get("platform") == "linux" and
                          hw.get("wake_on_lan") == "unsupported" and hw.get("suspend") == "unsupported")
                admissible = info.get("platform") == "linux" and valid
                self.run_lua("local info=" + lua_value(info) + "\n" +
                    "assert(Q.explicit_nowake(info)==" + lua_value(nowake) + ")\n" +
                    "assert(Q.migration_admissible(info)==" + lua_value(admissible) + ")\n")

    def test_windows_profile_migration_waits_for_physical_acceptance(self):
        self.run_lua(r"""
          local windows={platform='windows',features={'hardware-capabilities-v1'},
            hardware={wake_on_lan='supported',suspend='supported'}}
          assert(Q.select('windows',windows,false)=='computer-host-windows')
          assert(not Q.migration_admissible(windows))
          local linux={platform='linux',features={'hardware-capabilities-v1'},
            hardware={wake_on_lan='supported',suspend='unknown'}}
          assert(Q.migration_admissible(linux))
          local malformed={platform='linux',features={'hardware-capabilities-v1'},
            hardware={wake_on_lan='unsupported'}}
          assert(not Q.migration_admissible(malformed))
        """)

    def test_profile_restriction_is_not_architecture_or_power_setting(self):
        self.run_lua(r"""
          local marker={'hardware-capabilities-v1'}
          local function info(platform,wol,suspend,arch,actions)
            return {platform=platform,features=marker,power_actions=actions,
              hardware={wake_on_lan=wol,suspend=suspend,architecture=arch,
                        architecture_state='supported',userspace_bits=64}}
          end
          local pi=info('linux','unsupported','unsupported','arm64',{})
          assert(Q.select('linux',pi,false)==Q.NOWAKE_PROFILE)
          local malformed_target=info('linux','unsupported','unsupported','mips',{})
          malformed_target.agent_version='0.5.0-beta.1'
          assert(Q.select('linux',malformed_target,false)==Q.NOWAKE_PROFILE)
          local target=U.resolve(malformed_target,{track='beta',targets={linux={
            amd64='0.5.0-beta.2',arm64='0.5.0-beta.2'}}})
          assert(target.current=='0.5.0-beta.1' and not target.upgrade and not target.target)
          assert(Q.select('linux',info('linux','unsupported','unsupported','amd64',{'shutdown'}),false)==Q.NOWAKE_PROFILE)
          assert(Q.select('linux',info('linux','unknown','unknown','arm64',{}),false)=='computer-host-linux')
          assert(Q.select('linux',info('linux','unsupported','unknown','arm64',{}),false)=='computer-host-linux')
          assert(Q.select('linux',info('linux','unsupported','supported','arm64',{}),false)=='computer-host-linux')
          assert(Q.select('linux',info('linux','supported','unsupported','amd64',{}),false)=='computer-host-linux')
          assert(Q.select('linux',{platform='linux',power_actions={}},false)=='computer-host-linux')
          assert(Q.select('linux',nil,true)==Q.NOWAKE_PROFILE)
          assert(Q.select('linux',info('linux','supported','supported','amd64',{}),true)==Q.NOWAKE_PROFILE)
          assert(Q.select('windows',pi,true)=='computer-host-windows')
          assert(Q.select(nil,pi,true)==nil)
          assert(Q.select('unknown',pi,true)==nil)
        """)


if __name__ == "__main__":
    unittest.main()
