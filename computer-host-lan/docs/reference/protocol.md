# Computer Host Agent protocol v2

Current wire contract for Computer Host LAN. Integration and agent versions are independent of protocol version; see [product overview](../../README.md). Protocol v1 is incompatible. All routes are under `/v2/`. Preserve installation identity and existing field semantics; additive optional fields may be introduced without changing v2.

## Discovery and identity

* DNS-SD service: `_computerhost._tcp.local` (Avahi on Linux).
* Default TCP port: 8765 (plain HTTP over a trusted LAN only).
* Every successful JSON response MUST contain
  `protocol: "computer-host-agent"`, `api_version: 2`,
  `platform: "linux" | "windows"` and stable installation UUID `id`.
  Error responses may omit these fields or have an empty body.
* The Edge Driver validates protocol, version, platform and UUID and checks
  UUID again before saving metadata, reporting telemetry or sending power.
* `platform` is the operating-system family, not the firmware power state.
  Both `linux` and `windows` are implemented and must follow the same wire
  contract; Windows-specific metrics and power API calls remain platform-specific.
* Network candidates must be verified by querying `/v2/info`; unsolicited
  mDNS advertisements alone are not sufficient to associate a device.
* Identifier prefix: `computer-host:<lowercase UUID>`; normal upgrades preserve the same identity
  and SmartThings device; protocol-v1 identities remain separate.

## HTTP authority validation

Agents with #41 require one valid HTTP Host authority before processing
requests. Literal IPv4 and bracketed IPv6 (unscoped), localhost, the
configured machine hostname, its short form and short-name.local are
accepted. On Linux, only the configured kernel hostname is read; the
managed numeric-address HTTP listener and authority setup perform no
DNS lookups. A different full DNS name requires an explicit alias.
Windows also uses the locally configured DNS hostname/domain suffix.
Names are case-insensitive, an optional final DNS dot and valid port
are accepted, and up to 16 explicitly configured exact DNS aliases
are allowed. No wildcard, arbitrary DNS
resolution of request input, forwarded-host trust, or browser-header
exception. An untrusted authority returns HTTP 421 (malformed HTTP may
be rejected earlier by the HTTP server). No monitoring data, challenge
or power execution occurs on refusal. See the [Linux installation guide](../install-linux.md)
and [Windows installation guide](../install-windows.md) for aliases.
This is defense in depth against DNS rebinding, not client authentication
or a substitute for trusted-LAN/firewall boundaries and HMAC power control.

## HTTP routes

| Method | Path | Authentication | Expected outcome |
| --- | --- | --- | --- |
| GET | `/v2/info` | None | Identity, platform, capabilities, WOL metadata, power actions |
| GET | `/v2/health` | None | Matching UUID, `status=running`, boot ID, uptime |
| GET | `/v2/metrics` | None | CPU/memory/disk/temp/uptime and optional load metrics |
| GET | `/v2/challenge` | None | 48 hex nonce; only when power enabled |
| POST | `/v2/power/shutdown` | HMAC | 202 acceptance or error |
| POST | `/v2/power/reboot` | HMAC | 202 acceptance or error |
| POST | `/v2/power/suspend` | HMAC | 202 acceptance or error |

Successful power command acceptance is **not** proof of the final host state.
See [driver state model](architecture.md#state-and-power-transitions).

### `/v2/info` example (Linux, illustrative version)

```json
{
  "protocol": "computer-host-agent", "api_version": 2,
  "agent_version": "0.4.9", "platform": "linux",
  "id": "0b5553a0-9b6b-4ef7-83d8-fbe3c913719d",
  "hostname": "workstation", "os": "Linux",
  "features": ["health", "metrics", "wol-metadata", "power-control"],
  "power_actions": ["reboot", "shutdown", "suspend"],
  "wol_mac": "02:11:22:33:44:55",
  "wol_broadcast": "192.0.2.255",
  "wol_interface": "eth0"
}
```

### Optional hardware capability extension (v1.1 development)

An exact `hardware-capabilities-v1` token in `features` identifies the
additive `hardware` object. Protocol remains v2; agents without the
marker are legacy. The beta.4 Linux agent emits the marker even before
the first sample, with unknown evidence. The current Windows agent does
not emit this extension and remains legacy for hardware-profile migration;
the update resolver retains its explicit legacy-Windows x64 compatibility
rule when a complete verified inventory exists. Windows profile migration
is held. Older Windows/Linux agents do not need to change.

| Field | Wire contract |
| --- | --- |
| `hardware.wake_on_lan` | Required exact string: supported, unsupported or unknown |
| `hardware.suspend` | Required exact string: supported, unsupported or unknown |
| `hardware.architecture` | Optional exact installer execution target amd64 or arm64; omit if unknown or unsupported |
| `hardware.architecture_state` | Optional exact supported/unsupported/unknown target recognition; Linux always emits it. Supported requires a canonical architecture; unknown or unsupported omits architecture. This does not qualify the OS or userspace. |
| `hardware.userspace_bits` | Optional integer 32 or 64 (Linux Python pointer width); omit unknown; 32-bit is outside current Linux support scope |
| `hardware.model` | Optional trimmed printable ASCII label, 1–255 characters; not an authorization, profile or update selector |

The capability fields are not opt-in or an authorization interface.
`power_actions` remains the sole HTTP action advertisement; HMAC, nonce,
identity and configuration checks remain required. Linux suspend is
supported only with a valid positive effective-eligibility lease;
expiration returns unknown. A definite Pi/kernel/OS negative is
unsupported, VM policy is unknown, and a monitoring-only compatible
host may be unknown because no privileged suspend evidence is collected.
Temporary inhibitors do not revoke a positive eligibility lease.
A subsequent fresh root dispatch can still refuse a supported action.
Neither capability nor an HTTP 202 proves physical success. If a valid
action list contains suspend while hardware.suspend is unsupported or
unknown, the action list governs HTTP command gating; do not introduce
a second hardware-based authorization check. On an applicable PC
profile keep the advertised action available rather than presenting
it as unavailable solely because of the conflicting advisory field.
The agent still independently enforces the request. Pi-specific
profile rules remain separate.

Confirmed Raspberry Pi (any valid raspberrypi, compatible token) has
explicit unsupported WOL and suspend, independent of opt-in, model,
architecture or configured network interface. Omit the wol-metadata
feature and **all** wol_* fields. Other Linux hosts report WOL unknown:
a valid MAC/broadcast is not evidence of electrical wake. After
compatible/non-Pi evidence, retain the existing best-effort network
metadata (including null values when unavailable). Until that evidence
exists, omit the network metadata rather than publish a possible Pi
target. Positive Pi classification is sticky for the agent process.
Missing network fields alone are not a WOL denial or proof of support.
If a marked valid response explicitly denies WOL but carries wol_*
fields or the wol-metadata feature, ignore those targets and retain
the explicit denial. Never use a contradictory target to clear it.
Monitoring-only Linux retries unknown Pi classification in the existing
background worker using local observations only, not repeated policy
subprocesses or privileged queries.

The Edge driver's Linux no-wake profile is selected only when a valid
marked Linux response explicitly reports both WOL and suspend unsupported,
or when the corresponding identity-bound restriction was already recorded.
The profile removes Wake and Sleep controls; it does not change the
protocol's power_actions contract. Shutdown and reboot remain governed by
the exact advertised action list, host opt-in and HMAC checks. Switch On
is rejected when verified WOL is unsupported and must not send a magic
packet or publish Starting.

Example fragment, monitoring-only confirmed Pi (synthetic label):

```json
{
  "features": ["health", "metrics", "hardware-capabilities-v1"],
  "power_actions": [],
  "hardware": {
    "architecture": "arm64",
    "architecture_state": "supported",
    "userspace_bits": 64,
    "model": "Raspberry Pi 4 Model B",
    "wake_on_lan": "unsupported",
    "suspend": "unsupported"
  }
}
```

Consumers must validate the marker, object and required policy values
without coercion. Malformed marker-bearing policy is not legacy or a
valid unknown; do not grant new policy or wake targets, or erase last
verified explicit denial. Unknown additional keys in an otherwise valid
hardware object are ignored for forward-compatible additive extensions. Optional invalid target/bitness data cannot
authorize an update. A missing architecture_state is unknown, not a
known unsupported target, even when a canonical architecture is present.
Consumers must not treat that architecture as a recognised installer
target or use it for an architecture-specific offer. Known unsupported
architecture or 32-bit userspace must not receive an incompatible
installer offer. The
existing approved legacy rules for architecture-unknown Linux and
historical Windows are separate. Verify identity and endpoint before
accepting metadata. No new mDNS keys, routes, or protocol version.
The published legacy driver ignores the new fields; the D6a development
parser feeds diagnostics and the D6b durable wake policy. The latter
retains explicit denial across agent rollback and rejects locally before
wake transmission. D8 must implement profile/update behavior. The beta.1 pilot
remains monitoring-only and no Pi power routine is authorized by D3.

### `/v2/health` example

```json
{
  "protocol": "computer-host-agent", "api_version": 2,
  "platform": "linux", "id": "0b5553a0-9b6b-4ef7-83d8-fbe3c913719d",
  "status": "running", "boot_id": "46e33e61-d83e-44ce-ae39-d00c1dfeefcb",
  "uptime_seconds": 85946.1
}
```

### `/v2/metrics` field names

| Field | Meaning | Linux | Windows |
|---|---|---|---|
| `cpu_usage_percent` | Total CPU utilization, rolling ten-second window, percent (rc.4 agents) | Yes | Yes |
| `memory_usage_percent` | Memory utilization, percent | Yes | Yes |
| `memory_total_bytes` | Installed RAM | Yes | Yes |
| `memory_used_bytes` | Physical RAM used; total minus available (optional) | Yes | Yes |
| `memory_available_bytes` | Physical RAM available to programs (optional) | MemAvailable | AvailPhys |
| `disk_root_usage_percent` | System/root filesystem utilization | Yes | System drive |
| `disk_root_total_bytes` | Total capacity of the same root/system filesystem in bytes (optional; null if unavailable) | Yes | System drive |
| `disk_root_used_bytes` | Allocated blocks/space on root/system volume (optional) | f_blocks minus f_bfree | TotalSize minus TotalFreeSpace |
| `disk_root_available_bytes` | Available bytes on same filesystem/volume (optional) | f_bavail | AvailableFreeSpace |
| `uptime_seconds` | System/kernel uptime | Yes | Kernel uptime; Fast Startup may retain it |
| `boot_id` | Identifies a real boot session | Yes | Protected heuristic boot-session ID |
| `cpu_temperature_c` | Sensor temperature or `null` | If available | null |
| `cpu_temperature_label` | Source description | If available | null |
| `load_1m`, `load_5m`, `load_15m` | Linux load averages | Yes | Omit; not directly comparable |

Missing measurements may be JSON `null`. The Edge Driver skips unavailable
numeric data; it does not substitute zero or erase the last displayed
value.

Beginning with rc.4 agents, CPU utilization is 100 × (total counter
delta minus idle delta) / total counter delta over the most recent
complete ten-second window ending at the latest background sample.
Both agents collect approximately every two seconds using monotonic
clocks that include suspend. The in-memory history is bounded to 16
samples; requests cannot append to it. A jittered window start is estimated by
linear interpolation within the single bracketing counter interval;
counter differences are weighted by actual CPU time, not averaged as
individual percentages. Linux counts idle and iowait as idle, excludes
guest/guest_nice from the total (already included in user/nice), and
includes steal; Windows subtracts idle from kernel + user (kernel
includes idle). Platform accounting and Windows processor-group
limitations still apply; identical workloads need not yield identical
readings.

Until a full valid window exists (normally about ten seconds after agent
start), CPU is null. A failed/invalid sample, nonpositive counter delta,
impossible idle delta, clock regression or collection gap over four
seconds discards the old window; a cached result older than four seconds
is null. A fresh complete window is required after interruption. Reads
never advance collection or reset the baseline. This changes CPU
semantics, not protocol v2 fields or units. Earlier agents used
request-to-request Linux deltas or latest two-second Windows deltas.
SmartThings continues polling at its configured interval; existing
CPU-based routine thresholds may need adjustment.

`disk_root_total_bytes` is an **additive, optional** v2 metrics field. Old
agents may omit it; old drivers ignore it. It is measured for the same root
filesystem (Linux `/`) or system volume (Windows) as
`disk_root_usage_percent`. Linux uses `statvfs` filesystem capacity, not
sum of physical disks or a drive vendor's advertised capacity. The Edge
Driver converts bytes into GiB (2^30 bytes) for display. No device discovery,
identity, authentication or command semantics change.

### Optional used and available byte counts

The four additional v2 metrics `memory_used_bytes`,
`memory_available_bytes`, `disk_root_used_bytes` and
`disk_root_available_bytes` are **optional**. Older protocol-v2 agents
continue working without them. The Edge driver converts valid byte counts
into GiB rounded to one decimal; missing and invalid values are not invented.

For RAM, Linux `MemAvailable` and Windows `GlobalMemoryStatusEx.AvailPhys`
are used, with used = total − available. Linux `MemFree` is not equivalent
to available RAM because reclaimable page cache is excluded.

Filesystem used bytes are actual allocated blocks (`f_blocks - f_bfree` on
Linux and `TotalSize - TotalFreeSpace` on Windows), while available bytes
are those accessible to the process (`f_bavail` or
`AvailableFreeSpace`). Reserved blocks, btrfs accounting and quotas may
mean **Used + Available ≠ Total**. Existing disk percentage remains
`100 × (Total - Available) / Total`, and may therefore differ from
`100 × Used / Total`. Do not silently change its established automation semantics.

Existing custom capability attributes must retain their semantics. Account-level schemas, translations and presentations are independent of driver packaging; see [development and rollout](../development.md#capabilities-and-presentations).

## Authentication

* `GET /v2/challenge` returns a fresh lower-case 48-hex-character nonce
  valid for 30 seconds, with `expires_in: 30`. Requests may be rate-limited
  (HTTP 429; Linux includes Retry-After: 30). Power disabled returns 403.
* The key is 32 random bytes represented as 64 hex characters; the SmartThings
  device preference must contain the matching secret. Do not log or expose it.
* Signed requests have `Content-Length: 0` with **no request body**.
* Signature: `HMAC-SHA256(bytes.fromhex(key), ASCII("POST\n" + path + "\n" + nonce + "\n"))`.
* Header names: `X-ComputerHost-Nonce` and `X-ComputerHost-Signature`
  (lowercase hex signature). Nonces are one-time-use; invalid signatures
  do not consume them. Windows also binds a challenge to the requesting
  remote address; Linux does not. Reject request bodies and transfer encoding.
  No automatic replay of signed POSTs, including when a request was sent
  but its response was lost. Uncertain acceptance is not acknowledged as
  a successful action.
* POST response on acceptance is HTTP 202 including `accepted:true`, `action`,
  UUID and protocol envelope. Unauthorized=401, disabled=403,
  helper unavailable=503, unacceptable request=400/404.

Transport is plain HTTP: HMAC does **not** provide monitoring confidentiality,
end-to-end response integrity, or identity authentication for read-only calls.
Restrict inbound connections to a trusted LAN/hub. TLS/mutual authentication
can be considered in a later protocol revision after the hub's capabilities
and provisioning UX are investigated.

## Validation and error handling

The driver checks the protocol envelope, platform and expected installation
UUID at info, health, metrics, challenge and power-response boundaries.
An mDNS advertisement or matching UUID is not cryptographic identity proof.
A POST is accepted only with valid authorization and a supported action;
On Windows, HTTP 409 means another operation is pending or the OS reports a shutdown
already in progress, not successful acceptance. HTTP 503 covers immediate
helper/native failures. Windows checks power-disabled (403) before unknown
action (404); Linux checks in reverse order. Clients must not depend on
this precedence. Do not retry an uncertain accepted request.

Both agents enforce a five-second header deadline; Linux also caps HTTP
headers at 12 KiB. Both limit active connections to twelve globally and four
per remote source. Both agents allow 20 challenges per source per rolling
minute with at most 128 pending nonces. Linux also limits challenge
admission globally to 120 per rolling minute. The Edge
driver limits replies to 32 KiB and does not follow redirects. Its four-second
inactivity timeout is supplemented by an eight-second cooperative request
deadline (separate budgets for challenge and POST); fallback to inactivity
only is a compatibility limitation, not successful transport qualification.
See [security](../../SECURITY.md) for trust boundaries.

Windows and Linux use the same authentication construction and routes.
Power advertisement is opt-in and depends on host permissions and safe
credentials. WOL metadata is best effort; WOL magic packets are sent by
the hub, outside the HTTP protocol and without authentication. WOL does not
require authenticated shutdown/reboot/suspend to be enabled.

See [architecture](architecture.md) for discovery, state transitions and
platform-specific acceptance points, and [SmartThings settings](../smartthings.md)
for user-visible controls.

## Release consistency

Release engineering verifies the component-version constants against `release.json` and reads the running Windows agent's `/v2/info.agent_version` in native Windows CI. A reported runtime version mismatch is a release defect, even when protocol v2 is compatible. Existing protocol-v2 devices retain their UUID and profile component IDs across version updates.
