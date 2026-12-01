# Computer Host LAN — External Code-Quality Review

Review of the `computer-host-lan` directory on `main`, compared against the published `computer-host-lan-v1.0.0-rc.2` release. Security was not the main focus; it is covered only where it affects correctness or robustness.

## Scope and method

- **Scope:** everything under `computer-host-lan/` and nothing else in the repository.
- **Baseline:** the `computer-host-lan-v1.0.0-rc.2` tag shares no history with current `main` in the clone used for this review, so the rc.2 tree was compared directly against `main`. The runtime code on `main` is the same as the published rc.3. Everything since rc.3 is documentation and release metadata, apart from two lines in the `.iss`.
- **Test runs:**
  - All 756 Python and Lua tests pass when run the way CI runs them (`python -m unittest discover -s tests` from `computer-host-lan/`, with Lua 5.4 installed).
  - `go test ./...` and `go vet ./...` are clean for `linux-installer`.
  - The C# agent and its tests were not built or run, because they need .NET on Windows.

---

# 1. Executive Summary

**The runtime code is in good shape.** That means the Edge driver (about 1.5k lines of Lua), the Linux agent and power helper (about 900 lines of Python) and the Windows agent (about 1.1k lines of C#). The code is defensive and small, with comments that mostly match it. The driver's power-state logic in `state.lua` is conservative and covered by tests. The HMAC handshake is the same in Lua, Python and C#, and one shared test vector checks all three. No blockers were found in discovery, health polling, telemetry or the signed power commands.

**The quality risk is now in the installers, not the product.** The Linux installer ships about 15k lines (8.6k Go plus 6.5k Python), against 3.6k lines of runtime code. On top of that there are about 4.1k lines of experimental modules that never ship. The one High finding is in the installer's default path: an upgrade or repair that keeps power control on can leave the agent starting with an old Python interpreter.

**Linux and Windows have drifted apart in several places.** The main ones are:
- what the CPU percentage means;
- when power commands are advertised;
- when suspend is acknowledged;
- how challenge rate limits are counted;
- four separate hub-IPv4 checks on the Windows side that disagree with each other.

Most of this is small, but each item makes the two platforms behave differently for the same SmartThings device.

**Changes since rc.2.**
- The driver changes (endpoint must be confirmed before use, shutdown grace period, remembered Stopped/Suspended, overall HTTP deadline) are improvements. No regressions were found in the power-state logic.
- The Windows agent now checks folder and file permissions at startup (`StateProtection.cs` is new since rc.2), using a different rule set from the installer's. This is a new way for the service to fail to start that rc.2 did not have.
- The faster command acknowledgement was applied to the switch but not to the momentary Wake button.

**Distance to stable:** one High and eight Medium findings. None needs a redesign. A focused rc.4 that fixes the High, closes the Windows install failure paths and aligns the cross-platform behaviour would put the code at a quality an outside team would accept for 1.0.0.

---

# 2. Critical Code-Quality Findings

### F1. Keeping power control on during an upgrade or repair keeps a stale `ExecStart` — **High**

**Where**
- `scripts/install_core.py:536-539` (`generate_plan`, the `is_existing_power` branch)
- `agent/systemd/enable-power.conf:3-4`
- `scripts/installer_transaction.py:1314-1344`
- The default is "preserve" in `linux-installer/cli.go:64` and `linux-installer/install_ui.go:200`
- The same files are copied under `linux-installer/bundle/`

**What is wrong**
- The power drop-in turns on power control by replacing `ExecStart` completely: it clears it, then repeats the whole command line with the Python path and `--enable-power-control`.
- When the power choice is "preserve" (the default), the drop-in is deliberately left untouched. `tests/test_installer_api.py:124-131` asserts that it is.
- The new base unit gets the newly selected interpreter, but the old drop-in still overrides it. Checked against `generate_plan`: with `python_bin=/usr/bin/python3.12` the base unit says python3.12, the drop-in is not in the plan, and the kept drop-in still says python3.11.

**Why it matters**
- `installer_root.py` picks the interpreter each run (python3, then python3.14 down to python3.10). After a distro upgrade removes the old interpreter, the default upgrade or repair writes a correct base unit but the agent still tries the missing interpreter. Install verification fails and the installer rolls back.
- So "repair" fails in exactly the case it exists for, unless the user knows to pick "enable" instead.
- Any future change to the base `ExecStart` (a new flag, a new path) will silently never reach hosts that have power control on.

**Fix**
- Stop overriding `ExecStart` for power. Use an environment variable in the drop-in (`Environment=LINUX_HOST_ENABLE_POWER=1`), read by the agent. The WOL drop-in already works this way with `LINUX_HOST_WOL_INTERFACE`.
- Until then, treat a drop-in that matches the project template (whatever interpreter it names) as project-owned and regenerate it on preserve.
- Add a fixture test: upgrade with power preserved and a different `python_bin`, then check that the effective `ExecStart` uses the new interpreter.

### F2. The Windows installer and agent apply two different permission policies to the state folder — **Medium** (new since rc.2)

**Where**
- Agent: `windows-agent/ComputerHost.WindowsAgent/StateProtection.cs:49-50, 59-88`
- Installer: `windows-agent/scripts/Install-WindowsAgent.ps1:132-144` and `Assert-TrustedStateEntry` (around 158-210, `$agentFileSids` at 196)

**What is wrong**

The two rule sets disagree:
- **Who may own a file.** The installer accepts the current elevated user and any member of the local Administrators group. The agent's `IsAdmin` accepts only BUILTIN\Administrators and SYSTEM.
- **Explicit LocalService permissions.** The installer allows them on files the agent creates. The agent rejects any LocalService allow entry.
- **Unusual permission entries.** The agent rejects callback and non-standard entries; the installer does not check for them.
- **Rights on the control key.** The agent requires the service to have read-only access to `control-token`; the installer never checks those rights.

**Why it matters**
- The installer can approve existing state, start the service, and then the agent refuses to start because its stricter check fails.
- In Setup, that shows up as a failed health gate followed by a rollback to the old version, with no clear reason given.
- This is classic duplicated logic that has drifted. It came in with rc.3, because the agent did not check permissions at startup in rc.2.

**Fix**
- Make the agent the single authority. Add a read-only `--validate-state` mode to the agent and have `Install-WindowsAgent.ps1 -ValidateOnly` call it, or at least share one set of test cases that both implementations must pass.
- Either the installer should rewrite owners and permissions into the agent's accepted form before starting the service, or the agent should accept exactly what the installer approves.

### F3. "CPU usage" means different things on Linux and Windows — **Medium**

**Where**
- `agent/linux_host_agent.py:316-326` (`MetricsSampler.sample`)
- `windows-agent/ComputerHost.WindowsAgent/WindowsMetrics.cs:125-138` (`CpuSamplingService`)

**What is wrong**
- **Linux** reports the average since the previous `/v2/metrics` request from *any* client. That is about 60 s with default settings. It returns null on the first request after a restart, and any other caller resets the window: diagnostics, smoke scripts, a second hub.
- **Windows** reports a snapshot of the last 2 seconds, sampled in the background.

**Why it matters**
- Both feed the same custom attribute, `computerCpuUsage.cpuUsage`.
- A routine such as "CPU above 80 %" fires on short spikes on Windows and barely ever on Linux.
- The protocol doc only says "Total CPU utilization, percent", so the difference is undocumented.

**Fix**
- Pick one meaning: a fixed background sampling window, say 5–10 s, on both agents.
- On Linux, move sampling into a daemon thread so that request timing and other clients no longer affect the value.
- Document the window in `docs/reference/protocol.md`.

### F4. The Linux agent advertises power commands without checking the helper is there — **Medium**

**Where**
- `agent/linux_host_agent.py:557-564` (`AgentState.info`)
- Compare Windows `PowerAuthentication.cs:77-111` (`PowerConfiguration`) and `Program.cs:40-41`

**What is wrong**
- Linux lists `power_actions` and `power-control` whenever `--enable-power-control` is set. It does not check that the helper socket exists or is reachable.
- Windows lists them only after the key and the shutdown privilege have been checked ("Preflight optional power privileges before advertising actions").

**Why it matters**
- If the socket unit is disabled or broken, the Edge driver lets the user send a command, the agent accepts the signed request, and only then replies 503 "power helper unavailable".
- The user sees a power control that looks available but fails every time. The two platforms report availability differently.

**Fix**
- In `info()`, advertise actions only when the helper socket exists and is a socket (`stat.S_ISSOCK`). Optionally cache a successful probe.
- Keep 503 for failures that happen at request time.

### F5. Windows install failures can leave the service stopped or half-installed — **Medium**

**Where**
- `windows-agent/installer/ComputerHostLAN.iss:1124-1186` (`CurStepChanged`)
- `windows-agent/scripts/Prepare-WindowsAgentUpgrade.ps1:16`
- `windows-agent/scripts/Restore-WindowsAgentUpgrade.ps1:12`
- `windows-agent/scripts/Install-WindowsAgent.ps1:263` (`Stop-Service`) and `:352` (token check)

**What is wrong**

There are two failure paths:
- **Fresh Setup install.**
  - `Prepare-WindowsAgentUpgrade.ps1` returns success without making a snapshot (there is no existing service), so `UpgradePrepared` becomes true.
  - If the service install or the health gate then fails, `FinishUpgrade('Restore')` does nothing, because there is no snapshot folder.
  - The registered service, the firewall rule, the files and the Add/Remove Programs entry all stay behind, and Setup exits with code 17.
- **ZIP / PowerShell upgrade.**
  - `Install-WindowsAgent.ps1` stops the service, copies the new files, rewrites `appsettings.json`, and only then checks that the existing `control-token` is valid.
  - Any error after line 263 (invalid token, firewall cmdlet failure) leaves the service stopped on the new binaries, with no rollback and no restart.

**Why it matters**

Failures that can be recovered automatically become manual clean-up work, and the system is left in an inconsistent state.

**Fix**
- **Fresh install:** on failure, call `Uninstall-WindowsAgent.ps1 -KeepProgramFiles` and tell the user to remove the app entry.
- **PowerShell path:**
  - Move every read-only check (token format, port, config parse) into the `-ValidateOnly` phase before `Stop-Service`.
  - Wrap the steps that change things in `try/catch` and restart the previous service on failure.

### F6. Linux acknowledges suspend at a different point than Windows, and the reply can be lost — **Medium** (needs a physical check)

**Where**
- `agent/power_helper.py:95-107`
- `windows-agent/ComputerHost.WindowsAgent/WindowsPowerOperations.cs:152-172` (3 s delay at :161)

**What is wrong**
- **Linux:** the helper runs `systemctl --no-block suspend`, then sends `OK`, and only then does the agent write its HTTP 202.
- **Windows:** the agent deliberately waits 3 s before suspending, because "Suspend takes effect immediately and may prevent the HTTP response from reaching the hub."
- **Shutdown and reboot:** Linux replies first and then waits 1 s. Suspend on Linux has no such delay.

**Why it matters**
- If the freeze wins the race, the driver sees a timeout, logs a rejection, records no pending action and never shows "Suspending".
- With the defaults, the result is "Unreachable" and an inferred Off instead of "Suspended".
- The comment's own reasoning says Windows has this risk; nothing says why Linux does not.

**Fix**
- Either ack first and delay about 1–2 s on Linux, as for shutdown (losing immediate error reporting for suspend),
- or keep the current order and state in `architecture.md` why Linux is safe, backed by a physical measurement.
- Whichever you choose, add a driver test for "POST timed out, then the host went silent".

### F7. Duplicated validation in the Windows installer has drifted — **Medium**

**Hub IPv4 check: four implementations, with different rules**
- Link-local 169.254.0.0/16 is **accepted** by:
  - `Install-WindowsAgent.ps1:33-40` (`Test-HubIPv4`)
  - `ComputerHostLAN.iss:91-119` (`IsValidIPv4`)
- It is **rejected** by:
  - `Set-WindowsHubAddress.ps1:4-13`
  - `HubDiscovery/Program.cs:13-24` (`ValidIp`)
- As a result, the GUI or ZIP install accepts a hub address that the "hub moved" script later refuses to set.

**Port parsing: four implementations, with different failure behaviour**
- These throw on an invalid port:
  - `Program.cs:13`
  - `Install-WindowsAgent.ps1` (the listen-port block before the firewall rule)
  - `Check-WindowsAgentHealth.ps1:13-15`
- `ComputerHostLAN.iss:466-492` (`AgentPort`) hand-parses the lowercased JSON and silently falls back to 8765. The connect page then health-checks the wrong port.

**Firewall rule name**
- The literal `'ComputerHostAgent-TCP8765'` appears in 7 files.
- The port can be configured, so the name is wrong whenever the port is changed.

**Fix**
- Put these in one dot-sourced `Common.ps1` (IPv4 rules, port reading, rule name) and have the `.iss` call it, as it already does for inspection.
- Pick a single IPv4 rule. Rejecting link-local everywhere is the safer choice.

### F8. About 4,100 lines of experimental code sit in the release tree but never ship — **Medium** (maintainability)

**Where**

These are not in `linux-installer/bundle/scripts/` and nothing shipped imports them:
- `scripts/restore_adopt_*.py` (7 files)
- `scripts/wol_fs_acceptance.py`, `wol_fs_identity.py`, `wol_inspect.py`, `wol_plan.py`, `wol_preflight.py`, `wol_publication.py`

Together they come to about 4.1k lines, plus about 4.05k lines of tests.

**Related problems**
- `docs/reference/linux-installer.md:252` names only `restore_adopt_*` and `wol_fs_*` as experimental. The four other `wol_*` modules are undocumented.
- Experiment and demo text still sits in shipped code:
  - `linux-installer/main.go:131,225` builds a `-demo` "WIZARD EXPERIMENT" into the release binary.
  - `scripts/installer_api.py:321` is shipped but describes itself as "Experimental read-only … JSON API".
  - `edge-driver/src/computerhost/telemetry.lua:64` has an `EXPERIMENT:` marker.

**Why it matters**
- It doubles the Python surface a reviewer has to read and adds CI time.
- It blurs what 1.0.0 actually contains.
- Two modules both called "WOL plan" exist (shipped `persistent_wol` and the unshipped `wol_plan`), which invites wrong fixes.

**Fix**
- Move the unshipped modules and their tests to an `experimental/` folder that is excluded from release packaging and default discovery, or to a separate branch.
- Remove the experiment wording from shipped code, or put the demo behind a build tag.
- Add a test that every `scripts/*.py` file is either bundled or explicitly listed as tooling.

### F9. Test structure hides failures and checks constants the code doesn't use — **Medium** (testing)

**Monolithic Lua tests**
- `tests/test_lua_driver.py` is a single test method that runs about 200 `assert(...)` calls inside one embedded Lua script.
- The other `test_lua_*.py` files mostly follow the same pattern.
- The first failure stops everything after it, and the error message has no test name.

**Hand-written Windows test harness**
- `windows-agent/ComputerHost.WindowsAgent.Tests/Program.cs` is a console program with a custom `Assert` that throws.
- There are no test boundaries, no partial results and no ability to filter.

**Tests that assert constants production never uses**
- `AgentContract.ServiceType` and `AgentContract.Envelope` (`AgentContract.cs:10,16-20`) are only used by tests: `Tests/Program.cs:35,38` and `tests/test_windows_phase2_source.py:16`.
- The real registration hard-codes the service type and `api="2"` (`MdnsAdvertisingService.cs:56-57,69`).
- A change to the real service type would pass every test.

**Fix**
- Split the Lua scripts into named scenarios, one `subTest` or method each, sharing the mocking setup.
- Move the C# tests to xUnit or MSTest.
- Make `MdnsAdvertisingService` use `AgentContract.ServiceType` and `ApiVersion`, and make every endpoint use `Envelope`.

---

# 3. Component-level Observations

### Edge Driver (`edge-driver/src`)

**Strengths**
- State inference is a pure module (`state.lua`, `presence.lua`).
- Failure reasons are classified before anything is inferred from them.
- Discovery takes care to avoid races (`unchanged()` and the endpoint-confirmed guard).
- No signed POST is ever retried, and response size is bounded.

**Problems**
- **Wake button doesn't match the switch** (`init.lua:400-406`). The momentary Wake always sends a magic packet, records a pending "wake" and shows Starting, even when the agent is reachable. Switch ON in the same situation (`init.lua:323-332`) polls instead. A running host briefly flips to "Starting".
- **ON during a pending suspend or reboot is ignored.** When the agent still answers, `turn_on` only polls, so the host then suspends regardless of the user's ON.
- **Unchanged values are written to persistent storage every poll.** Each successful poll (every 20 s by default) persists host, port, UUID (`discovery.lua:62-68`), the boot ID (`init.lua:149`) and `FIELD_SETTLED=nil` (`init.lua:165`), even when nothing changed. The MAC and broadcast are compared before writing; these are not.
- **Power actions are matched as substrings** (`power.lua:216`): `declared:find(action,1,true)` searches a comma-joined string. Store a set instead.
- **Rediscovery can run twice in one poll.** When the address is unknown, `poll` calls `D.rediscover` and then `failure()` calls it again on every fifth failure.
- **Two uptime attributes disagree.** `uptimeText` changes every minute while `uptimeMinutes` only moves in 5-minute steps (`telemetry.lua:423-432`), so the same capability shows two different values.
- **Temperature support is checked inconsistently.** The temperature range event checks the capability is supported (`telemetry.lua:68-69`); the temperature event itself does not.
- **`api.lua` `within_deadline` relies on cosock internals.** It depends on cosock's undocumented `passthroughbuilder` yield format. It is tested and has a fallback, but it is the most fragile code in the driver. Keep a test that runs on real hub firmware in the release checklist.

### Linux Agent and Installer

**Agent**
- The code is clean and uses only the standard library, with good resource bounds.
- **Idle time:** `parse_cpu_stat` (`linux_host_agent.py:132-143`) counts the `guest` and `guest_nice` columns as well. Those are already included in `user` and `nice`, so CPU is overstated on VM hosts.
- **Rate limiter:** `ChallengeRateLimiter` is a fixed window, and it clears every per-IP window whenever the global window rolls over. The constant's comment (`:42`) and `protocol.md:156-158` both say "rolling minute".
- **Read loops:** the helper reads the request with a single `recv(33)` (`power_helper.py:64`), while the agent carefully loops for the reply (`:536-540`). This is harmless but inconsistent.
- **Timeouts:** the Edge driver (4 s idle / 8 s total), the agent (3.5 s) and the helper (3.0 s / 2.5 s) each define their own timeouts independently. Nothing asserts that their order stays correct.

**Installer**
- The transaction engine and journal are careful and thoroughly tested.
- Its main weaknesses are size (see F8) and the drop-in design (F1).
- The legacy shell entry points (`install-agent.sh`, etc.) are now read-only stubs. They still parse flags such as `--configure-wol` and `--adopt-retained-state` that they then refuse.
- `generate_plan` checks that the `/usr/bin/python3` placeholder exists in `.service` templates, but not in `enable-power.conf`. A template edit would silently produce a broken drop-in.

### Windows Agent and Installer

**Agent**
- The code is well structured, and the mDNS retry logic is testable.
- **`BootSession`:** the Fast Startup limitation is documented. Clock corrections between service restarts can still rotate the boot ID.
- **mDNS:** after one exception from `DnsServiceRegister`, discovery is disabled until the process restarts (rc.2 kept retrying). This is a defensible choice, but log it at Error level rather than Warning.
- **Rate limiting:** `PowerAuthentication.Issue` reuses `MaxPending` (128) to cap the number of tracked sources, mixing two meanings in one constant. Linux uses 256.

**Installer**
- The safety checks are thorough, but the same logic is copied in many places (F7). Examples:
  - `Prepare-WindowsAgentUpgrade.ps1` computes `$programRoot` and `$backup` twice (lines 11-12 / 20-24 / 37-38) and sets `$ErrorActionPreference` twice.
  - The service-ownership check is copied into 4 scripts.
- **Stale wording in shipped code:**
  - `Install-WindowsAgent.ps1:1` still says "Experimental … isolated test PC".
  - `:443` prints "Unsigned development build: use only on a test PC" on **every** install, Setup included.
  - `ComputerHostLAN.iss:2` claims Setup "never modifies ProgramData state", but the script it calls creates the state folder, sets its permissions and writes the control token.
- **Recovery settings:** `sc.exe failure` is only configured on a fresh install. Upgrades from installs that never had it never get it.

### Shared / protocol / state code

- `shared/contract-v2.json` and the three HMAC implementations agree. Paths, header names and nonce and key lengths all match.
- **Error responses differ:**
  - Linux returns JSON error bodies, plus `Retry-After` on 429.
  - Windows returns empty 403, 429 and 503 replies.
  - The protocol allows this, but it should be the same on both.
- **Order of checks differs.** For a disabled host and an unknown action, Linux answers 404 and Windows 403. This is documented, but there is no reason to keep it.
- **Control token creation differs.** Linux always creates the key on first start, even with power disabled. Windows creates it only when power is enabled. This is undocumented.

### Tests

- Coverage of the important paths is broad: 756 Python/Lua tests and about 6k lines of Go tests. They run fast (about 29 s for Python).
- **Weaknesses:**
  - Failures are hard to isolate (F9).
  - Many tests check source text (`assertIn` on code or YAML), which catches structure but not behaviour.
  - The Windows HTTP endpoints are only exercised by `Smoke-WindowsAgent.ps1` in CI.
  - No test covers F1 (preserve with a changed interpreter), F5 (failure paths) or F6 (suspend POST timeout).
- **Running locally:** the suite needs to be started from the project root (it imports `scripts.ci…`). `pytest` started from `tests/` fails to collect three modules. Document this or add a `conftest.py`.

---

# 4. Consistency & Drift

| Topic | Linux | Windows | Docs | Effect |
|---|---|---|---|---|
| CPU % meaning | Average since the last request from any client | 2 s background snapshot | "Total CPU utilization" | Routines behave differently (F3) |
| When power is advertised | CLI flag only | Key and privilege checked first | "depends on host permissions" | Linux shows controls that return 503 (F4) |
| Suspend acknowledgement | After `systemctl` succeeds, no delay | 202 then 3 s delay | Both described | Possible lost 202 on Linux (F6) |
| Challenge rate limit | Fixed window, 256 sources, 120/min global | Sliding window, 128 sources, no global cap | "rolling minute" on both | Doc and code disagree |
| Error bodies / `Retry-After` | JSON + `Retry-After` | Empty | Partly documented | Harder to diagnose |
| Control key created | Always on first start | Only when power is enabled | Not documented | Confusing in support cases |
| State permission policy | — | Installer and agent use different rules | Architecture says "validates" | Upgrade can fail at startup (F2) |
| Hub IPv4 rules | Go installer has its own | 4 variants | — | Link-local accepted, then refused (F7) |
| Port configurable | No (hard-coded in unit, drop-in, Avahi) | Yes (1024–65535) | — | Windows firewall rule name says 8765 regardless |
| Power drop-in | Overrides `ExecStart` | n/a | "Preserve" policy | Stale interpreter on upgrade (F1) |
| Experimental modules | 4 of the unshipped `wol_*` modules not listed | — | Lists only `restore_adopt_*` and `wol_fs_*` | Unclear what ships (F8) |

---

# 5. Prioritized Issue List

---

**Title:** Linux installer: preserving power control keeps a stale ExecStart and interpreter path

**Priority:** High

**Category:** Installer

**Description:**
`enable-power.conf` turns on power control by clearing `ExecStart` and repeating the full command line with the interpreter baked in. The default power choice for upgrade and repair is "preserve", and in that case `generate_plan` (`scripts/install_core.py:536`) leaves the existing drop-in byte for byte. The base unit is rewritten with the newly selected interpreter, but the old drop-in still overrides it.

After a distro upgrade that removes the previously selected `python3.x`, the default repair writes a correct base unit, the agent fails to start with the old interpreter, verification fails and the transaction rolls back. Any future change to the base `ExecStart` also silently skips hosts that have power control on.

**Recommended Solution:**
- Change the power drop-in to `[Service]\nEnvironment=LINUX_HOST_ENABLE_POWER=1` and have the agent read that variable, the same way it reads `LINUX_HOST_WOL_INTERFACE`. Base `ExecStart` then stays the only command line.
- Migration: on install, upgrade or repair, replace a drop-in that matches the old project template (whatever interpreter it names) with the new form.
- Add a fixture test: a preserve upgrade with a changed `python_bin` must produce an effective `ExecStart` that uses the new interpreter.

**Affected Components:**
- `agent/systemd/enable-power.conf`
- `scripts/install_core.py`
- `scripts/installer_transaction.py`
- `agent/linux_host_agent.py`
- The bundle copies of these files
- `tests/test_installer_api.py`

---

**Title:** Windows: installer and agent use different permission rules for the state folder

**Priority:** High

**Category:** Correctness

**Description:**
`StateProtection.cs` is new since rc.2. It checks owners and permission entries on the state folder at agent startup, while `Install-WindowsAgent.ps1` checks the same files under different rules:
- The installer accepts as owner the current admin user and any member of Administrators; the agent accepts only BUILTIN\Administrators and SYSTEM.
- The installer allows explicit LocalService entries on agent files; the agent rejects them.
- Only the agent rejects callback and other non-standard entries, and only the agent requires read-only service access to `control-token`.

The installer can therefore approve state that the agent then refuses at startup. In Setup this shows up as a failed health gate and a rollback, with no clear reason.

**Recommended Solution:**
- Make the agent the single authority. Add a read-only `ComputerHost.WindowsAgent.exe --validate-state` that runs the same `StateProtection` code, and call it from `-ValidateOnly`.
- Failing that, share one table of permission test cases that both the C# tests and the PowerShell tests must pass.
- Normalise owners and permissions into the agent's accepted form before the first service start.

**Affected Components:**
- `windows-agent/ComputerHost.WindowsAgent/StateProtection.cs`
- `windows-agent/scripts/Install-WindowsAgent.ps1`
- `windows-agent/installer/ComputerHostLAN.iss`

---

**Title:** CPU usage means different things on Linux and Windows

**Priority:** Medium

**Category:** Correctness

**Description:**
- The Linux agent reports CPU utilisation averaged since the previous `/v2/metrics` request from any client. It returns null on the first request after a restart, and diagnostics or a second hub reset the window.
- The Windows agent reports a 2-second snapshot sampled in the background.

Both feed the same `computerCpuUsage.cpuUsage` attribute, so the same routine threshold behaves very differently on the two platforms. The protocol reference does not define the measurement window.

**Recommended Solution:**
- Define one measurement window in `docs/reference/protocol.md`, for example a 10-second rolling average.
- Sample in a background thread on Linux (mirroring `CpuSamplingService`), and adjust the Windows window to match.
- While in `parse_cpu_stat`, exclude the `guest` and `guest_nice` columns from the total, since they are already counted in `user` and `nice`.

**Affected Components:**
- `agent/linux_host_agent.py`
- `windows-agent/ComputerHost.WindowsAgent/WindowsMetrics.cs`
- `docs/reference/protocol.md`

---

**Title:** Linux agent advertises power actions even when the power helper is unavailable

**Priority:** Medium

**Category:** Reliability

**Description:**
`AgentState.info()` lists `power_actions` and the `power-control` feature whenever `--enable-power-control` is set. If `linux-host-agent-power.socket` is disabled, failed or missing, the driver still offers the commands. Every signed request is accepted and then answered with 503.

The Windows agent checks that power will actually work before advertising it.

**Recommended Solution:**
- Advertise actions only when the helper socket path exists and is a socket.
- Log once at startup when power is enabled but the helper is missing.
- Keep 503 for failures that happen at request time.

**Affected Components:**
- `agent/linux_host_agent.py`
- `tests/test_agent.py`

---

**Title:** Windows install failures leave the service stopped or half-installed

**Priority:** Medium

**Category:** Installer

**Description:**
- **Fresh Setup install.** `Prepare-WindowsAgentUpgrade.ps1` succeeds without a snapshot, so `FinishUpgrade('Restore')` does nothing when the service install or health gate fails. Setup exits with 17, and the registered service, firewall rule and program files stay behind.
- **ZIP / PowerShell path.** `Install-WindowsAgent.ps1` stops the service (line 263), copies new files and rewrites the config before checking the existing control token (line 352) and creating the firewall rule. Any error after the stop leaves the service stopped on the new binaries, with no restart.

**Recommended Solution:**
- Fresh install: on failure, run `Uninstall-WindowsAgent.ps1 -KeepProgramFiles` and tell the user to remove the app entry.
- Move the token-format, port and config checks into the `-ValidateOnly` phase.
- Wrap the steps that change things in the PowerShell installer in `try/catch` and restart the previously running service on failure.
- Add Inno CI cases for "fresh install fails the health gate" and "invalid retained token".

**Affected Components:**
- `windows-agent/installer/ComputerHostLAN.iss`
- `windows-agent/scripts/Install-WindowsAgent.ps1`
- `windows-agent/scripts/Prepare-WindowsAgentUpgrade.ps1`
- `windows-agent/scripts/Restore-WindowsAgentUpgrade.ps1`

---

**Title:** Linux suspend reply can be lost; acknowledgement timing differs from Windows

**Priority:** Medium

**Category:** Reliability

**Description:**
- **Linux:** the power helper runs `systemctl --no-block suspend` and only then replies OK, after which the agent sends HTTP 202. No delay protects the reply from the freeze.
- **Windows:** the reply is sent first and suspend waits 3 seconds, because a lost 202 is a known risk.
- **Shutdown and reboot on Linux:** the helper replies first and then waits 1 second, as Windows does.

If the 202 is lost, the driver records no pending suspend. With the defaults the host becomes "Unreachable" and Off instead of "Suspended".

**Recommended Solution:**
- Measure the behaviour on physical Linux hardware.
- Then either ack first and delay about 1–2 s for suspend too (and document that suspend errors are no longer reported immediately), or document why Linux is safe.
- Add a driver test for "suspend POST timed out, then the host went silent".

**Affected Components:**
- `agent/power_helper.py`
- `docs/reference/architecture.md`
- `tests/test_power_helper.py`
- `tests/test_lua_driver.py`

---

**Title:** Windows installer duplicates hub IPv4, port and firewall-rule logic with different rules

**Priority:** Medium

**Category:** Maintainability

**Description:**

Hub IPv4 validation exists in four places:
- `Test-HubIPv4` and `IsValidIPv4` accept 169.254.0.0/16.
- `Set-WindowsHubAddress.ps1` and `HubDiscovery.ValidIp` reject it.

Port reading exists in four places:
- `Program.cs`, `Install-WindowsAgent.ps1` and `Check-WindowsAgentHealth.ps1` throw on an invalid port.
- `AgentPort` in the `.iss` silently falls back to 8765, so the connect-page health check probes the wrong port.

The firewall rule name `ComputerHostAgent-TCP8765` is repeated in 7 files even though the port is configurable.

**Recommended Solution:**
- Add a dot-sourced `Common.ps1` with `Test-HubIPv4`, `Get-AgentPort`, the rule name and the service-ownership check, and use it from every script.
- Have the `.iss` ask PowerShell for the port instead of parsing JSON itself.
- Pick one IPv4 rule (reject link-local) and use it everywhere.

**Affected Components:**
- `windows-agent/scripts/*.ps1`
- `windows-agent/installer/ComputerHostLAN.iss`
- `windows-agent/HubDiscovery/Program.cs`

---

**Title:** Remove or isolate unshipped experimental installer modules from the release tree

**Priority:** Medium

**Category:** Maintainability

**Description:**
About 4,100 lines of Python and about 4,050 lines of tests are not bundled and are not imported by any shipped code:
- `scripts/restore_adopt_*.py`
- `scripts/wol_fs_*.py`
- `scripts/wol_inspect.py`, `wol_plan.py`, `wol_preflight.py`, `wol_publication.py`

`docs/reference/linux-installer.md` names only `restore_adopt_*` and `wol_fs_*` as experimental.

The shipped code also still contains experiment and demo text:
- `linux-installer/main.go` builds a `-demo` "WIZARD EXPERIMENT" into the release binary.
- `installer_api.py` describes itself as "Experimental".
- `telemetry.lua` carries an `EXPERIMENT:` marker.

**Recommended Solution:**
- Move the unshipped modules and their tests under `experimental/`, excluded from packaging and from default test discovery, or to a branch.
- Put the demo behind a build tag and update the experiment wording in shipped files.
- Add a test that fails when a `scripts/*.py` file is neither bundled nor on a tooling allow-list.

**Affected Components:**
- `scripts/`
- `tests/`
- `linux-installer/main.go`
- `scripts/installer_api.py`
- `edge-driver/src/computerhost/telemetry.lua`
- `docs/reference/linux-installer.md`

---

**Title:** Restructure Lua and Windows tests so failures are isolated, and test the constants production uses

**Priority:** Medium

**Category:** Testing

**Description:**
- `tests/test_lua_driver.py` is one test method with about 200 assertions in one embedded Lua script; the first failure hides the rest.
- The Windows tests are a console program with a hand-written `Assert` that aborts on the first failure.
- `AgentContract.ServiceType` and `AgentContract.Envelope` are only used by tests. The real mDNS registration hard-codes the service type and `api="2"`, so the tests check values production never uses.

**Recommended Solution:**
- Split the Lua scripts into named scenarios (one `subTest` or method each) with a shared mock harness.
- Move the C# tests to xUnit or MSTest.
- Have `MdnsAdvertisingService` use `AgentContract.ServiceType` and `ApiVersion`, and have every endpoint use `AgentContract.Envelope`.

**Affected Components:**
- `tests/test_lua_*.py`
- `windows-agent/ComputerHost.WindowsAgent.Tests`
- `windows-agent/ComputerHost.WindowsAgent/MdnsAdvertisingService.cs`
- `windows-agent/ComputerHost.WindowsAgent/AgentContract.cs`
- `windows-agent/ComputerHost.WindowsAgent/Program.cs`

---

**Title:** Wake button marks a running host as Starting

**Priority:** Low

**Category:** Correctness

**Description:**
The momentary Wake handler always sends a magic packet, records a pending "wake" and publishes Host Status "starting", even when the agent is reachable. Switch ON in the same situation polls instead. A running host briefly shows "Starting", and the pending action churns.

**Recommended Solution:**
- If `FIELD_LAST_OK` is set, Wake should poll, like `turn_on` does, and not touch the status. Optionally still send the packet.
- Add a driver test for Wake while the agent is reachable.

**Affected Components:**
- `edge-driver/src/init.lua`
- `tests/test_lua_driver.py`

---

**Title:** Driver writes unchanged persistent fields on every health poll

**Priority:** Low

**Category:** Code Quality

**Description:**
Every successful poll persists the host, port and UUID (`save_fields`), the boot ID and `FIELD_SETTLED=nil`, whether or not they changed. MAC and broadcast are compared before writing; these are not. With the default 20 s poll this means constant writes to the hub's persistent store.

**Recommended Solution:**
- Add a `set_if_changed(device, key, value)` helper and use it for every persisted field.

**Affected Components:**
- `edge-driver/src/init.lua`
- `edge-driver/src/computerhost/discovery.lua`

---

**Title:** Power-action check uses substring matching

**Priority:** Low

**Category:** Code Quality

**Description:**
`power.lua` checks whether an action is advertised with `declared:find(action,1,true)` on a comma-joined string. It works for today's three names, but it is fragile if action names ever change.

**Recommended Solution:**
- Store the advertised actions as a set, or match exact comma-separated tokens.

**Affected Components:**
- `edge-driver/src/computerhost/power.lua`
- `edge-driver/src/computerhost/discovery.lua`

---

**Title:** Align challenge rate-limit wording and make agent error responses consistent

**Priority:** Low

**Category:** Protocol

**Description:**
- Linux uses a fixed window (and clears every per-IP window when the global window rolls over). Windows uses a sliding window. Both the code comment and `protocol.md` say "rolling minute".
- Windows caps tracked sources at 128 by reusing `MaxPending`; Linux uses 256.
- Windows returns empty 403, 429 and 503 bodies without `Retry-After`; Linux returns JSON errors and `Retry-After`.
- The order of checks also differs (403 vs 404 for an unknown action when power is disabled).

**Recommended Solution:**
- Use the same limiter semantics, or document each accurately.
- Add a separate `MaxTrackedSources` constant on Windows.
- Return the same JSON error body and `Retry-After` on Windows.
- Use the same check order on both platforms.

**Affected Components:**
- `agent/linux_host_agent.py`
- `windows-agent/ComputerHost.WindowsAgent/PowerAuthentication.cs`
- `windows-agent/ComputerHost.WindowsAgent/Program.cs`
- `docs/reference/protocol.md`

---

**Title:** Update outdated messages and comments in the Windows installer

**Priority:** Low

**Category:** Documentation

**Description:**
- `Install-WindowsAgent.ps1` still opens with "Experimental … isolated test PC".
- It prints "Unsigned development build: use only on a test PC" on every install, including Setup.
- `ComputerHostLAN.iss` says it "never modifies ProgramData state", but the script it calls creates the state folder, sets its permissions and writes the control token.
- `Prepare-WindowsAgentUpgrade.ps1` computes the same paths twice and sets `$ErrorActionPreference` twice.

**Recommended Solution:**
- Replace the warnings with accurate release wording: unsigned, verify the checksum.
- Correct the `.iss` header.
- Remove the duplicated statements.

**Affected Components:**
- `windows-agent/scripts/Install-WindowsAgent.ps1`
- `windows-agent/installer/ComputerHostLAN.iss`
- `windows-agent/scripts/Prepare-WindowsAgentUpgrade.ps1`

---

**Title:** Uptime text and uptime minutes update at different rates

**Priority:** Low

**Category:** Code Quality

**Description:**
`uptimeText` is sent every time its minute value changes, but `uptimeMinutes` only moves in 5-minute steps. The same capability shows two values that disagree.

**Recommended Solution:**
- Derive the text from the last emitted minute value, or use the same step for both.

**Affected Components:**
- `edge-driver/src/computerhost/telemetry.lua`

---

# 6. Final Recommendation

**Not yet ready for a stable v1.0.0 from an outside team's point of view, but close.** The runtime code is ready. What blocks a stable release is mostly in the installers and in cross-platform consistency.

**Fix before 1.0.0 (as an rc.4):**
1. **F1:** change the Linux power drop-in so a preserved power setting can no longer pin a stale interpreter.
2. **F2:** give the Windows state permission checks a single owner, so the installer and agent cannot disagree.
3. **F5:** close the Windows failure paths that leave the service stopped or half-installed.
4. **F3 and F4:** define one CPU measurement window, and advertise Linux power only when the helper is present.
5. **F6:** decide on and document Linux suspend acknowledgement, after a physical test.

**Strongly recommended in the same cycle (cheap and mechanical):**
- **F7:** a shared PowerShell helper for the duplicated Windows logic.
- **F8:** move the unshipped experimental modules out of the release tree.
- **F9:** make Lua and C# test failures isolatable, and make the mDNS code use the contract constants.

**Fine to defer to 1.0.x:** the Low items.

With those in place and a fresh CI run plus one physical pass on each platform, the codebase would be in a state an outside team could maintain.
