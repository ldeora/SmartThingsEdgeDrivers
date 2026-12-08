# SmartThings setup and device reference

Computer Host LAN uses a SmartThings Edge driver and one agent per computer.
Choose the stable or beta driver channel below, then install the matching
[Windows](install-windows.md) or [Linux](install-linux.md) agent.
The hub and host communicate directly on a trusted LAN; SmartThings still
uses its own platform services. See [security and privacy](../SECURITY.md).

## Add a computer

1. Choose the [stable invitation](https://bestow-regional.api.smartthings.com/invite/1J2Qy7ZkxL20)
   for stable v1.0.0, or the [beta tester invitation](https://bestow-regional.api.smartthings.com/invite/KajaobWDLW23) for beta.5 after its prerelease is published (see below),
   then sign in with your Samsung account, enroll the hub and install **Computer
   Host LAN** under Available Drivers. This is separate from agent installation.
   Do not use the older protocol-v1 Linux Host LAN driver.
2. With the new computer's agent running, choose **Add device → Scan nearby**
   in the SmartThings app. The driver selects the platform profile; a
verified Linux hardware policy may select the full or no-wake profile.
3. Check Host Status and metrics. For an existing installation, refresh its
   device; do not scan again or delete it to fix an upgrade.

Each computer gets its own persistent identity and key. Install a separate
agent on each host and scan for each new computer. Never clone private
installation state between machines. Different protocol-v2 agent versions
are intended to coexist on one hub; older versions may lack some optional
metrics. Upgrade agents individually and retain existing devices.

### Driver channels and qualification builds

The stable invitation installs the **public stable Edge driver 0.4.9**. The
separate [Computer Host LAN - Beta Testers invitation](https://bestow-regional.api.smartthings.com/invite/KajaobWDLW23)
serves the beta channel. The published beta.4 package passed the maintainer's
channel smoke test; the beta channel remains on its separately assigned
package until another exact version is approved and assigned. The beta.5
candidate driver is 0.5.0-beta.5, but its package is not yet assigned. Do not
enroll or upgrade to beta.5 until the matching prerelease is published and
the exact beta.5 driver is available under Available Drivers.
For beta.5, enroll the intended hub using this beta invitation, install
Computer Host LAN from that channel, verify driver 0.5.0-beta.5 and existing
device operation, and only then upgrade the agent. Keep existing devices and
their settings. Beta.5 installer sources generate the beta invitation for
Linux, Windows Setup, installed connection HTML and fallback instructions;
the historical beta.4 assets retain their embedded stable invitation.
If you accidentally return the hub to stable 0.4.9, reinstall Computer Host LAN
from the beta channel, verify the installed beta driver and check existing
device monitoring. Do not delete devices or downgrade the agent.
Do not use the private development channel.
The beta.1 Raspberry Pi Stage A pilot guide remains immutable. One coordinated
physical beta.4 Pi upgrade passed monitoring-only operation and visible
no-wake migration (#297). This does not authorize a beta.5 Pi upgrade or
remote power; keep Pi changes maintainer-coordinated and follow the
[pilot guide](raspberry-pi-pilot.md).

## What is measured?

| Metric | Linux | Windows |
| --- | --- | --- |
| CPU utilization | Yes | Yes |
| RAM usage %, total, used, available GiB | Yes | Yes |
| Root/system filesystem usage %, total, used, available GiB | Root filesystem | System drive |
| Uptime | Yes | Yes (see [Fast Startup](troubleshooting.md#uptime-looks-too-long-windows)) |
| CPU temperature | When suitable sensor available | No |
| Load averages (1, 5, 15 minutes) | Yes | No |

GiB uses 1024³ bytes. Available filesystem space may exclude reserved space;
Used + Available need not equal Total. Values update on polling, not as an
instantaneous stream.

Current protocol-v2 agents with the rolling sampler (introduced in rc.4)
report CPU utilization from the latest ten-second rolling window on either
operating system, regardless of how often the hub or another client reads
metrics. It is unavailable during initial warm-up or after a sampling
interruption until the agent has a valid window.
The app may continue displaying the last known reading while data is
unavailable. Existing CPU-based routines may see different readings:
review thresholds and timing after upgrading. The hub's polling interval
is unchanged.

## Linux hardware profiles and available controls

The v1.1 driver has separate Linux profiles so the app does not offer Wake
or Sleep controls when verified hardware policy explicitly reports both
Wake-on-LAN and suspend as unsupported.

| Profile | Main controls | Selection |
| --- | --- | --- |
| Linux full | Switch, Wake, Restart and Sleep | Normal Linux profile when the agent does not report the explicit double-unsupported policy. |
| Linux no-wake | Switch and Restart; no Wake or Sleep component | Selected only when a Linux agent reports the v1.1 hardware record with both Wake-on-LAN and suspend explicitly unsupported, or when an identity-bound no-wake restriction is retained. Raspberry Pi is the current target. |
| Windows | Switch, Wake, Restart and Sleep | Windows profile; Windows retains its existing power behavior in v1.1. |
| Basic fallback | Basic telemetry with Switch, Wake, Restart and Sleep components | Compatibility profile when a platform-specific profile cannot yet be selected. |

The Linux no-wake profile's exact driver profile name is
`computer-host-linux-nowake`. The no-wake profile is **not** a blanket
declaration that shutdown and reboot are unsupported. The Linux agent may still advertise shutdown and
reboot when host power is explicitly enabled; the driver checks the exact
advertised action list, host opt-in and matching key. Wake-on-LAN is denied
by the explicit hardware policy, and suspend is not advertised for a
confirmed Pi. Switch On is rejected without sending a magic packet or
publishing Starting. Switch Off can request shutdown, and Restart can run,
only when the corresponding action is advertised and power is enabled.

A new Linux device whose agent reports the v1.1 hardware record can receive the no-wake profile during discovery.
An existing Linux device can migrate only through the exact migration-capable
driver version, after verified identity/current-endpoint metadata and the
final source profile are observed. The no-wake restriction is durable and
is not automatically reversed by missing or contradictory metadata. These
migration behaviors are in beta.4 and carried into the beta.5 candidate; they
are not active in the public stable 0.4.9 driver. Existing beta.1 Pi pilot
participants must not attempt a self-service upgrade; see the
[beta.4 Pi preflight and coordinated qualification guide](https://github.com/ldeora/SmartThingsEdgeDrivers/blob/61cc415c4e6fe0f008ce2811ad82e3978a3aadd8/computer-host-lan/docs/beta/PI-BETA4-QUALIFICATION.md).

## Agent version and manual updates

The v1.1 profiles include SmartThings' standard firmwareUpdate capability.
It reports the agent's verified installed version and any eligible version
in the driver's packaged publication inventory. The beta.5 candidate inventory is intentionally empty; the published beta.4
inventory was also intentionally empty, so the current and available versions
match and updateAvailable is false; no update offer is expected.

This capability is not an automatic updater. The driver does not download
or install an agent, invoke a privileged installer, or change host software.
If a future qualified inventory advertises an update, the app's Update
command is only a manual acknowledgement; the user must obtain and run the
matching installer on the computer. No automatic or privileged agent
updater is included. A displayed firmware/version tile by itself does not
mean an update is available.

## Host Status and the switch

The tile shows Host Status, while its power button operates the switch.
The switch acknowledges accepted shutdown or successful WOL transmission
and is also updated by health polling. Host Status describes observation
or inference, not electrical measurement.

| Host Status | Meaning |
| --- | --- |
| Running | The expected agent is responding; after a prolonged power transition the driver can return to this state. |
| Starting | Wake was requested and its packet sent; a successful health poll has not yet confirmed startup. |
| Stopping | Shutdown request was accepted and confirmation is pending. |
| Stopped | After an accepted shutdown, repeated host-unreachable failures meet the threshold; inferred, not proof of power-off. |
| Rebooting | Restart was accepted; a changed boot ID is needed to confirm the new boot. |
| Suspending | Sleep request was accepted and confirmation is pending. |
| Suspended | After an accepted suspend, repeated host-unreachable failures meet the threshold; inferred, not proof of sleep. |
| Unreachable | The agent cannot be reached after repeated failures without sufficient evidence of a particular power transition. |
| Unknown | State cannot safely be inferred, for example after an unexpected protocol/identity error. |

Pending actions expire if not confirmed. An accepted shutdown with the agent
still responding is treated as in progress for 60 seconds; an agent that
keeps responding after that can show Running again. Stopped/Suspended may
persist through continued host silence. A TCP connection refusal generally
means the agent is unavailable, not necessarily that the computer is off;
the switch can remain On. Repeated host timeouts may infer switch Off if the
preference is enabled. Unknown failures do not establish an off state.
See [troubleshooting](troubleshooting.md) if the state seems wrong.

### Routines

On the full Linux and Windows profiles, Switch On requests Wake-on-LAN
when the target is eligible; Switch Off requests shutdown when that action
is advertised and power control is enabled. The separate Wake, Restart and
Sleep buttons appear only on profiles that contain those components, and
the driver still checks the exact advertised action before sending a
command. The Linux no-wake profile has no Wake or Sleep button: Switch On
is rejected without a magic packet or Starting state, while Switch Off and
Restart remain subject to host opt-in and the agent's advertised actions.
If an existing device migrates to the Linux no-wake profile, its Wake and
Sleep components disappear, so routines that use either component can no
longer run for that device; update or remove those routine actions.

When the last health poll succeeded, Switch On and momentary Wake on a
full profile verify health instead of sending another magic packet or
displaying Starting. If that poll fails, a later explicit Wake can request
transmission; the same command does not retry.
Use **Host Status = Running** for a routine
that needs a responding agent; use **Stopped** as an inferred shutdown
outcome, not a safety interlock. Unreachable alone does not distinguish
network failure, a stopped service and a powered-off PC. Save work and keep
physical access before testing power. Never rely on inferred power states
for electrical isolation or a safety-critical automation.

## Optional power control

Enable power on the host using its installer, then enable **Enable
shutdown/reboot/suspend** and enter its private **Power control key (64 hex
chars)** in SmartThings device settings. Monitoring does not require this
key. Wake-on-LAN does not use it; it needs supported hardware and network
settings. A no-wake profile records explicit hardware denial and does not
offer Wake even if the power preference is enabled. Never share keys or screenshots containing them. After enabling
power on a previously monitoring-only computer, the driver may need time
to learn the available actions (about one minute observed on Gentoo, not a
guaranteed maximum). Refresh and verify settings; never blindly repeat a
power request whose acceptance is uncertain.

## Device settings

Defaults and ranges apply to the Linux full, Linux no-wake and Windows
profiles; the no-wake profile retains the Linux preference set.
Leave overrides empty unless automatic selection needs an intentional
correction.

| Preference (internal name) | Default | Range / purpose |
| --- | --- | --- |
| Availability polling (seconds) (`pollInterval`) | 20 | 10–300; check agent reachability. |
| Telemetry polling (seconds) (`telemetryInterval`) | 60 | 30–3600; update metrics. |
| Static host address (`hostOverride`) | Empty | Optional host:port after initial discovery; IP preferred; no HTTPS. Prevents automatic endpoint updates. |
| WOL MAC override (`wolMacOverride`) | Empty | Target Ethernet MAC, if automatic metadata is missing or wrong. |
| WOL broadcast IPv4 (`wolBroadcastOverride`) | Empty | Override agent-recommended broadcast or fallback 255.255.255.255. |
| WOL UDP port (`wolPort`) | 9 | 1–65535; normally 9 or 7. |
| Enable shutdown/reboot/suspend (`allowPowerCommands`) | false | Requires host opt-in and matching key. |
| Power control key (64 hex chars) (`controlKey`) | Empty | Private 64 hexadecimal characters; preferences are not a secure vault. |
| Unreachable after failed polls (`failureThreshold`) | 3 | 2–10; failures before state inference. |
| Infer Switch Off after timeouts (`assumeOffWhenUnreachable`) | true | Infer Off from repeated host timeouts; connection refusal does not establish Off. |
| Debug logging (`debugLogging`) | false | Additional diagnostic logging; review/redact reports before sharing. |

If an address changes, allow automatic rediscovery or update an intentional
override. See [IP address changed](troubleshooting.md#ip-address-changed).
