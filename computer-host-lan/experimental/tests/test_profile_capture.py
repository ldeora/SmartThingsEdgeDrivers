"""Private capture staging and real Lua projection; never use a real hub."""
import importlib.util
import io
from contextlib import redirect_stderr
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tests"))
import test_lua_hardware_policy as harness

spec = importlib.util.spec_from_file_location(
    "stage_profile_capture", ROOT / "experimental/scripts/stage_profile_capture.py")
stage = importlib.util.module_from_spec(spec)
spec.loader.exec_module(stage)


class CaptureTests(unittest.TestCase):
    def run_lua(self, code):
        path = str(ROOT / "experimental/profile-capture/?.lua") + ";"
        harness.HardwarePolicyTests.run_lua(
            self, "package.path=" + harness.lua_value(path) +
            "..package.path\nlocal M=require 'profile_capture'\n" + code)

    def test_projection_preserves_keys_types_and_unexpected_capability(self):
        self.run_lua(r"""
          local p={id='11111111-2222-4333-8444-555555555555',components={
            main={id='main',capabilities={
              switch={id='switch',version=1},
              healthCheck={id='healthCheck',version='2'},
              extra={id='other',version=false,secret='never-log-me'}
            }}, [2]={id=false,capabilities={}}, strange='private value'
          }, name='computer-host-linux', preferences={secret='never-log-me'},
            unexpected='never-log-me'}
          local lines=M.lines(p)
          local all=table.concat(lines,'\n')
          assert(lines[1]:find('profile_id=string:11111111',1,true))
          assert(lines[1]:find('profile_name=string:computer-host-linux',1,true))
          assert(all:find('TOP profile_key=string:name value_type=string',1,true))
          assert(all:find('TOP profile_key=string:preferences value_type=table',1,true))
          assert(all:find('TOP profile_key=string:unexpected value_type=string',1,true))
          assert(all:find('capability_key=string:healthCheck id=string:healthCheck version=string:2',1,true))
          assert(all:find('component_key=number:2 id=boolean:false',1,true))
          assert(all:find('component_key=string:strange entry=string',1,true))
          assert(all:find('version=boolean:false',1,true))
          assert(not all:find('never-log-me',1,true) and not all:find('private value',1,true))
          assert(lines[#lines]=='END rows=9')
          local output={}
          assert(M.capture({profile=p,preferences={token='secret'}},function(line)
            output[#output+1]=line end))
          assert(#output==#lines and output[1]:find('CHL_PROFILE_CAPTURE BEGIN',1,true)==1)
        """)

    def test_name_absent_indexed_and_invalid_top_level_fields(self):
        self.run_lua(r"""
          local id='11111111-2222-4333-8444-555555555555'
          local p={id=id,components={}}
          assert(M.lines(p)[1]:find('profile_name=nil:<no-value>',1,true))
          setmetatable(p,{__index={name='computer-host-linux'}})
          local indexed=M.lines(p)
          assert(indexed[1]:find('profile_name=string:computer-host-linux',1,true))
          assert(indexed[2]=='END rows=0')
          p.name='unsafe name\nprivate'
          p[7]={secret='never-log-me'}
          p['unsafe\nkey']='never-log-me'
          local lines=M.lines(p)
          local all=table.concat(lines,'\n')
          assert(lines[1]:find('profile_name=string:<redacted>',1,true))
          assert(all:find('TOP profile_key=number:7 value_type=table',1,true))
          assert(all:find('TOP profile_key=string:<redacted> value_type=string',1,true))
          assert(not all:find('never-log-me',1,true) and not all:find('private',1,true))
          assert(lines[#lines]=='END rows=3')
          for n=1,97 do p['top'..n]=true end
          local logs={}
          assert(not M.capture({profile=p},function(line) logs[#logs+1]=line end))
          assert(#logs==1 and logs[1]=='CHL_PROFILE_CAPTURE ERROR projection refused')
        """)

    def test_staging_cli_explains_known_refusal_without_raw_external_errors(self):
        for error,expected in (
                (stage.StageRefusal("use a clean reviewed checkout"),
                 "use a clean reviewed checkout"),
                (stage.StageRefusal("published profile blob mismatch"),
                 "published profile blob mismatch"),
                (ValueError("private external error"), "ValueError"),
                (OSError("private external error"), "OSError")):
            with self.subTest(expected=expected), mock.patch.object(
                    sys, "argv", ["stage", "--profile", "linux", "--stage", "/unused"]), \
                    mock.patch.object(stage, "stage", side_effect=error):
                stderr=io.StringIO()
                with redirect_stderr(stderr), self.assertRaises(SystemExit) as exc:
                    stage.main()
                self.assertEqual(exc.exception.code,1)
                self.assertEqual(stderr.getvalue(),
                                 "Profile capture staging refused: "+expected+"\n")

    def test_malformed_and_oversize_projection_refuses_raw_values(self):
        self.run_lua(r"""
          local p={id='not a uuid secret',components={
            ['bad\nprivate']={id='private value',capabilities={
              switch={id='switch',version=string.rep('f',64)}
            }}}}
          local all=table.concat(M.lines(p),'\n')
          assert(all:find('profile_id=string:<redacted>',1,true))
          assert(all:find('component_key=string:<redacted>',1,true))
          assert(all:find('version=string:<redacted>',1,true))
          assert(not all:find('private',1,true))
          assert(M.lines(nil)[2]=='END incomplete')
          assert(M.lines({components=false})[2]=='END incomplete')
          for n=1,97 do p.components['c'..n]={id='x',capabilities={}} end
          local logs={}
          assert(not M.capture({profile=p},function(line) logs[#logs+1]=line end))
          assert(#logs==1 and logs[1]=='CHL_PROFILE_CAPTURE ERROR projection refused')
        """)

    def test_all_published_profile_blobs_and_offline_stage(self):
        # Immutable legacy snapshots are independently hash-pinned to rc.5;
        # current production profiles intentionally evolve in D8c2.
        for kind,(name,expected) in stage.PROFILES.items():
            with self.subTest(kind=kind), tempfile.TemporaryDirectory() as directory:
                raw=(ROOT / "experimental/profile-capture/legacy-profiles" /
                     (name+".yaml")).read_bytes()
                self.assertEqual(stage.blob_id(raw),expected)
                current=(ROOT / "edge-driver/profiles" / (name+".yaml")).read_bytes()
                self.assertNotEqual(current,raw)
                output=Path(directory)/"capture"
                def git(*args):
                    if args[0]=="show":
                        self.assertEqual(args[1],stage.RC5+
                            ":computer-host-lan/edge-driver/profiles/"+name+".yaml")
                        return raw
                    if args[0]=="status":
                        return b""
                    if args==("rev-parse","HEAD"):
                        return b"a"*40+b"\n"
                    self.assertEqual(args,("rev-parse","--show-toplevel"))
                    return str(ROOT.parent).encode()+b"\n"
                with mock.patch.object(stage,"git",side_effect=git):
                    receipt=stage.stage(kind,output)
                    self.assertEqual((output/"driver/profiles"/(name+".yaml")).read_bytes(),raw)
                    self.assertEqual(json.loads((output/"receipt.json").read_text()),receipt)
                    expected_key = f"computer-host-lan-capture-{kind}"
                    self.assertEqual(receipt["package_key"], expected_key)
                    allowed_package_key_chars = set(
                        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
                        "0123456789 _/-()[]{}."
                    )
                    self.assertTrue(set(receipt["package_key"]) <= allowed_package_key_chars)
                    self.assertLessEqual(len(receipt["package_key"]), 36)
                    self.assertNotEqual(receipt["package_key"], "computer-host-lan")
                    self.assertEqual(receipt["diagnostic_checkout"],"a"*40)
                    self.assertEqual(set(receipt["files"]),{
                        "config.yaml","src/init.lua","src/profile_capture.lua",
                        "profiles/"+name+".yaml"})
                    for path,digest in receipt["files"].items():
                        self.assertEqual(stage.hashlib.sha256(
                            (output/"driver"/path).read_bytes()).hexdigest(),digest)
                    with self.assertRaisesRegex(ValueError,"new"):
                        stage.stage(kind,output)
                    with self.assertRaisesRegex(ValueError,"outside repository"):
                        stage.stage(kind,ROOT/"not-created-capture")
                with mock.patch.object(stage,"git",return_value=b"changed"):
                    with self.assertRaisesRegex(ValueError,"blob mismatch"):
                        stage.read_profile(kind)

    def test_fixture_driver_creates_only_once_and_never_touches_other_devices(self):
        code=stage.TEMPLATE.replace("@KIND@","linux").replace("@PROFILE@","computer-host-linux")
        self.run_lua(r"""
          local template,logs,calls=nil,{},0
          package.loaded['st.driver']=function(_,t) template=t; return {run=function()end} end
          local function log(line) logs[#logs+1]=line end
          package.loaded.log={info=log,warn=log,error=log}
          local devices={}
          local driver={get_devices=function() return devices end,
            try_create_device=function(_,m)
              calls=calls+1
              assert(m.device_network_id=='chl-profile-capture-linux-v1')
              assert(m.profile=='computer-host-linux' and m.type=='LAN')
              assert(m.external_id==nil)
            end}
        """+code+r"""
          assert(template.capability_handlers==nil)
          assert(template.lifecycle_handlers.added==nil)
          assert(template.lifecycle_handlers.removed==nil)
          local other={device_network_id='real-device',
            profile={id='private value',components={}}}
          devices={other}
          template.discovery(driver,nil,function() return true end)
          assert(calls==0)
          template.lifecycle_handlers.init(driver,other)
          assert(#logs==1 and logs[1]=='CHL_PROFILE_CAPTURE refused non-fixture device')
          devices={}
          template.discovery(driver,nil,function() return false end)
          assert(calls==0)
          template.discovery(driver,nil,function() return true end)
          template.discovery(driver,nil,function() return true end)
          assert(calls==1)
          local fixture={device_network_id='chl-profile-capture-linux-v1',
            profile={id='11111111-2222-4333-8444-555555555555',components={}}}
          template.lifecycle_handlers.init(driver,fixture)
          assert(logs[2]:find('CHL_PROFILE_CAPTURE BEGIN',1,true)==1)
          assert(logs[3]=='CHL_PROFILE_CAPTURE END rows=0')
        """)


if __name__=="__main__":
    unittest.main()
