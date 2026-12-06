# Linux installer engineering reference

This is the current protected standalone installer contract, not installation
instructions. See [install on Linux](../install-linux.md) and [maintenance](../upgrade.md).
Production uses the schema-1 transaction journal. Request schema numbering,
journal schema numbering and experimental schema-2 primitives are distinct.
The current release is unsigned; the user must verify a trusted release
before executing it. No developer checkout is an authorized root payload.

## Components and trust boundary

| Source | Responsibility |
| --- | --- |
| linux-installer/application.go, install_ui.go, maintenance_screen.go | One interactive application: menu, inspection, setup, review and consent |
| framed_input.go, terminal_handoff.go | Revocable input ownership and restored terminal before authorization |
| cli.go | Noninteractive explicit action, fixed arguments and redacted result |
| installer_api.py, installer-api.sh | Read-only inspection/plan/runtime observations |
| bundle.go, bundle/, sync_bundle.py | Fixed embedded sources and manifest parity |
| protected_handoff.go, bootstrap.go | Verify staged executable bytes, protected elevated handoff, helper promotion and recovery routing |
| installer-entry.sh, installer_root.py | Installed-only interpreter and request/manifest validation |
| installer_transaction.py, install_core.py | Shared lifecycle engine, managed plan, service state, snapshots and rollback |
| payload_staging.py, transaction_journal.py | Protected durable staged bytes and write-ahead authority |
| credential_continuity.py, runtime_verify.py | Private same-process metadata comparison and redacted runtime gate |
| historical_snapshot.py, retained_state_eligibility.py | Local historical selection and explicit legacy reuse eligibility |
| persistent_wol.py, wol_ownership.py | Bounded NIC policy plan, apply/reversal and ownership evidence |

Trust the verified publisher/build, system Python, kernel, root and protected
filesystem; this is not a sandbox against malicious root or compromised
build authority. The ordinary-user wizard/CLI performs read-only preflight.
A plan is neither authorization nor a lock reservation. Demo does not
inspect the host; live preview does not elevate. Discovery does not
authenticate or pair a hub. Legacy mutating source shell entry points
refuse, including attempts to bypass protected adoption. Only the current
protected engine mutates managed host state.

### Authorization and executable handoff

The full-screen application returns an operation only after review and
literal confirmation. Stop the program, revoke its input access, wait for the last permitted
kernel read and restore/check terminal settings before any privilege prompt. Never let a
stale Bubble Tea/Ultraviolet read consume a password or shell input.
Passwords are handled by the OS, not the installer. Accessible mode uses
plain prompts with the same consent boundary; noninteractive CLI requires
supported already-authorized elevation, never waits for a password.
Interactive sudo/doas/run0/terminal su support is explicit; do not retry
another provider after denial.

The rc.5 protected handoff snapshots the running executable as data in a
caller-private directory, binds its SHA-256 digest and copies/checks it in
a fresh root-private executable directory under
`/usr/libexec/computer-host-lan-handoff`. The published rc.3 and rc.4
installers used executable storage under `/run/computer-host-lan` instead;
the old executable path is not accepted by the corrected root bootstrap.

The isolated system Python launcher walks the fixed root-owned parent
chain with pinned directory descriptors, no-follow opens and inode checks.
Existing directories must not be group/world writable; missing
`/usr/libexec` may be created under verified `/usr`. Never normalize
existing administrator directories. The handoff root and random
`handoff-<32 lowercase hexadecimal digits>` subdirectory have mode 0700,
as does the root-owned single-link regular executable named `installer`.
Validate the caller-owned snapshot directory (0700) and regular snapshot
(0600, one link, bounded size), source metadata stability, complete copy
and digest; sync the file and directory publication. Check destination
`fstatvfs` for `ST_NOEXEC` before execution. The Go bootstrap independently
checks the fixed path, directory/file metadata and the running executable's
inode. No fallback path, environment-selected staging, memfd, mount
policy change, or caller-owned root execution. Writable, executable,
protected storage at the fixed location is required even for privileged
status and recovery.

Bundled read-only inspection and planning invoke the known extracted
shell launcher through absolute `/bin/sh` with separate arguments, as the
ordinary user. Neither the temporary executable snapshot nor the bundled
read-only shell script needs an executable temporary filesystem.
An explicit external `-api` launcher retains direct-execution validation;
it is not silently interpreted as a shell script. Runtime coordination
locks remain under `/run`, which need not allow execution.

The launcher deletes only its own verified staging entry after a known
completed child or definite pre-exec failure, using descriptor-relative
identity checks. Unknown or interrupted entries remain private and inert.
A crash, abrupt termination or shutdown may leave a complete or partial
copy of the installer on persistent storage; reboot and normal uninstall
do not reclaim it. Each complete copy occupies approximately the size of
the standalone installer. The root directory itself is retained even when
empty. No automated sweep or reuse in rc.5; lifetime-lock-based reclamation
is deferred to a separate design. See [safe administrator guidance](../troubleshooting.md#abandoned-linux-installer-handoffs).
Cleanup failure must not convert a committed result into a failed
transaction. Never confuse these executable copies with the installed
helper or durable journal/payload stage.

Never run a caller-writable extracted Python tree as root. The root bootstrap validates
the embedded allowlist, prepares the installed helper under
/usr/libexec/computer-host-lan and uses only fixed system interpreter
locations (Python 3.10+, isolated -I -S -B). No elevated custom Python,
source paths, shell commands or credential paths from callers. The internal installed-only launcher is
`/usr/libexec/computer-host-lan/installer-entry.sh --request-stdin`; it is
called by the authorized bootstrap with validated request bytes, not a
user installation command. The installed
helper and payload manifest are validated for trusted ownership and
permissions. Do not replace a helper beneath an incomplete transaction;
status/recover use the existing compatible helper. A missing helper is not
proof that no journal/staging evidence exists.

### Requests and results

The Go/Python boundary uses bounded, exact-key, versioned JSON with duplicate
keys rejected. Schema 1 covers status/recover and install/upgrade/repair,
with explicit power preserve/enable/disable and optional validated interface;
install-like extensions bind reviewed reuse and WOL choices. Schema 2 wire
requests cover uninstall, backups, restore (name/digest), wol-check and
wol-remove. These do not imply a schema-2 production journal. Inspect/plan
reports read-only observations, not verified installation or connectivity.
Do not pass arbitrary paths, environment or shell fragments to privileged
operations. See parse_request and privilegedRequest.validate for exact
accepted fields; new fields require coordinated validation and compatibility
tests.

Results contain fixed status/error/recovery/identity/continuity enums,
secrets_included=false and optional WOL outcome. Never echo exceptions,
UUID, key, credential metadata, MAC, IP, interface/profile identifiers or
private journal content. Validate runtime version before reporting it.
CLI exit status: 0 completed, 1 failure/unknown, 2 invalid invocation,
3 outstanding recovery/cleanup. A definite launcher refusal before successful child execution is reported
with the fixed sanitized schema-1 envelope: `handoff_noexec` for
non-executable staging storage, `handoff_unavailable` for unavailable or
unsafe staging, and `untrusted_root_launcher` for snapshot/copy integrity
or bootstrap-path rejection. The outer decoder validates the complete
allowed envelope, not arbitrary stderr or a partial error code.
After possible child execution, a lost or invalid result remains
`outcome_unknown`; never classify it as a definite pre-bootstrap failure.
A missing transaction-state field is not evidence that an earlier journal
is clean. Status is not permission to recover an active transaction.

## Exclusive ownership and durability

| Fixed path | Purpose |
| --- | --- |
| /run/computer-host-lan/bootstrap.lock | Root-private lifetime exclusion across helper promotion/execution |
| /run/lock/linux-host-agent-install.lock | Shared lifecycle exclusion |
| /var/backups/linux-host-agent/wizard-transactions/lock and journal.json | Protected journal |
| /var/lib/computer-host-installer/staging/stage.lock | Staging coordination |
| /var/backups/linux-host-agent/snapshot-* | Private managed-file snapshots |
| /usr/libexec/computer-host-lan and controlled siblings | Installed helper and bounded promotion/rollback |
| /usr/libexec/computer-host-lan-handoff | Independent executable handoff root; not journal or payload staging |

Respect the lock ordering and hold ownership across each transition. Do not
drop/reacquire exclusion between eligibility and mutation; do not unlock an
inherited lock in a child. Existing directories/files must pass owner,
mode, type, link and no-follow checks; never normalize unsafe administrator
state to make it eligible. Shared legacy lock availability is a separate
risk from authorization.

The schema-1 journal records a fixed transaction ID, operation, stage and
snapshot references and legal phase transitions. Before mutation:

1. Acquire exclusive ownership, validate existing protocol/service state
   and fixed request. Create INSPECTED and bind the allowlisted staged
   payload to the transaction. Stage files are data, not authorization.
2. Persist STAGED and the private before-state snapshot (bounded fixed
   managed paths, types, ownership, permissions, service state). Sync the
   snapshot before SNAPSHOTTED.
3. Persist APPLYING before changing managed files, account/marker or
   service state. Apply the fixed plan; sync affected directories bottom-up.
4. ACTIVATING then VERIFYING: activate and validate the expected service,
   socket, managed files and matching runtime where applicable; verify
   retained credentials in the original process.
5. Persist COMMITTED only after successful gates. Retire stage and journal
   durably; a valid committed operation with cleanup pending is not a
   failed operation. No forward replay after interruption.

Use bounded regular files, exclusive/no-replace publication where required,
atomic rename and directory fsync. Validate exact allowed paths and
digests. A temporary record is not a durable transition; never promote an
uncommitted candidate simply because it is complete. A durable VERIFYING
predecessor plus uncertain COMMITTED temp requires rollback, not commit.
Recovery under a valid visible terminal record performs terminal cleanup
only. Partial/ambiguous journal or stage evidence is retained unless the
current checked schema and retirement guard establish safe cleanup.
Unknown schema and unsafe ownership fail closed.

## Operation and recovery policy

The managed file allowlist is defined by MANAGED_PATHS in install_core.py;
see the [installation inventory](../install-linux.md#whats-installed-and-what-stays-on-uninstall).
It does not authorize entire directory deletion or arbitrary system unit
changes. The rc.5 Go bootstrap checks the protected managed-parent chains
before helper promotion for install, upgrade, repair, uninstall and
historical restore, while holding the existing shared lifecycle exclusion.
The Python backend enforces the same policy before mutation and before
applied rollback. Check `/`, every existing ancestor and the fixed parent
paths `/opt/linux-host-agent`, `/etc/systemd/system`,
`/etc/systemd/system/linux-host-agent.service.d` and `/etc/avahi/services`
for real root-owned directories with no group/other write permission.
Missing managed parents may be created beneath a verified ancestor;
symlinks, non-directories, unsafe modes and owners are refused. No automatic
chmod/chown or remount. A refusal is `unsafe_managed_parent`; status and
pre-apply/terminal recovery remain available where other prerequisites pass.
If an applied rollback requires an unsafe parent, retain recovery evidence,
report `recovery_required` transaction state with `unsafe_managed_parent`,
and require administrator correction before retrying recovery. Supported stable service state (active/enabled versus stopped/
disabled) and managed file content/modes are rollback scope; transitional
or unsafe service states are refused/normalized rather than promised exact
reconstruction. Inspect/plan do not install. The engine does not change
firewalls, start Avahi, pair a device or bounce networking.

| Operation | Contract |
| --- | --- |
| Install / upgrade / repair | Fixed bundled payload, explicit power policy and validated interface selection; preserve custom state and credentials |
| Uninstall | Verify managed service/socket stopped and disabled, remove only managed files and verify enablement absence |
| Recover before APPLYING | Abort and retire staged data; never start forward install |
| Recover after APPLYING | Restore the validated current-before snapshot, service state, verify/sync and persist ROLLED_BACK |
| Recover terminal | Finish cleanup without reversing a committed outcome |
| Historical restore | Explicit selection of eligible local snapshot; capture a new current-before snapshot, apply only recorded managed state, verify and retain identity/key/WOL |
| Reuse retained legacy v2 state | Explicit REUSE after independent eligibility checks under lock; normal install plan, not arbitrary adoption |

Account, owner marker, private identity/key, local snapshots and protected
helper are intentionally retained on uninstall and rollback where created.
First start may create previously absent credentials; it is not promised
that rollback returns an entirely pristine OS. If installation/recovery
cannot be verified, preserve the evidence and return recovery_required;
never delete journal, backups or state to unblock setup. The status/cleanup
path must not claim success simply because a subsequent file check passed.

### Power configuration compatibility

The base service unit owns the executable, bind address and port. Its power
default is off; the project-managed `enable-power.conf` opts in with
`Environment=LINUX_HOST_ENABLE_POWER=1`. The agent also accepts the
historical explicit `--enable-power-control` flag. Only the exact value
`1` is an environment opt-in. The selected interpreter can change without
preserving an obsolete command line.

Install, upgrade and repair recognize the exact previous project drop-in
with a syntactically valid historical absolute interpreter path (including
/usr/local or /opt), or the current environment template. Recognition
does not relax the current privileged interpreter-selection rules. Preserve migrates an enabled historical option within the same
snapshot/journal as the agent and service. Disable removes the recognized
option. Non-standard or unsafe files are refused before managed mutation;
do not delete or overwrite them to bypass preflight. An administrator
should inspect the existing configuration and, if safe, move the original
file to a protected location outside systemd drop-in directories before
retrying with an explicit Enable or Disable choice. Do not discard custom
settings; review their effects before moving the file or reloading systemd.
Credentials and WOL policy are unaffected.

Historical backups recording the power drop-in restore the recorded
agent/unit/drop-in pair. Older partial backups that omit the option keep
the current power choice: for enabled power, a compatible legacy CLI
drop-in is derived only from the selected backup's recognized service
command, and verified inside the restore transaction. Unknown/custom
commands refuse before mutation; choose a backup recording the power
setting. This adaptation only affects the unrecorded optional path;
recorded files remain exact. A subsequent upgrade migrates it again.
Recovery restores the current-before snapshot and must still verify the
service state; a removed historical interpreter is not made available by
restoring files.

### Credential continuity

Private files installation-id and control-token under /var/lib/linux-host-agent
are agent-owned and excluded from managed snapshots. Never replace, copy,
restore, log or regenerate existing credentials to make installation succeed.
Use no-follow observation of directory/account and file metadata before
APPLYING and before terminal COMMITTED or ROLLED_BACK in the same process.
Compare device/inode, mode, owner, size, mtime/ctime and relevant link state;
distinguish absent/new files from retained files. Account mapping and
directory permissions must remain valid. First-start temporary hardlink
publication needs its narrowly allowed treatment; unexpected hardlinks
or unstable observation are unsafe.

No credential values/hashes or baseline are persisted or returned.
Metadata verification under trusted root is not cryptographic content proof.
A new recovery process cannot recreate the original baseline: report
not_verified even after successful managed-state rollback. Do not relabel
a failed continuity comparison as verified by later health checks. Durable
cross-interruption/reboot credential continuity is a later scope (#152).

### Historical local restore and retained-state reuse

Historical restore is not recovery. Select by bounded snapshot basename and
reviewed digest, reject traversal, links, unexpected files, invalid sizes,
modes, protocol or incompatible service state. Protected local backups
are validated as eligible v2 managed-file snapshots, never executed as
source. A digest binds selection; it is not independent publisher
authentication. The new journal points to the current-before snapshot,
not the selected historical source. Preserve existing ID/key and independently
configured persistent WOL; restore recorded interface pin when present,
leave unrecorded optional files unchanged. Interrupted restore rolls back
rather than replaying the historical operation.

Retained rc.2 state without registered agent is not clean install. Reuse
requires explicit consent and validated private layout, account, UUID/key,
stopped service state and compatible v2 backup evidence under the same
exclusion domain. Evidence supports protocol provenance, not cryptographic
binding of a key to a backup. Refuse v1, unknown or ambiguous state, unsafe
links/modes and outstanding recovery. Do not forge a marker or regenerate
identity to force adoption. Keep the existing SmartThings device.

## Persistent Wake-on-LAN

WOL is optional and separate from authenticated power. Fresh setup with
suggested wired NIC defaults Configure; upgrade/repair defaults Keep.
Keep/leave never write persistent or runtime WOL. Interface pinning alone
changes the agent's reported interface, not NIC wake policy.
Ordinary-user capability unknown (including permission denial) is not
unsupported. The privileged check independently validates the selected
physical wired adapter and visible reviewed policy. Confirmed unsupported
or unavailable capability returns unsupported/capability_unknown, permits
agent install and skips the pin; unsafe/changed policy is different and
refuses the proposed change. Fresh wizard may explicitly review leaving
WOL unchanged when optional preview unavailable. Do not suppress arbitrary
preview errors or silently authorize a different change.

Supported writable scope is the selected wired NetworkManager Ethernet
profile or a safe per-permanent-MAC systemd .link rule. Confirm actual
default-route/interface/profile selection and existing policy; do not
overwrite complex, conflicting or unknown administrator policy. Preserve
unrelated flags/settings, never activate a connection, restart networking
or alter routes. Apply magic wake immediately with ethtool where supported.
Do not mistake combined flags or unreadable capability for a safe policy.
Review binds exact visible policy/digest, then root replans under lock.
No mutation before durable transaction authority for install-like work.

Maintain root-private ownership records across restart, reboot, upgrade,
uninstall and reinstall. Ownership is not established by matching bytes
alone. Only reverse the installer's own known change after revalidation;
never clobber changed policy or use stale ownership to authorize a
different adapter/profile. On agent rollback, attempt WOL reversal but
do not prevent managed-agent recovery if WOL compensation fails.
Retain ownership evidence, report wol_review_required without leaking
network details. Do not treat unresolved NIC policy as permanent agent
recovery lock. Independent check/remove requires a clean journal and same
shared exclusion; REMOVE is explicit. Normal uninstall preserves WOL.
Separate removal must not reinstall or modify agent services.

## Evidence and scope boundaries

| Required invariant | Implementation / representative regression suite |
| --- | --- |
| I1 exclusive ownership; I2 durable write-ahead before mutation | installer_transaction.py, transaction_journal.py; test_installer_transaction.py, test_transaction_journal.py |
| I3 independent trust; I12 protected elevated execution | protected_handoff.go, bootstrap.go, installer_root.py; Go handoff/bootstrap tests, test_installer_root.py, test_installer_protocol_guard.py |
| I4 immutable bounded stage/snapshot intent; I5 compatible recovery | payload_staging.py, transaction_journal.py; test_payload_staging.py, test_transaction_journal.py |
| I6 no forward replay; I7 explicit rollback/retention; I8 verified outcome | installer_transaction.py, runtime_verify.py; test_installer_transaction.py, test_runtime_verifier.py |
| I9 preserve ambiguous evidence; I10 durable cleanup | journal/stage retirement checks, fault-injection tests; test_transaction_journal.py, test_payload_staging.py |
| I11 retained metadata continuity | credential_continuity.py; test_credential_continuity.py |
| Historical selection/reuse | test_historical_snapshot.py, test_retained_state_eligibility.py, transaction tests |
| WOL ownership and parity | test_persistent_wol.py and native NetworkManager property smoke; physical tests still needed per platform |
| Terminal ownership | framed_input.go, terminal_handoff.go, Go PTY integration/stress |

The Git repository retains earlier restore_adopt_* and wol_fs_* research
and fixture tests in its repository-only experimental/ area (excluded from
release source archives). These are not a second production installer or
permission to activate schema-2 journals. The current schema-1 journal does not bind
all schema-2 immutable intent/receipt semantics; mixed-version initial
write ambiguity, durable filesystem identity and cross-reboot continuity
need separate compatible design and qualification. Do not infer reboot-
stable identity from mount-local st_dev or f_fsid alone, including Btrfs.
Never weaken fail-closed handling or existing fixture tests during cleanup.
Formal signing and independently authenticated attestation integration
remain deferred under current release scope; ordinary SHA-256 integrity
does not authenticate a publisher.

Test on disposable roots or native CI without real authenticated power
requests. Fault-injection fixtures are not proof of arbitrary physical
power-loss durability. Real Gentoo results establish only the exact
reported build/platform; second Linux and Windows acceptance remain
separately tracked in [issue #119](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/119).
See [development and release process](../development.md) and the [rc.5 qualification record](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/229). Hosted mount tests establish only their measured mount/process scope; native ARM64 source testing is not a shipping ARM64 artifact. The native interrupted-handoff fixture covers post-exec loss before the request is supplied, not arbitrary interruption during copy or an applied transaction. Separate journal recovery tests establish their own fixture-specific behavior. See the exact versioned publication and physical evidence below; naturally occurring noexec Debian/Ubuntu hardware coverage remains outstanding.

### rc.5 pre-version-bump qualification record

This records implementation and qualification evidence, not release acceptance.
The immutable published rc.4 installer fails its privileged handoff on a
noexec /run; both exec-capable and non-executable Ubuntu 24.04 AMD64
runner variants were observed. See [investigation run 46964530113](https://github.com/ldeora/SmartThingsEdgeDrivers/actions/runs/46964530113)
and [scope approval](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/217#issuecomment-7358329543).
The same handoff design was used by rc.3. The runner label alone does not
establish mount policy. No version-only stable promotion of rc.4.

| Reviewed implementation | Exact PR head and successful runs | Scope |
| --- | --- | --- |
| [#231](https://github.com/ldeora/SmartThingsEdgeDrivers/pull/231) | fdf75bd; [paired control and smoke](https://github.com/ldeora/SmartThingsEdgeDrivers/actions/runs/46978180524), [release](https://github.com/ldeora/SmartThingsEdgeDrivers/actions/runs/46978180480) | Protected handoff, bundled read-only plan/preview, definite noexec staging refusal; published rc.4 negative control |
| [#232](https://github.com/ldeora/SmartThingsEdgeDrivers/pull/232) | 3d32287; [reference](https://github.com/ldeora/SmartThingsEdgeDrivers/actions/runs/46984251949), [native refusal](https://github.com/ldeora/SmartThingsEdgeDrivers/actions/runs/46984252149), [release](https://github.com/ldeora/SmartThingsEdgeDrivers/actions/runs/46984251977) | Managed parent validation before mutation, applied recovery refusal/retry fixtures |
| [#233](https://github.com/ldeora/SmartThingsEdgeDrivers/pull/233) | 9d3db3b; [release](https://github.com/ldeora/SmartThingsEdgeDrivers/actions/runs/46991908985), [native ARM64 and control](https://github.com/ldeora/SmartThingsEdgeDrivers/actions/runs/46991908924) | Assembled AMD64 fresh lifecycle under separate and combined noexec; combined host-wide runtime and mount restoration; native ARM64 test-only lifecycle |
| [#234](https://github.com/ldeora/SmartThingsEdgeDrivers/pull/234) | 624d608; [release](https://github.com/ldeora/SmartThingsEdgeDrivers/actions/runs/46994222044) | Pinned rc.3 and rc.4 upgrade, restore/re-upgrade under private combined noexec, actual rc.4 on 0777 /opt refusal and unchanged running state |
| [#235](https://github.com/ldeora/SmartThingsEdgeDrivers/pull/235) | 42726426; [release](https://github.com/ldeora/SmartThingsEdgeDrivers/actions/runs/47000230588) | Actual post-exec, pre-request handoff interruption, inert orphan, independently observed fresh copy, status/recover/uninstall and credential continuity |

All applicable PR-head workflows succeeded on the listed heads. The final
interruption increment had 14 successful release jobs. These are separate
historical qualification runs, not evidence for the final versioned
rc.5 asset. Preserve the immutable rc.4 publication record.

- The rc.3 historical lane demonstrates distinct restored agent, unit,
  drop-in and runtime version. The rc.4 lane demonstrates refusal,
  corrected-helper promotion and restore/re-upgrade mechanics; the
  pre-bump candidate has identical rc.4 agent/unit/drop-in bytes and
  version. Equality checks alone cannot prove restoration of distinct
  content. The actual versioned rc.5 lane must demonstrate the distinct
  rc.4 → rc.5 → rc.4 → rc.5 sequence. Do not require rewriting identical
  files solely to prove an implementation detail.
- Fresh AMD64 run/tmp lanes and historical/interruption lanes constrain
  the installer namespace; only the combined AMD64 host-wide lane
  establishes PID 1 and agent runtime noexec flags. Native ARM64 is
  source/test-only. Power checks verify configured actions, service/socket
  state and challenge; they do not execute electrical power transitions.
- Interruption is demonstrated only after exec before a request is
  supplied. No native interruption during copying, arbitrary child
  execution or applied transaction is claimed. Separate unit/transaction
  recovery fixtures do not establish arbitrary physical power-loss
  durability. Existing recovery behavior and test coverage are retained.
  No native full-screen privileged wizard lifecycle is claimed by the
  CLI/preview lanes; PTY/terminal tests and physical interactive
  acceptance are separate evidence.
- The previous rc.4 Gentoo report established one rc.4 suspend/resume and
  CPU-window recovery; four further F6 repetitions were waived for rc.4.
  No rc.4 command-to-status timing or repeatability result was supplied.
  Final fresh-identity WOL persistence after reboot (J6 record gap),
  recreated routine, presentation/duplicate/error checks, and D2
  app CPU full-load observation were not separately reported.
  See [physical evidence #217](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/217#issuecomment-7328597185)
  and [final observations](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/217#issuecomment-7329652235).
  These are residual limitations, not failures demonstrated on hardware.
  Windows hardware and broader platform scope remain unverified.

Before release, rerun exact versioned candidate CI, including any
path-filtered native source/paired control and Windows workflows absent
on the candidate head; verify expected jobs, checksums and reproducible
AMD64 assets. Record actual physical Debian/Ubuntu mount flags and
verified candidate installation/maintenance on that host and Gentoo.
Require explicit disposition of any missing physical coverage, independent
review and separate GitHub publication and public driver assignment
approval. Start a new soak after actual public distribution; the rc.4
soak cannot qualify a functionally changed rc.5 candidate.

## Published rc.5 qualification

The exact published source `e543e59735151ad785f3bff8111453810b3da089` passed all seven applicable
workflows, including the [15-job release run](https://github.com/ldeora/SmartThingsEdgeDrivers/actions/runs/47008192618),
[installer integration](https://github.com/ldeora/SmartThingsEdgeDrivers/actions/runs/47010205349)
and [native noexec regression](https://github.com/ldeora/SmartThingsEdgeDrivers/actions/runs/47010210677).
Both pinned historical noexec upgrade lanes passed with distinct agent
versions, including rc.4 → rc.5 → rc.4 → rc.5. Windows rc.3/rc.4
upgrade and rollback passed in native hosted CI. The Linux AMD64 installer
was independently reproduced; native Linux ARM64 remains source/test-only.

[Physical Gentoo A–G acceptance](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/217#issuecomment-7364939100) used the frozen
installer and exact Edge package. `/run` and `/tmp` were executable tmpfs;
protected handoff storage was a separate writable executable `/usr` Btrfs
subvolume. Upgrade, repair, historical restore/re-upgrade, retained-state
uninstall/reinstall, credential continuity and clean recovery passed.
Five suspend/wake cycles passed (22–24 s to Suspended, 6–7 s to Running),
and shutdown/WOL after reboot and retained-state reinstall passed.
This does not establish physical noexec, fresh-identity-specific rc.5
coverage or additional physical Windows behavior. The [review disposition](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/217#issuecomment-7364992194)
accepts native Linux CI plus Gentoo for this prerelease only; the remaining
physical coverage is explicitly outstanding.

[GitHub publication](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/217#issuecomment-7365269886) completed 2026-12-03T02:14:14Z;
all nine published asset digests and separately downloaded checksums match
the frozen set. [Public Edge assignment](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/217#issuecomment-7365328569) of exact package
`2026-12-03T01:26:23.283399092` completed 2026-12-03T02:18:01.381986012Z.
Renewed seven-day soak starts at that timestamp; earliest completion
2026-12-10T02:18:01.381986012Z subject to remaining stable gates.
No stable approval, rebuild, repackage or tag/asset change.

## Published v1.0.0 qualification

The stable tag resolves to `bdf7f78a59b1bce5a9b165784f67aa17217d9592`.
The [17-job release workflow](https://github.com/ldeora/SmartThingsEdgeDrivers/actions/runs/47650680235)
and all 39 exact-main checks passed. Both rc.5-to-stable upgrade lanes passed,
including combined noexec Linux upgrade/restore/re-upgrade, byte-identical
privileged helpers, and Windows Setup/ZIP rollback with retained identity,
key and settings. PR #273 corrected a test-only cancellation/disposal race.
The rc.5 physical Gentoo acceptance is retained as the host baseline; the
maintainer reported a successful supervised stable V4 hub smoke. Dedicated
physical Windows and naturally occurring Debian/Ubuntu noexec acceptance
were not performed and were explicitly waived as documented in #217.

[Publication evidence](https://github.com/ldeora/SmartThingsEdgeDrivers/issues/217#issuecomment-7458467387):
GitHub Latest was published at 2026-12-06T13:44:50Z and all nine remote
asset digests matched the verified set. The exact smoke-tested public Edge
package `2026-12-06T13:08:03.245167826` was assigned and read back by the
maintainer (channel last modified 2026-12-06T13:46:12.524018148Z).
The published tag and assets remain immutable; this post-publication
record on main is not their build source. No additional host acceptance,
independent signing or authenticated provenance is claimed.
