#!/usr/bin/env bash
# No network, hub access, SDK or extra Lua modules required.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
LUA_BIN="${LUA_BIN:-lua5.3}"
"$LUA_BIN" -e 'assert(_VERSION == "Lua 5.3", "expected Lua 5.3, got " .. _VERSION)'
"$LUA_BIN" -v
# loadfile compiles without executing; check all Lua files, including future driver code.
while IFS= read -r -d '' file; do
  P100_SYNTAX_FILE="$file" "$LUA_BIN" -e 'assert(loadfile(assert(os.getenv("P100_SYNTAX_FILE"))))'
done < <(find . -type f -name '*.lua' -print0)
"$LUA_BIN" test/test_fixtures.lua
"$LUA_BIN" test/test_protocol.lua
"$LUA_BIN" test/test_engine.lua
"$LUA_BIN" test/test_preferences.lua
"$LUA_BIN" test/test_sender.lua
"$LUA_BIN" test/test_reporting_experiment.lua
"$LUA_BIN" test/test_join_reporting.lua
"$LUA_BIN" test/test_mode_read.lua
"$LUA_BIN" test/test_time_service.lua
"$LUA_BIN" test/test_acceleration.lua
"$LUA_BIN" test/test_reset_experiment.lua
"$LUA_BIN" test/test_diagnostics.lua
python3 test/validate_profile.py
bash -n scripts/register_capabilities.sh
python3 test/test_capability_readback.py
"$LUA_BIN" test/test_events_adapter.lua
