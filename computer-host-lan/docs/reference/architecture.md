# Architecture

Computer Host LAN has one SmartThings Edge driver and separate native
agents for Linux and Windows, sharing the [protocol v2 contract](protocol.md).
The host runs no separate cloud broker. The SmartThings app and platform
are outside the agent's trust boundary.

![System architecture](../images/architecture.svg)

## Components and responsibilities

| Component | Responsibility |
| --- | --- |
| `edge-driver/src/init.lua` | Device lifecycle, health/telemetry timers, command acknowledgements and state reconciliation |
| `computerhost/discovery.lua`, `manual_hosts.lua`, `util.lua` | DNS-SD candidates, manual fallback hosts, verified UUID association, endpoint/WOL metadata and preference validation |
| `computerhost/api.lua`, `sha256.lua` | Bounded local HTTP and HMAC; no automatic retry of power POSTs |
| `computerhost/state.lua`, `presence.lua` | Pure state transition and failure classification |
| `computerhost/power.lua`, `wol.lua` | Challenge/command path and UDP magic packet transmission |
| `computerhost/telemetry.lua` | Validated metrics, capability emission/cache and optional fields |
| Linux agent | Python 3.10+ standard-library HTTP, systemd service as linuxhost, Avahi, procfs/sysfs/statvfs |
| Linux power helper | Restricted systemd Unix socket, peer UID validation, fixed systemctl operations |
| Windows agent | C#/.NET 10 self-contained Kestrel Windows Service as LocalService, native DNS-SD registration, Windows telemetry and power APIs |
| Installers | Versioned Linux standalone protected engine and Windows Setup/PowerShell service maintenance; preserve identity and credentials |

The Windows agent uses GetSystemTimes for CPU, GlobalMemoryStatusEx for
RAM, the system drive for disk and GetTickCount64 for uptime. Beginning
with rc.4, both agents collect CPU counters in a background worker every
two seconds and maintain a bounded ten-second rolling window independent
of requests. Monotonic suspend-inclusive clocks, gap/reset invalidation
and read-time freshness checks prevent reuse of old windows after
interruptions. Linux starts/stops its collector with the HTTP server;
Windows uses the existing hosted sampling service. See the
[metrics contract](protocol.md#v2metrics-field-names). Its protected
boot-session identity is heuristic, not an electrical sensor. Fast Startup
can preserve kernel uptime. Linux reads the kernel boot ID. Both advertise
power only when configured and available; neither fabricates missing
measurements. The protocol is separate from application versioning.

## Discovery and identity

DNS-SD advertises _computerhost._tcp.local; Windows uses the service type,
platform, protocol and API constants from AgentContract at native instance
construction. Linux's static Avahi XML is verified against the shared
contract fixture. Successful agent responses use the platform's common
flat response envelope; HTTP errors retain their existing formats.
Info validation creates a device
network ID of computer-host:<lowercase UUID>. A matching known responsive
endpoint wins over a competing candidate; after failure, a matching new
endpoint may be selected but must pass normal health confirmation before
power POSTs or WOL metadata refresh. Keep cached WOL data until then.
An explicit static host override blocks automatic endpoint replacement.
Wrong UUID/protocol/platform data must not supply measurements or power
routing. UUID validation is not authentication. Both agents validate the
HTTP Host authority before processing a request; unapproved authorities
receive HTTP 421 if the hub reaches the agent. A hub-side DNS/mDNS failure
can happen earlier and is a transport failure, not a 421 response. Windows
asynchronous DNS-SD registration failure is retried with backoff; pending
registration is not success. Never assume a host's DHCP address is its identity.

The Linux full, Linux no-wake and Windows profiles share the main
device identity and custom capability IDs; the no-wake variant intentionally
omits the Wake and Sleep components. The basic profile is the compatibility
fallback. Linux adds temperature and load averages.
The no-wake Linux profile is selected only from verified marked metadata
that explicitly denies both WOL and suspend, or an identity-bound durable
restriction. It retains monitoring, Switch and Restart while removing
Wake and Sleep. It does not suppress HTTP shutdown/reboot actions: those
remain governed by the exact agent-advertised power_actions, host opt-in,
identity and HMAC. All four final profiles include firmwareUpdate in main.
Embedded profile deviceConfig supplies the Host Status tile and switch
action, plus complete detail and automation lists. Account-level custom
capability changes are separate. See [settings and routine guidance](../smartthings.md).

## Hardware profiles and firmware reporting

The v1.1 Linux hardware extension is additive to protocol v2. A confirmed
Pi reports WOL and suspend unsupported. The Edge driver uses that explicit
double denial to select the Linux no-wake profile; model text, architecture,
missing network metadata or disabled power alone do not select it. Existing
devices are migrated only by the exact migration-capable driver version
after identity/current-endpoint verification and final source-profile
observation. The no-wake restriction is not automatically reversed.

The standard firmwareUpdate capability reports the verified installed
agent version. Update targets come only from the driver's generated,
verified publication inventory, never a remote lookup or release manifest
at runtime. The beta.4 inventory is empty, so no update offer is expected.
The capability does not download or install an agent; an Update command is
a manual acknowledgement only.

## State and power transitions

Health polling defaults to 20 seconds, telemetry to 60; pending actions
poll faster (5 seconds). Failed polls are classified before inference.
Threshold defaults to three; a connection refusal indicates the agent
is unavailable, while host timeouts can infer off only when configured.
Unknown protocol/identity/transport errors never prove physical off.
Successful polls reconcile the switch and Host Status; metrics failures
must not masquerade as power completion.

| Trigger | Immediate acknowledgement | Completion evidence / fallback |
| --- | --- | --- |
| Switch Off, accepted shutdown | Off + Stopping | Repeated host-unreachable evidence → inferred Stopped; responsive agent after 60 s → Running/On; new boot ID clears stale shutdown |
| Switch On, successful WOL transmission | On + Starting | Matching health → Running; timeout reconciles with observed/inferred state |
| Switch On, verified no-wake denial | No packet and no Starting acknowledgement | Reassert the known switch state; the explicit WOL denial remains durable |
| Restart accepted | Rebooting | Changed boot ID, not merely a connectivity gap |
| Sleep accepted | Suspending | Repeated host-unreachable evidence → inferred Suspended; two failed polls then success can confirm resume; continuously responding agent may return Running after 30 s |
| Unknown/failed command | No optimistic successful acknowledgement | Reassert appropriate known switch state; never blindly repeat a signed request |

Pending actions expire after 180 seconds; settled Stopped/Suspended may
survive continued host silence. During shutdown grace, duplicate OFF and
conflicting actions cannot overwrite the pending action. Momentary Wake
refreshes health instead of sending a packet when the last poll succeeded;
otherwise packet transmission is not physical confirmation. The driver
stores and matches only exact supported advertised action tokens. Read
[Host Status](../smartthings.md#host-status-and-the-switch) for user semantics.

HTTP 202 has platform-specific meaning: Linux shutdown/reboot helper accepts
a delayed attempt (one second before invoking systemctl); suspend waits for
systemctl invocation success. The Windows native shutdown/reboot API must
accept the request before 202; it does not force application closures.
Suspend queues a delayed attempt, not proven sleep. Immediate refusal and
later failure differ. WOL is independent of host power opt-in and depends on
NIC/firmware/network/OS; no transport can prove the power state electrically.

## Windows maintenance contract

| Installation path | New/reinstall | Upgrade without changes | Explicit change |
| --- | --- | --- | --- |
| GUI | Power off; choose valid hub IPv4 or Private LocalSubnet | Keep validated power and scope; summary first | Change settings, confirm choice |
| Silent Setup | Explicit /HUBIP or /LOCALSUBNET=1 | Keep valid settings | /ENABLEPOWER=1 or 0 and/or explicit scope |
| PowerShell ZIP | -HubIPv4 or -LocalSubnet; power off | Keep valid settings | -EnablePower or -DisablePower, explicit scope |

Reinstall without a registered service requires a fresh scope selection even
when retained identity is valid. Invalid/conflicting explicit flags refuse;
missing/ambiguous scope must not broaden to LocalSubnet. Existing power
configuration must be a boolean (absent legacy field means off, malformed
configuration refuses). Keep custom port and unrelated settings.
HostAgent:Port accepts an integer or decimal integer string in 1024–65535;
only an absent setting selects the default 8765. Explicit invalid values
(including null) refuse before stopping an existing service. Setup's
connection page and installation commit gate use the same JSON-aware
local health, identity and version check (three and fifteen attempts,
respectively), not a text-scanning port fallback.
Prior firewall rule must be one enabled Private inbound TCP allow rule for
the agent executable and canonical unicast IPv4 or LocalSubnet. All hub
address entry points require canonical dotted-decimal IPv4, first octet
1–223 except 127, excluding 169.254/16. Recreate
only the project-owned rule. -SkipFirewall is an explicit advanced/test
option, not a GUI fallback.

Setup and the ZIP installer apply the existing service's structural
state policy before stopping an existing service. The directory and token
must be owned by Administrators or SYSTEM; agent-created files may also
be owned by LocalService or the exact ComputerHostAgent service SID.
Individual administrator ownership is deliberately refused, including
historical state that rc.3 might have accepted and canonicalized.
The directory and token require protected DACLs. Raw DACL checks reject
null DACLs, unsupported/callback ACEs and allow entries other than
Administrators, SYSTEM or the exact service SID; ordinary deny ACEs
follow the runtime policy. Service allow entries on the token may grant
only read/synchronize rights. Reparse points and unreadable entries
refuse. The development-console owner exception is not copied.
The installer does not normalize refused state. Owner-only correction
of verified legitimate historical state is a deliberate administrator
operation, not an installer bypass; see [troubleshooting](../troubleshooting.md#windows-state-or-configuration-refusal).
Structural checks under an elevated installer identity do not establish
effective access under the running service token; native runtime checks
remain necessary.

Both Setup and ZIP upgrades use the pre-copy application snapshot; the
installer validates retained identity and a requested retained power
credential before stopping the service. Missing identity for an existing
service, invalid/oversized requested key, or a missing key for previously
enabled power refuses; explicit power opt-out may preserve an invalid
credential without consuming it. The health/version/identity gate is
inside the service installation and must pass before commit. Recovery
restores and verifies original application files, supported firewall scope
and port (SkipFirewall leaves firewall untouched), and the prior
running/stopped service state. A restored previously running agent must
pass its local runtime gate. Refuse missing required snapshots; never
attempt rollback from a potentially partial snapshot after failed commit
cleanup. No generalized private-state rollback or crash journal is added.
Fresh failure removes only confirmed newly created service/firewall
resources; possible application files, Setup registration and private
state remain. Ambiguous cleanup or recovery is reported as incomplete.
Recovery validates the abandoned snapshot; after restoring, restart Setup
to re-inspect instead of reusing stale choices. Normal removal retains
ProgramData. Unsafe identity refuses startup; unsafe/missing key disables
power while otherwise safe monitoring continues. Do not silently regenerate
credentials. GUI key-page omission requires confirmed prior opt-in and
retained key (or power disabled), not merely a guessed upgrade.

See [security and privacy](../../SECURITY.md), [maintenance](../upgrade.md)
and [Linux installer reference](linux-installer.md). Native Windows CI
and source fixtures cannot establish physical sleep, WOL or hub behavior.
