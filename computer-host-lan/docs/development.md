# Development and release engineering

For contributors and maintainers. End users should start with the
[installation guides](../README.md#get-started). See [architecture](reference/architecture.md),
[protocol v2](reference/protocol.md), and the [Linux installer engineering
reference](reference/linux-installer.md). Keep user instructions current;
put open design work in issues, not historical narratives in user guides.

## Current v1.1 qualification status

**Current published release:** [v1.1.0](https://github.com/ldeora/SmartThingsEdgeDrivers/releases/tag/computer-host-lan-v1.1.0), published 2026-12-14T12:45:59Z from exact frozen source `2c2ef265ad4450920d1e748f3c3e35964d8881cc`. The isolated release branch retained the exact RC1 ancestry and avoided unrelated Aqara changes. Independent review #346, eight exact-source workflows (69/69), retained artifact verification and approval #347, and ten successful hydra upgrade checks preceded publication. GitHub release 481622129 is Latest, with 13 approved assets and unchanged release notes. The approved checksum manifest SHA-256 is `b4941b146e0e812bfccf5a45b0c5d768bd66486c5541384e21eb44829237c857`.

The last public prerelease remains v1.1.0-rc.1 (2026-12-11), source `519bf65ed930e2d093ab012692afeb765be1a8b2`; #322 and #323 preserve its publication and advertising history. The maintainer closed the soak on 2026-12-14. GitHub publication is complete; final SmartThings advertising qualification, D3 and public assignments are separate and still pending. The frozen source and published assets remain immutable. The main integration uses the pinned published-baseline handling to replay the original promotion on the exact tag, not on the combined repository tree.

Hydra beta.5 private acceptance and the existing no-wake stand-in passed;
the physical Pi beta.4 upgrade, no-wake migration and later Restart/Shutdown
and recovery passed within recorded limits. Direct cloud profile/journal
evidence was not collected. The Pi beta.5 update was not requested or
installed; the existing participant stays on beta.4 until final v1.1.0.
The scoped Windows beta.5 fresh installation passed Setup, discovery,
telemetry and optional power. Same-device upgrade continuity is not
applicable to the first-time tester; Windows Modern Standby enforcement
remains deferred. The live unauthorized mDNS-name attempt on hydra did
not reach HTTP 421; automated rejection tests are separate.
RC1 release run 48804080471 passed all 36 jobs, including the six published
beta.4/beta.5 native upgrade lanes. Stable release run 49281337404 passed all 36 jobs. The reviewer accepted the absence of a dedicated RC1-to-stable lane; the actual hydra RC1-to-stable upgrade passed all ten checks. The immutable beta.1
pilot remains unchanged.

## Build and test

Work from the computer-host-lan directory in the monorepo. Use separate
disposable build/test environments. Do not elevate a development checkout
or run real power commands during automated tests.

Linux agent and Edge fixtures:

```sh
python3 -m pip install -r requirements-test.txt
python3 -m unittest discover -s tests -q
python3 scripts/ci/smoke_agent.py
```

Install liblua5.4 for mandatory Lua regression tests; CI sets
COMPUTER_HOST_REQUIRE_LUA=1. The Linux workflow also runs native cosock
transport integration and an isolated NetworkManager property smoke.
Containers cover Debian/Ubuntu/Fedora source compatibility, not real
systemd boot or physical WOL.

Linux standalone installer (Go version from release.json; currently
1.25.14):

```sh
cd linux-installer
python3 sync_bundle.py --check
python3 ../scripts/ci/generate_installer_channel.py --check
go mod verify
go test ./...
go test -race ./...
go vet ./...
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 GOAMD64=v1 go build -trimpath -o computer-host-linux-installer-amd64 .
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 GOARM64=v8.0 go build -trimpath -o computer-host-linux-installer-arm64 .
```

The reviewed release targets are listed in `release.json` and validated by
`scripts/ci/linux_targets.py`. Release CI builds two independent replicas
on each target's native hosted runner and verifies byte identity, target
metadata and target-specific third-party notices. A local cross-build is
useful for compile checks, but is not a reproducible release artifact or
physical Raspberry Pi qualification. Build-info JSON now includes `goarch`
and `goarch_level` for each architecture, including AMD64. This is a
v1.1 release-tooling change; the published v1.0 assets stay unchanged.


Only demo/preview or unprivileged test workflows are appropriate for a
development build. When an authoritative agent/script/unit changes,
run sync_bundle.py and review the embedded diff in the same commit.
CI rejects stale payload bytes. Do not edit bundle copies independently.
For subsequent installers, set the explicit `installer_channel` in `release.json`
and run `python3 scripts/ci/generate_installer_channel.py` from the project root.
Commit the generated Go, Inno and connection HTML files together. Stable and
beta versions must select their matching channel; RC routing is an explicit
maintainer decision. The Windows fallback README is generated from the same
selector. Build checks reject drift, invalid metadata or cross-track selection;
no runtime lookup or channel reassignment is involved. Published beta.4 assets
retain their historical embedded link; regenerate only for a new candidate.
Release builds must use the exact CI build flags and clean VCS identity
rather than treating a local development binary as a distributable.
Reconcile Linux third-party notices against the actual linked module
graph and build-info; preserve full upstream license texts.

Windows uses .NET 10, Windows PowerShell 5.1 and Inno Setup 7; build/test
the solution on a native Windows CI worker. The release workflow publishes
self-contained win-x64, builds the hub discovery helper, compiles Setup,
and exercises the extracted PowerShell kit. For native development, run dotnet build on the agent project, dotnet run on the contract test project, then Publish-WindowsAgent.ps1 and Smoke-WindowsAgent.ps1 in windows-agent. ARM64 cross-build is not
native qualification. Inspect the workflow for exact commands, compiler
version and build flags. Never invoke shutdown/suspend on CI.

## Experimental research (repository only)

The `experimental/` area retains earlier restore/adoption, historical
expectation and alternative WOL investigation code and fixture tests.
It is intentionally outside the supported release source archives and
embedded installer. Do not install or elevate these scripts, infer
production support from them, or add them to the production import path.
Use only disposable fixture environments; see `experimental/README.md`
in the repository for the inventory and test command:

```sh
python3 -B -m unittest discover -s experimental/tests -q
```

The Linux workflow runs this separate research suite on Python 3.10–3.14.
The ordinary production test command and distribution containers do not
discover it. The shipping persistent WOL and historical recovery
implementation remains in scripts and retains its own tests.

## CI and documentation contracts

| Workflow under repository .github/workflows | Responsibility |
| --- | --- |
| computer-host-linux.yml | Python 3.10–3.14, Lua, distro smoke, native cosock, NetworkManager, source archive and separate research-fixture matrix |
| computer-host-linux-installer.yml | Shared native AMD64/ARM64 Go, embedded parity, PTY/terminal stress, integration and license evidence |
| computer-host-linux-arm64.yml | Native ARM64 Python/Edge, transport and Debian container qualification |
| computer-host-windows.yml | .NET contract/service/power tests and ARM64 build |
| computer-host-inno.yml | Native Setup GUI and lifecycle/upgrade/uninstall |
| computer-host-release.yml | Exact-source unsigned candidate, independently reproducible AMD64/ARM64 binaries, Windows installer, archive checks, native AMD64 fresh/upgrade/restore and interrupted-handoff qualification, exact ARM64 lifecycle and combined noexec installer-namespace qualification |
| computer-host-linux-noexec.yml | Immutable published rc.4 paired exec/noexec control, native handoff/staging refusal smoke and native ARM64 test-only lifecycle |
| computer-host-docs.yml | Strict tracked links/anchors, generated user/Windows ZIP links and independent pinned actionlint for all workflows |
| computer-host-linux-attested-release.yml | Separate optional protected attestation workflow, not ordinary release publication |

Run applicable CI on PR head and final merged commit. Explicitly dispatch
any path-filtered workflow missing on the final candidate. Do not merge
a runtime regression because documentation changed. Preserve tests of
state inference, identity, ACLs, protocol, journal recovery, terminal
handoff, WOL policy and secret redaction. Verify that expected workflows
and jobs actually exist and passed on the exact head; a malformed workflow
can create no PR check. The independent all-PR syntax gate must pass.
The runner-label exception for the already-qualified Ubuntu 26.04 label is
narrow; do not suppress syntax or expression diagnostics.

For rc.5 filesystem qualification, use disposable hosted systemd VMs with
explicit mount flags and actual root execution probes. Private mount
namespaces constrain installer processes, not the agent started by PID 1.
The combined AMD64 host-wide lane measures PID 1 and agent mount flags,
restores original policy and re-probes it. The paired immutable rc.4
negative control is narrowly path-triggered/manual; its green result
reproduces the old defect rather than qualifying the old installer. Both
published rc.3 and rc.4 historical upgrade lanes must pass on the exact
assembled versioned candidate, including the distinguishable rc.4 → rc.5
→ rc.4 restore → rc.5 sequence. Published rc.5 ARM64 evidence is native
source/test-only, never a published rc.5 asset. On the isolated v1.1
qualification branch, the assembled ARM64 binary also runs a combined
noexec lifecycle in a private installer mount namespace; the AMD64
host-wide lane and the independent ARM64 source-only lane are retained.
Record actual physical Debian/Ubuntu and Gentoo
acceptance separately; never change mount policy or inject failure on a
working user's host. See the [filesystem qualification record](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/229) and [release gate](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/217).

User guide packaging is selected by scripts/ci/user_docs.py, consumed by
build_release.py and build_windows_kit.py. Keep relative paths valid in
both actual ZIPs. Test notices, images and internal checksums; Setup's
notice path must match. Current download links and installer filenames
are checked against release.json; documented defaults/ranges and status
values are checked against actual profiles/capability. Keep development
history out of user downloads. Use the source ZIP for source work.

## Capabilities and presentations

End users install the existing channel driver; they do not register
custom capabilities. Maintainers use the account-owned namespace
oceancircle09600; a fork needs its own namespace and consistently updated
references. Six custom capability IDs (version 1) are computerHostStatus,
computerCpuUsage, computerMemoryUsage, computerDiskUsage, computerUptime,
linuxLoad. Preserve existing IDs, attributes, command/routine semantics
and translations. Only additive compatible metrics may be added to v2.

For first registration only, confirm the namespace and absence of the
capability; from edge-driver/ use:

```sh
smartthings capabilities:namespaces
smartthings capabilities
smartthings capabilities:create --namespace oceancircle09600 -i custom-capabilities/computerHostStatus.json
smartthings capabilities:presentation:create oceancircle09600.computerHostStatus -i custom-capabilities/computerHostStatus.presentation.json
```

Repeat for the other five only if absent, verify returned IDs. Existing
resources use deliberate update, never delete/recreate. Account-level
definitions, translations and presentations are separate from driver
packaging and affect every consumer, even older installed drivers.

Before any account mutation, confirm ownership, other consumers, live
schema, translations and presentation; save comparison evidence and a
known canonical Git rollback source. **The CLI presentation read can
return translated text rather than stored i18n placeholders. It is not
a safe rollback upload.** Compare per key/type, ignoring only expected
localized text differences; stop on unexpected drift. Use the known
canonical repository file with placeholders for upload/rollback. Do not
overwrite unrelated live changes. Get separate maintainer approval for
account-level changes.

For an isolated Host Status presentation update, from edge-driver/:

```sh
smartthings capabilities:presentation oceancircle09600.computerHostStatus 1 -j
# After comparison and explicit approval:
smartthings capabilities:presentation:update oceancircle09600.computerHostStatus 1 -i custom-capabilities/computerHostStatus.presentation.json
```

Check returned stored placeholders and expected values. Do not use the
bulk scripts/publish-presentations.sh --apply for an isolated edit; its
default dry run previews all six presentations and twelve translations.
Stop on API failure; never delete/recreate a capability as a workaround.
Rollback with reviewed pre-change canonical Git bytes, not localized
CLI output. Embedded deviceConfig must list every component and capability
in detail/automation views; test device presentation and routine compatibility.

### Live Unreachable colour rollback

The account-level Host Status presentation update has been live since
2026-11-28 (maintainer-reported Linux stop/start verification): Unreachable
is inactive in dashboard, detail and automation. This is separate from
the driver tile layout; Windows and English-label confirmation remain open.
The canonical [pre-change presentation](https://github.com/ldeora/SmartThingsEdgeDrivers/blob/3060925374e8313705baf4d12d7281c3a08f7568/computer-host-lan/edge-driver/custom-capabilities/computerHostStatus.presentation.json)
differs from the current file only in the three unreachable types (active
before, inactive now). From the repository root, extract it for review:

```sh
git show 3060925374e8313705baf4d12d7281c3a08f7568:computer-host-lan/edge-driver/custom-capabilities/computerHostStatus.presentation.json > computerHostStatus.presentation.before-192.json
smartthings capabilities:presentation oceancircle09600.computerHostStatus 1 -j
```

Compare the live presentation against both canonical versions per key/type,
allowing only expected translated labels. Stop on unrelated drift or API
failure. Only if rollback is needed and explicitly approved, from the
same directory:

```sh
smartthings capabilities:presentation:update oceancircle09600.computerHostStatus 1 -i computerHostStatus.presentation.before-192.json
```

Verify the returned stored i18n placeholders and all three unreachable
types (active), then check the app after propagation. Never upload the
localized CLI read or run the bulk presentation publisher. No driver
repackaging, re-pairing or other capability update is needed.

For additive schema changes, verify existing schema before updating,
apply reviewed definitions/translations/presentation in controlled order,
verify live registry and actual hub, then test agents and driver.
Missing optional values must not emit zero or poison emission caches;
preserve existing disk percentage semantics. Standard SmartThings
temperatureMeasurement/momentary are not ours to overwrite. Verify
actual app English/German labels and routines; registry synchronization
may need propagation or supervised hub restart, not device deletion.

Package from the exact reviewed candidate checkout:

```sh
smartthings edge:drivers:package ./edge-driver
```

Record driver ID, generated platform package version and source SHA.
Assign that exact version to a private development channel, verify actual
installed version on the test hub, and compare existing presentation,
metrics, routines and physical actions. Do not re-pair valid devices.
Retain previous package version for rollback; account-level rollback is
separate. No public assignment or account mutation without explicit approval.

## Release procedure

1. Decide version and scope; update integration/component versions,
   release.json, current notes, installer/version tests and current
   download references together. Protocol v2 remains backward-compatible
   for existing fields. Do not mark a candidate published because CI passed.
2. Review/merge the release-prep PR; freeze exact merged SHA. All applicable
   workflows must pass on that SHA. Download the complete unsigned candidate
   artifact from computer-host-release.yml; do not mix commits or builds.
3. Verify unified SHA256SUMS.txt, Windows internal BUILD-INFO.json and
   FILES.sha256, source release.json, Linux standalone binary checksum,
   build-info JSON and third-party notices. Verify reproducible Linux build,
   clean VCS revision, component versions and actual release asset set.
   Ordinary CI is not publication or publisher authentication.
4. Install verified final candidate on private test hardware/channel; record
   exact build and driver package version, upgrades and continuity, telemetry,
   recovery, power and known limitations. Test with older supported v2
   agents and multiple computers. Record scoped results, not aggregate
   claims. Keep current qualification and exceptions in
   [issue #119](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/119).
5. Obtain explicit publication approval and required licensing review.
   Current policy permits unsigned packages and defers formal signing/
   independent attestation integration; this is not a waiver of redistribution
   obligations. No automatic public release from CI. Create a new tag at
   the frozen SHA, create draft release with exact vetted notes/assets,
   download and verify all uploaded hashes against the original manifest,
   publish (prerelease for RC/beta), then independently verify public tag,
   asset count, checksums and release metadata. Never move a published tag
   or replace published assets under the same version.
6. Record the verified published tag, source commit, UTC publication time,
   URL and manifest digest in release.json last_published, update the
   published stage and published URL on the appropriate development or stable line, and retain the prior record
   during preparation of a new candidate. Main's stage describes the
   release version, not the identity of every later CI build. Do not set
   it to published until the exact release is independently verified.
7. After verified stable publication, stage the complete advertising inventory
   using the approved public assets. Build and retain both an empty reference
   ZIP and an advertising ZIP, compare actual file members (only the inventory
   may differ), retain hashes and receipt, then upload only the exact retained
   advertising ZIP. Qualify it on Development, including the older v1.0.0
   monitoring-only agent compatibility check (or accepted equivalent field
   evidence). Notify the Pi tester and obtain separate approval before assigning
   the same package to Stable and Beta Testers. Verify all three assignments
   and installed version. Do not repackage after acceptance. Announce only when
   the GitHub release and public distribution agree. Record platform package
   version separately; never infer public assignment from GitHub. Preserve the
   exact tagged source through a post-publication merge commit into main, with
   the reviewed pinned published-baseline handling and release records.

Ordinary candidate assets include documentation/source ZIP, Windows x64
ZIP and Setup.exe, and a Linux installer with checksum/build-info/notices
for each enabled target, plus unified SHA256SUMS.txt. The two-target v1.1
prototype requires twelve checksummed assets plus the checksum manifest
(thirteen publication assets; intermediate CI evidence is separate). Verify the precise workflow contract, not this
summary alone. For redistribution see [notices](THIRD-PARTY-NOTICES.md).

The isolated Raspberry Pi qualification branch combined the rc.5 safety
baseline and reviewed ARM64 prototype. Its immutable beta.1 pilot was
published on 2026-12-03, without a beta Edge assignment. The historical
rc.5-labelled qualification builds remain internal evidence and must not
be distributed. At the time of this historical qualification, ordinary PC users used stable v1.0.0. Beta.3 enabled the distinct Linux migration gate with beta.2 host
versions. The v1.1.0-beta.4 private qualification candidate advances
all component versions, includes #193/#41 and retains the exact-version
Linux migration gate and prior journal history. Keep both architecture targets, published upgrade
baselines and the empty update inventory. Exact-build CI,
independent review, private acceptance and explicit approval are required
before delivery. Preserve the existing beta.1 Pi installation until
migration instructions are provided; do not replace the published pilot ZIP.

### D9 physical PC acceptance

The beta.4 hydra physical acceptance is complete and recorded in
[PR #290](https://github.com/ldeora/SmartThingsEdgeDrivers/pull/290)
and the [hydra evidence record](https://github.com/ldeora/SmartThingsEdgeDrivers/blob/e1a2d74f6f514f63dfa8c946429e388aeed05d49/computer-host-lan/docs/design/v1.1-beta4-hydra-physical-acceptance.md).
The exact beta.4 Linux AMD64 installer upgraded hydra in place; identity,
control-token continuity, existing device/preferences, persistent WOL and
power choice were preserved; agent version and monitoring were verified.
Both #193 B1/B2 physical Restart checks passed. The maintainer accepted
the #41 physical qualification for the explicit-IP and empty-host paths
and recovery. The unauthorized mDNS name was not resolved by the hub,
so no live HTTP 421 was observed.

This closes the hydra beta.4 physical scope only. It does not claim that
the beta.2 suspend/WOL cycles were repeated on beta.4, or that physical
Windows beta.4 regression, beta.4 Pi preflight/upgrade/migration or a
real firmware-update offer lifecycle is complete. The hosted Linux
upgrade lane intentionally suppresses suspend on virtualized hardware;
it does not qualify physical sleep. Windows retains v1.0 suspend behavior
per #287; #250 remains draft. Windows monitoring, same-name profile
update and supported power regression remain separate physical gates.
Do not bypass hardware policy to pass a test. Keep migration and update
advertising separate: a later distinct package must be qualified
against the verified published inventory.

### D9 private hub rollback acceptance (historical beta.2 plan)

The maintainer removed the beta.2 driver rollback test from this phase:
general distribution is driver-first, with matching host installers
following. Beta.2 rollback was not tested. The following historical
procedure is retained as a reference, not a pending beta.2 task. A
migration-capable package has different recovery risks; its rollback
and reverse-migration gates are not waived.

Before installing beta.2, record the installed stable 0.4.9 package
(`2026-12-06T13:08:03.245167826`), its channel availability, and the
existing Computer Host LAN device pages, device identities, routines
and preferences on the development hub. The hub is also used for everyday
operation: a same-driver package update affects all its Computer Host LAN
devices. Confirm the rollback package is available before proceeding.
Keep the public channel unchanged and do not delete, re-pair or recreate
devices or routines. Do not expose private keys or identifiers in reports.

After private beta.2 acceptance, reinstall the exact known-good stable
0.4.9 package from the existing channel on this hub only. Verify the
actual installed package and allow normal presentation refresh. Check
that every existing Computer Host LAN device returns to the stable
layout (including removal of the beta firmware tile), retains its
identity and preferences, and continues monitoring and working with
its existing routines. Check mixed-version compatibility with the
beta.2 agent left installed; do not conflate driver rollback with
agent rollback. Record PASS/FAIL/NOT TESTED per affected device and
routine, with any cached or persistent presentation differences.
Do not declare rollback successful merely because the package install
succeeded. If the stable presentation or continuity does not recover,
stop, preserve evidence and investigate; do not force recovery by
re-pairing, resetting preferences or deleting routines. For that historical procedure, return
the hub to beta.2 only after a successful rollback or explicitly
reviewed disposition. No public assignment or automatic migration
activation is part of this test.

### Raspberry Pi Stage A — monitoring-only qualification

The Stage A release job uses a checksum-verified assembled ARM64 installer
on a fresh disposable hosted VM. It explicitly selects disabled power and
WOL Keep, verifies an inactive and disabled power socket, protocol-v2
telemetry and HTTP 403 responses from the challenge and all three power
endpoints without supplying valid credentials or sending a magic packet.
It compares installer WOL ownership, observed runtime WOL modes where
available, and persistent network configuration before and after the install.
It verifies that both power-opt-in and WOL-interface drop-ins are absent.
The log distinguishes no eligible wired adapter from incomplete runtime
observation, reporting counts only; unexercised checks are not qualified.
Physical Raspberry Pi evidence is separate and remains mandatory.

For the physical pilot, use only a separately versioned, reviewed beta
package, delivered directly by the maintainer after exact-build CI and
checksum verification. Build the distributable package only from a
successful push or workflow_dispatch release run on the frozen qualification
branch head. Pull request merge-ref builds are review evidence only, even
when their file tree matches the approved head. Before handoff, verify the
actual source SHA in the assembled build-info, the complete checksum
manifest and the ARM64 executable digest; record the source SHA, run ID and
verified digest in issue #216. Testers must not elevate anything other than
the qualified, checksum-verified beta supplied by the maintainer. The public
Edge driver was 0.4.9-rc.5 at pilot publication and is now stable 0.4.9;
the development beta driver is not publicly deployed. Record actual mixed-version
hub compatibility from the pilot. See the [pilot guide](raspberry-pi-pilot.md).
If the candidate bytes change after pilot distribution, use a new beta
version for further distribution; do not reuse the version for different
bytes or imply that pilot evidence qualifies a changed public release.
Run the installer as an ordinary user: in the wizard select disabled power
and **Keep** at the WOL
step (a fresh wired NIC otherwise defaults to Configure), or use
`./installer cli install --confirm INSTALL --power disable --wol keep`
with the actual verified versioned installer filename. Disable the
SmartThings power-command preference; do not use On or Wake, set a WOL
MAC override, or create routines invoking them. The existing public Edge
driver can still send a magic packet and display Starting even with
power commands disabled. Stage A must not exercise that path.

Record model, OS, kernel/userspace architecture, network transport, and
`findmnt -T /run` and `findmnt -T /tmp` mount options, together with
managed-parent modes and before/after WOL ownership and available hardware
WOL observation. Do not change mount flags, NIC settings, or power
policy to make a test pass. Never publish MAC addresses, control tokens,
raw configuration, or identity hashes.

## Stable qualification

The living stable decision is tracked in issue #119; preserve exact version,
commit, checksums, hub model/firmware, OS/NIC, PASS/FAIL/NOT TESTED/N/A and
approved scope dispositions. Prior prerelease publication never marks an
outstanding test passed. Preserve two physical Windows 11 hosts with
different NICs, Gentoo plus another supported Linux host (Debian/Ubuntu),
WOL persistence and retained identity, Windows GUI and network behavior,
Linux accessibility/authorization and recovery, mixed-agent/device
continuity, transport/hub checks and the seven-day real-hardware soak.
No physical wake guarantee from build/container evidence.
The earlier gate and qualification details remain accessible in the
[pinned pre-cleanup record](https://github.com/ldeora/SmartThingsEdgeDrivers/blob/ae6a53d870df67a1e3756a06ed9857731d8ba8a5/computer-host-lan/docs/release/RC3-READINESS.md).
Specifically retain a clean physical NetworkManager lifecycle and minimal
Linux installation without ethtool; run0 on a suitably configured host,
plain accessible UI and custom port/firewall/Avahi checks; Windows first
search painting, retry/manual IP and scope, scaling, retained-state
refusal only on disposable systems; separate hub-IP and host DHCP/port
changes, DNS-SD rediscovery within 180 seconds after restored connectivity,
same-UUID competing endpoint and WOL metadata revalidation on a disposable
fixture. Repeat exact-candidate Edge transport checks: one hour normal
monitoring, accepted-command timing, slow challenge/POST and slow
headers/body on disposable listeners, cleanup/recovery and no scheduler
fallback. Report generic command errors separately from acceptance; never
retry an uncertain POST. Historical results cannot satisfy a new build's
qualification. For historical stable gate details see the [pinned gates](https://github.com/ldeora/SmartThingsEdgeDrivers/blob/ae6a53d870df67a1e3756a06ed9857731d8ba8a5/computer-host-lan/docs/release/V1-RELEASE-GATES.md). Use safe
volunteer tests in [testing](testing.md); destructive/unsafe-state tests
belong only in disposable fixtures. Unverified or unsupported hardware
must be distinguished from defects. Separate account-level rollout evidence
from driver package evidence. Never publish raw IDs, addresses, tokens,
nonce/signature or unreviewed logs.

Stable 1.0 does not require adding TLS, automatic pairing/key rotation,
new metrics or OS support, new installers/package managers, or deferred
signing infrastructure beyond the approved scope. Fix blocking regression
or document an explicitly approved scope change, never silently waive
qualification. Keep a version-matched known-good rollback path.
