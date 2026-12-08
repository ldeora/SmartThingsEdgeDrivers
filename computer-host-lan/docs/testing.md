# Volunteer testing checklist

For ordinary PC testing, use [stable v1.0.0 and its matching guide](https://github.com/ldeora/SmartThingsEdgeDrivers/blob/computer-host-lan-v1.0.0/computer-host-lan/README.md).
For opt-in beta.4 testing, obtain the matching prerelease on the
[GitHub Releases page](https://github.com/ldeora/SmartThingsEdgeDrivers/releases). Do not enroll until the matching prerelease
is listed there. The separate
[beta tester invitation](https://bestow-regional.api.smartthings.com/invite/KajaobWDLW23)
has passed the maintainer's channel smoke test. The embedded
stable invitation in the beta.4 installers is not the beta invitation.
Follow the driver-first order in [SmartThings setup](smartthings.md#driver-channels-and-qualification-builds). Never substitute an
older published guide or installer for a beta.4 candidate.
The original beta.1 Raspberry Pi pilot remains separate. Existing Pi
participants must follow the [immutable Stage A pilot guide](raspberry-pi-pilot.md);
the beta.4 Pi preflight is a separate, maintainer-coordinated procedure
([Pi beta.4 qualification](https://github.com/ldeora/SmartThingsEdgeDrivers/blob/61cc415c4e6fe0f008ce2811ad82e3978a3aadd8/computer-host-lan/docs/beta/PI-BETA4-QUALIFICATION.md)).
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

## Additional beta.4 checks

Use the matching published beta.4 assets and driver. Begin with the driver-first
check on an existing stable installation: keep the current agent, install the
beta driver, record the installed version, verify telemetry, status, device
identity, settings and routine references, and confirm that no unexpected
migration or update offer occurs. Then upgrade the agent and repeat those
checks. On a fresh installation verify discovery with monitoring only.
Record Windows and Linux results separately. Pi upgrades and deliberate power
tests retain their separate maintainer-coordinated scope.

| Area | Expected result / qualification boundary |
| --- | --- |
| #193 power metadata refresh | The maintainer's hydra B1/B2 physical checks are already accepted in [PR #290](https://github.com/ldeora/SmartThingsEdgeDrivers/pull/290). Do not repeat them on an ordinary or critical host. Any separate regression test requires a disposable host, saved work and local recovery. |
| #41 Host authority | Confirm normal IP and explicitly configured trusted aliases. HTTP 421 is evidence only when the hub resolves the name and the request reaches the agent. A hub-side DNS/mDNS failure is a transport failure, not a 421. Do not change global DNS, router or firewall policy to force this test. |
| Linux no-wake profile | Only after authorized beta.4 driver assignment, confirm that the Linux agent reports the v1.1 hardware record with WOL and suspend both explicitly unsupported and that this selects the no-wake profile. Wake and Sleep controls are absent; Switch On is refused without a packet or Starting. The existing Pi Stage A pilot remains monitoring-only: do not send remote power commands. |
| Firmware/version capability | With the beta.4 inventory empty, current and available agent versions match and updateAvailable is false. No offer is expected. The capability does not install an agent; do not create or inject an update target. |
| Windows beta.4 physical regression | Open: existing stable agent with beta driver, fresh/upgrade Setup, monitoring, settings/routine continuity and version reporting; optional power regression with local recovery and saved work, only on a suitable test host. Record physical behavior separately from CI/Kestrel results. |

The beta.4 Pi guide permits read-only preflight and preview only. Physical
beta.1-to-beta.4 agent upgrade, profile migration and power qualification
remain unqualified until separately authorized and observed.

Report PASS / FAIL / NOT TESTED / N/A for each attempted check; unsupported
hardware wake is not automatically an installer failure. Include exact
integration, agent and installed driver versions, OS/build, CPU architecture,
hub model/firmware, Ethernet/Wi-Fi, expected and actual behavior and elapsed
time. Don't share keys, UUIDs, addresses or unreviewed logs.

See [diagnostics and reporting](troubleshooting.md#reporting-a-problem).
