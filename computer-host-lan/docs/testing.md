# Volunteer testing checklist

For ordinary PC testing, use [stable v1.0.0 and its matching guide](https://github.com/ldeora/SmartThingsEdgeDrivers/blob/computer-host-lan-v1.0.0/computer-host-lan/README.md).
For opt-in beta.5 testing, use the published prerelease on the
[GitHub Releases page](https://github.com/ldeora/SmartThingsEdgeDrivers/releases) and the separate
[beta tester invitation](https://bestow-regional.api.smartthings.com/invite/KajaobWDLW23).
Follow the driver-first order in
[SmartThings setup](smartthings.md#driver-channels-and-qualification-builds).
The beta.5 installer uses the beta invitation; historical beta.4 assets retain
their embedded stable invitation. Never substitute ordinary CI artifacts.
Existing Raspberry Pi pilot participants should retain their installation;
the final v1.1.0 upgrade will be coordinated directly with the maintainer.
Use the matching agent and SmartThings driver. This is a practical
qualification checklist, not a claim that every test has passed. No special
hardware is needed for monitoring; optional power requires physical access.
Save your work. Do not test unsafe-state or destructive recovery fixtures on
a working computer.

| Check | Expected result |
| --- | --- |
| Fresh install | Monitoring-only default; one new device with correct profile. |
| Windows Setup | Welcome and first hub-search pages display properly at normal scaling; search retry, manual IPv4 and firewall scope are usable. |
| Linux installer | Wizard, review, authorization, result and terminal input work; no unexpected network changes. |
| Upgrade | Same device, settings, key and routines; no uninstall/re-pair; running agent version correct. |
| Telemetry | CPU, RAM/disk percentages and capacities, uptime, supported platform extras and status plausible. |
| CPU measurement | Observe idle, sustained bounded load, independent clients and post-resume warm-up; compare to native counters over the same ten-second window. Record unavailable readings or resets. |
| Device tile | Host Status and switch action, detail view, settings and routines work. |
| Service recovery | Restarting the service resumes reporting on the same device. |
| Network changes | Rediscovery after host address change; appropriate firewall update after hub address change. |
| Multiple computers | Each reports its own measurements; no duplicates or cross-control. |
| Optional power | Reboot, suspend/wake and shutdown/wake where supported; record observed state separately from command acknowledgement. |
| WOL persistence (Linux) | Supported wired adapter still wakes after reboot; report network manager and unsupported states. |
| Maintenance | Normal repair, reinstall or uninstall if desired; retained identity reuses existing device. Never manufacture interrupted transactions on a real installation. |
| Soak | Leave running during normal use and note missed updates, false state changes or service failures. |

## Beta.4 baseline and beta.5 checks

For beta.5, use only the matching published assets and
verify the complete SHA-256 manifest. Begin with the driver-first check on an
existing installation: keep the current agent, install the exact beta.5
driver, record its version, verify telemetry, status, device identity,
settings and routine references, then upgrade the agent in place and repeat
those checks. On a fresh installation verify discovery with monitoring only.
Confirm Linux and Windows installer invitation links resolve to the beta
channel; beta.5 generated sources must not retain the stable invitation.
Confirm an existing Linux upgrade/repair skips hub discovery and IP entry,
while fresh setup retains its normal choices. Verify that unsafe group/other
writable installer permissions are refused before privilege and that a
verified local download succeeds after chmod 700. Record Windows and Linux
results separately. Pi upgrades and deliberate power tests retain their
separate maintainer-coordinated scope.

| Area | Expected result / qualification boundary |
| --- | --- |
| #193 power metadata refresh | The maintainer's hydra B1/B2 physical checks are already accepted in [PR #290](https://github.com/ldeora/SmartThingsEdgeDrivers/pull/290). Do not repeat them on an ordinary or critical host. Any separate regression test requires a disposable host, saved work and local recovery. |
| #41 Host authority | Confirm normal IP and explicitly configured trusted aliases. HTTP 421 is evidence only when the hub resolves the name and the request reaches the agent. A hub-side DNS/mDNS failure is a transport failure, not a 421. Do not change global DNS, router or firewall policy to force this test. |
| Linux no-wake profile | Only after authorized beta.5 driver assignment, confirm that the Linux agent reports the v1.1 hardware record with WOL and suspend both explicitly unsupported and that this selects the no-wake profile. Wake and Sleep controls are absent; Switch On is refused without a packet or Starting. Pi power tests require separate maintainer coordination; Wake and Suspend are not supported. |
| Firmware/version capability | With the checked-in empty inventory no offer is expected. The separate beta.5 advertising package can offer beta.5 to eligible beta.4 agents. The capability does not install an agent; do not create or inject an update target. |
| Windows physical beta regression | A first-time Windows beta.5 installation passed Setup, discovery, telemetry and optional power. Other checks are optional feedback, not outstanding RC1 entry gates. Record physical behavior separately from CI/Kestrel results. |

The coordinated beta.4 Pi upgrade, no-wake migration, monitoring, Restart, Shutdown and recovery passed. No beta.5 Pi upgrade is planned; no new Pi test is requested.

Report PASS / FAIL / NOT TESTED / N/A for each attempted check; unsupported
hardware wake is not automatically an installer failure. Include exact
integration, agent and installed driver versions, OS/build, CPU architecture,
hub model/firmware, Ethernet/Wi-Fi, expected and actual behavior and elapsed
time. Don't share keys, UUIDs, addresses or unreviewed logs.

See [diagnostics and reporting](troubleshooting.md#reporting-a-problem).
