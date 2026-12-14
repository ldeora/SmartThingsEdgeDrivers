"""Run shared D3 wire vectors through the actual Lua hardware parser."""
import ctypes
import json
from pathlib import Path
import unittest

from lua_runtime import load_lua

ROOT = Path(__file__).resolve().parents[1]


def lua_value(value):
    # Encode bytes with fixed-width decimal Lua escapes (including UTF-8).
    # JSON null is represented as nil in these decoded-table fixtures.
    if value is None:
        return "nil"
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, str):
        return '"' + "".join(f"\\{b:03d}" for b in value.encode("utf-8")) + '"'
    if isinstance(value, (int, float)):
        return repr(value)
    if isinstance(value, list):
        return "{" + ",".join(lua_value(v) for v in value) + "}"
    if isinstance(value, dict):
        return "{" + ",".join(f"[{lua_value(k)}]={lua_value(v)}" for k, v in value.items()) + "}"
    raise TypeError(type(value))


class HardwarePolicyTests(unittest.TestCase):
    def run_lua(self, body):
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
        prefix = ("package.path=" + lua_value(str(ROOT / "edge-driver/src/?.lua") + ";") +
                  "..package.path\nlocal P=require 'computerhost.hardware_policy'\n")
        vm = lib.luaL_newstate()
        try:
            lib.luaL_openlibs(vm)
            status = lib.luaL_loadstring(vm, (prefix + body).encode())
            if status == 0:
                status = lib.lua_pcallk(vm, 0, 0, 0, 0, None)
            error = lib.lua_tolstring(vm, -1, None).decode(errors="replace") if status else ""
            self.assertEqual(status, 0, error)
        finally:
            lib.lua_close(vm)

    def test_shared_contract_vectors(self):
        cases = json.loads((ROOT / "shared/hardware-capabilities-v1-fixtures.json").read_text())["cases"]
        expected_targets = {
            "legacy-linux": "legacy", "startup-unknown": "unknown",
            "pi-monitoring": "reported", "pi-enabled": "reported",
            "pc-supported": "reported", "pc-monitoring": "reported",
            "arm64-32bit-userspace": "out-of-scope", "unsupported-target": "unsupported",
            "optional-fields-omitted": "unknown",
            "architecture-without-state": "unknown",
            "marker-missing-object": "invalid", "marker-wrong-object-type": "invalid",
            "marker-missing-wol": "invalid", "marker-wrong-policy-type": "invalid",
            "marker-unknown-policy-value": "invalid", "valid-policy-invalid-target": "invalid",
            "valid-policy-conflicting-target": "invalid", "unmarked-hardware-is-legacy": "legacy",
            "explicit-wol-denial-with-contradictory-target": "reported",
            "pc-suspend-action-capability-conflict": "reported",
            "unknown-additive-hardware-key": "reported",
        }
        self.assertEqual(set(expected_targets), {c["name"] for c in cases})
        for case in cases:
            with self.subTest(case=case["name"]):
                info = case["info"]
                valid = case["classification"] in ("valid", "invalid-update-target")
                hw = info.get("hardware", {}) if valid else {}
                self.run_lua("local r=P.parse(" + lua_value(info) + ")\n" +
                    "assert(r.classification==" + lua_value(case["classification"]) + ")\n" +
                    "assert(r.policy_valid==" + lua_value(valid) + ")\n" +
                    "assert(r.target_state==" + lua_value(expected_targets[case["name"]]) + ")\n" +
                    "assert(r.wake_on_lan==" + lua_value(hw.get("wake_on_lan")) + ")\n" +
                    "assert(r.suspend==" + lua_value(hw.get("suspend")) + ")\n" +
                    ("assert(r.architecture==nil and r.userspace_bits==nil)\n"
                     if case["classification"] == "invalid-update-target" else "") +
                    ("assert(r.architecture==nil and r.architecture_state=='unknown' and r.userspace_bits==64)\n"
                     if case["name"] == "architecture-without-state" else ""))

    def test_exact_marker_and_untrusted_shapes(self):
        self.run_lua(r"""
          local marker='hardware-capabilities-v1'
          local hw={wake_on_lan='unsupported',suspend='unsupported'}
          local function check(f,h,expected)
            local v=P.parse({features=f,hardware=h})
            assert(v.classification==expected)
            if expected~='valid' then assert(not v.policy_valid and v.wake_on_lan==nil) end
          end
          check(nil,hw,'legacy')
          check({},hw,'legacy')
          check({'prefix-'..marker},hw,'legacy')
          check({marker..' '},hw,'legacy')
          check(marker,hw,'malformed-policy')
          check(false,hw,'malformed-policy')
          check({[1]=marker,[3]='metrics'},hw,'malformed-policy')
          check({[marker]=true},hw,'malformed-policy')
          check({marker,false},hw,'malformed-policy')
          check({'health',false},hw,'malformed-policy')
          check({[1]='health',[3]='metrics'},hw,'malformed-policy')
          check({marker},{wake_on_lan='unsupported',suspend='unsupported',[1]=true},'malformed-policy')
          check({marker},{wake_on_lan='Unsupported',suspend='unsupported'},'malformed-policy')
          check({marker},{wake_on_lan='unsupported',suspend={}},'malformed-policy')
          check({marker},hw,'valid')
          assert(P.parse(false).classification=='malformed-policy')
        """)

    def test_optional_target_and_model_boundaries(self):
        self.run_lua(r"""
          local function parse(fields)
            local hw={wake_on_lan='unsupported',suspend='unknown'}
            for k,v in pairs(fields) do hw[k]=v end
            return P.parse({features={'hardware-capabilities-v1'},hardware=hw})
          end
          for _,bad in ipairs({
            {architecture='x86_64'}, {architecture=true},
            {architecture_state='supported'}, {architecture_state='maybe'},
            {architecture='amd64',architecture_state='unknown'},
            {architecture='arm64',architecture_state='unsupported'},
            {userspace_bits='64'}, {userspace_bits=0}, {userspace_bits=64.5},
            {userspace_bits=false}
          }) do
            local r=parse(bad)
            assert(r.policy_valid and r.wake_on_lan=='unsupported')
            assert(r.classification=='invalid-update-target' and r.target_state=='invalid')
            assert(r.architecture==nil and r.userspace_bits==nil)
          end
          for _,arch in ipairs({'amd64','arm64'}) do
            local unknown=parse({architecture=arch})
            assert(unknown.policy_valid and unknown.wake_on_lan=='unsupported')
            assert(unknown.target_state=='unknown' and unknown.architecture_state=='unknown')
            assert(unknown.architecture==nil and unknown.userspace_bits==nil)
            local narrow=parse({architecture=arch,userspace_bits=32})
            assert(narrow.target_state=='out-of-scope' and narrow.architecture==nil)
            local reported=parse({architecture=arch,architecture_state='supported',userspace_bits=64})
            assert(reported.target_state=='reported' and reported.architecture==arch)
            assert(reported.architecture_state=='supported' and reported.userspace_bits==64)
          end
          assert(parse({userspace_bits=32}).target_state=='out-of-scope')
          assert(parse({architecture_state='unsupported'}).target_state=='unsupported')
          assert(parse({architecture_state='unknown'}).target_state=='unknown')
          for _,label in ipairs({'',' leading','trailing ',string.rep('x',256),
                                   'a'..string.char(0),'a'..string.char(127),'a'..string.char(195,169),false}) do
            local r=parse({model=label})
            assert(r.model==nil and r.policy_valid)
          end
          assert(parse({model=string.rep('x',255)}).model==string.rep('x',255))
          assert(parse({model='Pi fixture'}).model=='Pi fixture')
          assert(parse({future={unrecognized=true}}).policy_valid)
        """)


if __name__ == "__main__":
    unittest.main()
