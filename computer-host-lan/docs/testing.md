# Volunteer testing checklist

For ordinary PC testing, use [stable v1.0.0 and its matching guide](https://github.com/ldeora/SmartThingsEdgeDrivers/blob/computer-host-lan-v1.0.0/computer-host-lan/README.md).
For opt-in v1.1.0-rc.1 testing, use the matching prerelease only when published on the
[GitHub Releases page](https://github.com/ldeora/SmartThingsEdgeDrivers/releases) and the separate
[beta tester invitation](https://bestow-regional.api.smartthings.com/invite/KajaobWDLW23).
Follow the driver-first order in
[SmartThings setup](smartthings.md#driver-channels-and-qualification-builds).
Use the invitation in the matching release guide. The RC1 installer uses
the beta invitation. Never substitute ordinary CI artifacts.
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

<a id="beta4-baseline-and-beta5-checks"></a>

## Additional v1.1 checks

Use only the matching published assets and verify each downloaded file
against its entry in SHA256SUMS.txt. Begin with the driver-first check on an
existing installation: keep the current agent, install the exact RC driver
0.5.0-rc.1, record its version, verify telemetry, status, device identity,
settings and routine references, then upgrade the agent in place and repeat
those checks. On a fresh installation verify discovery with monitoring only.
Confirm Linux and Windows installer invitation links resolve to the beta
channel, not the stable channel.
Confirm an existing Linux upgrade/repair skips hub discovery and IP entry,
while fresh setup retains its normal choices. Run the verified Linux installer
from a private local directory with mode 700. Do not deliberately introduce
unsafe permissions or faulty configuration on a working computer.
Record Windows and Linux results separately. Pi upgrades and deliberate power
tests retain their separate maintainer-coordinated scope.

| Area | Expected result / qualification boundary |
| --- | --- |
| Power metadata refresh | After intentionally enabling optional power on a suitable non-critical test computer, refresh its existing device and check the available controls. Allow the agent metadata to update before a deliberate command. Do not repeat a command whose acceptance is uncertain. |
| Static host address | If you use a custom address, verify an IP address or an explicitly configured trusted DNS alias. Do not change global DNS, router or firewall policy to manufacture an error. |
| Linux no-wake profile | With the matching driver installed, check that a computer known not to support WOL or suspend has the expected no-wake controls. Wake and Sleep controls are absent; Switch On is refused without a packet or Starting. Pi power tests require separate maintainer coordination; Wake and Suspend are not supported. |
| Firmware/version capability | Check that the installed agent version is correct. If an eligible update is offered, the Update button only acknowledges it; the agent is updated manually using the verified published installer. |
| Windows installation | Report any difficulty with the installer, discovery, monitoring, optional power or third-party firewall configuration. Keep the firewall enabled and use the [troubleshooting instructions](troubleshooting.md#firewall-and-avahi). |

The coordinated beta.4 Pi upgrade, no-wake migration, monitoring, Restart, Shutdown and recovery passed. No beta.5 or RC1 Pi agent upgrade is planned; no new Pi test is requested.

Report PASS / FAIL / NOT TESTED / N/A for each attempted check; unsupported
hardware wake is not automatically an installer failure. Include exact
integration, agent and installed driver versions, OS/build, CPU architecture,
hub model/firmware, Ethernet/Wi-Fi, expected and actual behavior and elapsed
time. Don't share keys, UUIDs, addresses or unreviewed logs.

See [diagnostics and reporting](troubleshooting.md#reporting-a-problem).
