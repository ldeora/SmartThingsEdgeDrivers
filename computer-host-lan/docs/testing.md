# Volunteer testing checklist

For ordinary PC testing, use [stable v1.0.0 and its matching guide](https://github.com/ldeora/SmartThingsEdgeDrivers/blob/computer-host-lan-v1.0.0/computer-host-lan/README.md).
The v1.1.0-beta.4 candidate is private and unpublished; there is no general
beta.4 tester enrollment or public beta channel. See the
[GitHub Releases page](https://github.com/ldeora/SmartThingsEdgeDrivers/releases)
for actual published downloads. Only participants explicitly
authorized by the maintainer may use beta.4 assets and the separately supplied
private-channel instructions. The public [SmartThings invitation](smartthings.md#add-a-computer)
is the stable channel, not a beta.4 enrollment link. Never substitute an
older published guide or installer for a beta.4 candidate.
The original beta.1 Raspberry Pi pilot remains separate. Existing Pi
participants must follow the [immutable Stage A pilot guide](raspberry-pi-pilot.md);
the beta.4 Pi preflight is a separate, maintainer-coordinated procedure
([Pi beta.4 qualification](beta/PI-BETA4-QUALIFICATION.md)).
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

Report PASS / FAIL / NOT TESTED / N/A for each attempted check; unsupported
hardware wake is not automatically an installer failure. Include exact
integration, agent and installed driver versions, OS/build, CPU architecture,
hub model/firmware, Ethernet/Wi-Fi, expected and actual behavior and elapsed
time. Don't share keys, UUIDs, addresses or unreviewed logs.

See [diagnostics and reporting](troubleshooting.md#reporting-a-problem).
