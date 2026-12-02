# rc.5 Linux installer filesystem safety — implementation contract

Status: proposed design for independent review; not a claim that rc.5 exists or that the current installer supports noexec. Maintainer approved the correction scope in #217. This increment changes no production code.

## Baselines and scope

- Published rc.4: ad2e15e65033529291a55593f6feb74229669a9e; current main d85e0ae00eec0b1cce51ca1e78d1ba80f47db33d (post-publication metadata).
- #229 is the stable blocker. #228 retains diagnostic history. #227 is a separate approved correction. #216 prototype b213ae2 stays frozen until stable; no ARM64 release packaging or new features in rc.5.
- The published handoff copies to /run/computer-host-lan/handoff-*/installer and executes there. Qualification run 46964530113 demonstrated root execution denial and published rc.4 install/status failure on a noexec /run. The same runner label also yields exec-capable VMs. The mount configuration, not the runner label or architecture, is the relevant prerequisite.
- Do not modify the published assets, tags, or channel. No version-only promotion. New candidate bytes, independent review, exact-asset tests, physical acceptance, explicit publication approval and renewed soak are required.

## WP1 — executable handoff

### Fixed roles and trust boundary

| Path | Role |
| --- | --- |
| /usr/libexec/computer-host-lan-handoff | Proposed dedicated root-private executable staging root (0700) |
| /usr/libexec/computer-host-lan | Existing trusted helper and its existing promotion siblings; unchanged |
| /run/computer-host-lan/bootstrap.lock | Existing root-private lifetime lock; unchanged |
| /run/lock/linux-host-agent-install.lock | Existing shared lifecycle lock; unchanged |
| /var/lib/linux-host-agent | Existing identity and control token; unchanged |

### Implementation checklist (WP1/WP3)

1. **Fixed location.** Use the dedicated /usr/libexec/computer-host-lan-handoff root, independent of the installed helper. Both the privileged Python launcher and Go bootstrap must enforce this fixed location. No environment-derived path, fallback, memfd, filesystem remount in the product, or execution of the user-owned installer as root. Writable, executable, protected /usr/libexec is required for supported installation and maintenance; the existing installed helper already relies on this location. The fixed staging root must also be available for privileged status. Document and report refusal on read-only or noexec staging rather than silently bypassing policy.
2. **Protected parent chain.** Walk privileged parent components with pinned descriptors and O_DIRECTORY|O_NOFOLLOW; root ownership and no group/world write at every component. If /usr/libexec is absent, create only that fixed component under validated /usr. Never normalize existing ownership or modes. Validate created paths and fsync parents. Reject symlinks, non-directories, unsafe modes and owners.
3. **Mount policy.** Check actual destination fstatvfs/ST_NOEXEC before copying; retain actual exec failure handling. Mode bits alone do not prove executable storage. The caller-owned snapshot may remain in private temporary storage as data, never executed.
4. **Snapshot and copy.** Retain strict provider/argument contract, isolated system Python, bounded request decoder, caller UID/source metadata, no-follow/nonblocking opens, descriptor/path identity, source stability, size limit, SHA-256, exclusive fresh copy, fsync, single link, root ownership and exact 0700 modes.
5. **Root bootstrap.** Independently validate the complete protected parent chain, staging-root mode, random directory name, executable metadata and running inode. Reject direct internal bootstrap invocation and any old /run execution path in the new binary. Keep existing runtime and helper promotion locks and ordering.
6. **Unprivileged read-only API (#229).** makeEmbeddedReadOnlyAPI (install_ui.go) extracts scripts/installer-api.sh into the caller's temporary directory; apiClient.call (live.go) currently executes that path directly. On a noexec temporary mount, inspection and planning fail before elevation. Invoke the known bundled shell script as an argument to absolute /bin/sh, without shell command composition, still as the ordinary user, preserving bounded output, timeout, error decoding and cleanup. Do not treat arbitrary external -api launchers as shell scripts or change their existing direct-execution validation. Audit the bundled shell's subordinate invocations and remaining exec paths; test CLI and wizard inspect/plan under noexec temporary storage, not merely the privileged handoff.
7. **Lifetime and cleanup.** Exclusively create a random directory for each authorized launch. Remove only the current directory after the child exits, with identity checks and descriptor-relative deletion; never follow links. Cleanup must not convert committed success into transaction failure. Leave unknown or interrupted directories isolated and inert, never reuse or execute old staged copies. Keep the staging root private. Document administrator inspection/removal only after confirming all installer/elevation processes and transactions are inactive. No automated broad reclamation in rc.5. Consider bounded reclamation separately in v1.1: a dedicated lifetime lock inherited by the child (for example via pass_fds) would have to survive launcher interruption and precede bootstrap.lock. Do not implement that here.
8. **Failure classification.** A trusted launcher may return a fixed, sanitized schema-v1 error envelope only before successful child execution, including a definite subprocess exec failure (EACCES, ENOEXEC, ENOENT). Proposed codes: handoff_noexec and handoff_unavailable. No arbitrary path, exception text, stdout from system programs, credentials or fingerprint. Validate the entire launcher-only envelope, including required fields and absence of child/transaction results. Preserve outcome_unknown for lost/invalid responses or uncertain child outcomes; a successfully started child must not be reclassified as a pre-bootstrap refusal. No stderr parsing or provider fallback. An empty transaction state is not evidence that an earlier journal is clean.
9. **Tests.** Cover all elevation providers, password cancellation, invalid replies, nonzero child exits, terminal restoration, disk-full and cleanup failures, and interruptions before/after copy, while child starts/runs and after completion. Verify inert orphans do not impede subsequent status/recover or credential continuity.

## WP2 — managed parent consistency (#227)

This is separate from WP1. Establish an authoritative protected parent policy for the managed agent files before any fresh install, upgrade, repair or retained-state install. Check the privileged backend as well as Go, and reconcile supported manual entry points. A missing managed leaf may be safely created beneath a verified parent. An existing unsafe directory, symlink, non-directory or writable parent is refused before helper promotion or agent transaction mutation. Keep the existing uninstall validation. Do not chmod user filesystems. Map refusal to a specific sanitized code and clear administrator guidance. Review historical restore and recovery separately: do not strand an existing durable journal or weaken required recovery safety. Test all cases with disposable fixtures and assert no mutation of agent files, credentials, service, journal or backups. The normal runner needs /opt normalized only in guarded CI preparation; that is not product remediation.

## WP3/WP4 — qualification design

Use native hosted systemd VMs; do not rely on runner image labels for mount flags. A guarded CI fixture must verify GITHUB_ACTIONS, RUNNER_ENVIRONMENT, expected architecture, root-owned directories and a disposable clean host before changing mount policy. Prefer a private mount namespace for focused tests where the elevation path stays in that namespace. Full native lifecycle qualification may remount /run noexec on an explicitly disposable VM, with mount flags and a real root exec probe before and after the change; never make a real host execute /run as a workaround. When testing /tmp independently, verify it is a separate mount or create an isolated bind mount; do not accidentally remount / or disrupt unrelated CI steps. Preserve system services and test prerequisites.

The pinned published rc.4 AMD64 control uses two private mount namespaces on the same VM: exec /run with a real successful root exec probe and a successful clean-host privileged status, then noexec /run with EACCES from the same probe and expected outcome_unknown from status/install. Require exact status schema and clean transaction state on the positive control, not merely a different error. Assert managed state and outer mount flags remain unchanged in both lanes. This isolates mount policy regardless of the initial runner configuration; green means reproducible old defect, not product qualification. The candidate gate must pass both mount policies and the full noexec lifecycle. Once the candidate gate exists, make the immutable published control dispatch-only or narrowly path-triggered. Do not replace historical evidence or suppress failures.

| Lane | Required evidence |
| --- | --- |
| Fresh AMD64 and ARM64, noexec /run | Exact candidate, status/install/repair/recover/uninstall/reinstall, credential continuity, runtime/telemetry, power opt-in, no pending transaction |
| noexec /tmp and combined noexec | Bundled unprivileged inspect/plan through /bin/sh, CLI/wizard and privileged lifecycle, no user-owned temporary executable run directly, clean terminal |
| Normal exec-capable mounts | Existing native installer tests and physical Gentoo regression |
| Unsafe or noexec staging root | Specific pre-bootstrap refusal, no agent/helper/credential/service/journal mutation; do not change mount policy in product |
| Cross-version rc.3 and rc.4 | Establish pinned old binary on exec-capable baseline, then impose noexec and upgrade with corrected candidate; test historical restore through corrected installer and re-upgrade; preserve exact credential and configuration assertions |
| Interrupted handoff | No stale executable reused; subsequent status/recover works; prior transaction/recovery semantics intact |
| Unsafe managed parent | Independent #227 fixtures for writable, symlink, ownership and missing-path cases; no mutation before refusal |
| Physical Debian/Ubuntu and Gentoo | Record actual mount flags and version, checksum-pinned candidate, install or upgrade/repair/status/uninstall/reinstall as appropriate, terminal and power/telemetry checks; never inject deliberate failure on a working production host |

ARM64 shipping artifacts are not in rc.5 scope. Native ARM64 source/test build may be used for regression qualification only; don't change the release asset manifest or import v1.1 packaging. Exact release-asset lifecycle is AMD64; mark ARM64 test binaries not for publication. Review workflow permissions, failure visibility, fixture boundaries and clean cleanup. For old baselines under noexec, never require the legacy installer itself to succeed: use a preinstalled baseline or an exec-capable initial lane. No physical host qualification is implied by hosted CI.

## WP5–WP7 — completion

- Reconcile release notes, installer reference, troubleshooting, qualification evidence and #217's remaining F6/J6 record gap using actual evidence. Fold durable behavior into linux-installer.md and remove this temporary implementation contract in WP5. Never claim unreported hardware tests passed.
- Separate small reviewed PRs for handoff, parent policy and qualification, then version/release preparation. All tests green on the exact candidate; old/new Linux upgrade and Windows regression, checksum manifest and two reproducible AMD64 builds, independent review. No accidental v1.1 scope.
- Freeze candidate, perform physical Debian/Ubuntu and Gentoo acceptance, record missing physical coverage or explicit maintainer disposition, then obtain separate GitHub publication and public driver assignment decisions. Start renewed soak only after the actual public distribution of the approved candidate. Do not promote automatically.

## Independent design review decisions (PR #230)

- Fixed /usr/libexec sibling accepted, no fallback. Document writable/executable protected storage prerequisite and refusal.
- Inert orphan policy accepted for rc.5; reclamation deferred to v1.1.
- Launcher-only error reporting accepted subject to strict complete-envelope validation and certain failure before child execution.
- Managed parent checks must precede helper promotion and agent mutation; recovery remains separately reviewed.
- Test matrix accepted with paired exec/noexec baseline controls and explicit noexec temporary read-only API qualification.

Implementation remains subject to separate independent review and exact-head CI.
