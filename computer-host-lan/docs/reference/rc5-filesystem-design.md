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

Use a fixed staging root independent of the installed helper, not a configurable or environment-derived search path. Do not execute from /run or /tmp, remount a user's filesystem, use memfd, disable noexec, or invoke the user-owned installer as root. The caller-owned snapshot may remain in a private temporary directory: it is data, never executed. Audit all execution paths, including extracted read-only tools, installed Python helper, sudo/doas/run0/su and terminal handoff.

The fixed root must be selected and validated in both the privileged Python launcher and Go bootstrap. Preserve the existing strict provider/argument contract, isolated system Python, bounded request decoder, caller UID and source metadata, no-follow/nonblocking opens, descriptor/path identity, source stability, size limit, SHA-256, exclusive fresh copy, fsync, single link, root ownership and exact 0700 modes. The Go root-side path validator must independently validate the complete protected parent chain, staging root mode, random directory name, executable metadata and running inode. Reject direct internal bootstrap invocation and any old /run execution path in the new binary.

Walk privileged parent components with pinned descriptors and O_DIRECTORY|O_NOFOLLOW; root ownership and no group/world write at every component. If /usr/libexec does not exist on an otherwise supported system, safely create only that fixed component under a validated /usr; do not recursively create arbitrary paths or repair existing ownership/mode. Validate newly created paths and fsync their parents. Refuse symlinks, non-directories, unsafe modes, wrong owners, unexpected mount policy or read-only/unavailable storage. Recheck the actual destination mount via fstatvfs/ST_NOEXEC before copying and retain the actual exec failure path. Do not infer executability merely from mode bits. /usr/libexec on a read-only or noexec filesystem is an explicit limitation of this proposed fixed-root choice: review whether read-only status needs an alternative before accepting the design. No silent fallback.

### Lifetime and persistent orphans

The previous root was volatile; the new one is not. A random handoff directory is exclusively created for each authorized launch. Never reuse, execute, promote or interpret an older staged executable. Remove only the current directory after the child has exited, with identity checks and descriptor-relative deletion; do not recursively follow links. Cleanup must not convert a committed result into a failed transaction. Preserve the root-private staging directory itself if needed.

Initial proposed policy: leave unknown or interrupted directories isolated and inert, rather than automatically deleting potentially live handoffs. Document administrator inspection/removal only after confirming all installer/elevation processes and transactions are inactive; no automated broad cleanup. Independently review a bounded reclamation strategy if required before shipping: if automated cleanup is chosen, use a separate proven lifetime exclusion that survives launcher interruption while the child can still use the staged path, refuse unknown entries, and never conflate staging cleanup with helper promotion or journal recovery. Do not delete the existing bootstrap lock or alter lock ordering. Test interruption before copy, after copy, while child starts/runs and after completion. A staged orphan must not affect status/recover or credential continuity on a subsequent invocation. Check disk-full and cleanup failure behavior.

### Error semantics

A trusted launcher may return a fixed, sanitized schema-v1 error envelope before root bootstrap execution for known staging failures (proposed codes handoff_noexec and handoff_unavailable; settle exact enum in implementation review). No arbitrary path, exception text, stdout from system programs, credentials or fingerprint in the envelope. Accept a pre-bootstrap failure only when the launcher knows it did not start the privileged child. Preserve outcome_unknown for a lost/invalid response or an uncertain child outcome. The caller must not infer that a transaction is clean from an empty state; use status/recover where available. Add enum validation, CLI exit semantics and actionable wizard text to the existing common reply path; no stderr parsing or provider fallback. Tests must cover sudo/doas/run0/interactive su, password cancellation, invalid reply and nonzero child exit, and restoration of terminal settings.

## WP2 — managed parent consistency (#227)

This is separate from WP1. Establish an authoritative protected parent policy for the managed agent files before any fresh install, upgrade, repair or retained-state install. Check the privileged backend as well as Go, and reconcile supported manual entry points. A missing managed leaf may be safely created beneath a verified parent. An existing unsafe directory, symlink, non-directory or writable parent is refused before helper promotion or agent transaction mutation. Keep the existing uninstall validation. Do not chmod user filesystems. Map refusal to a specific sanitized code and clear administrator guidance. Review historical restore and recovery separately: do not strand an existing durable journal or weaken required recovery safety. Test all cases with disposable fixtures and assert no mutation of agent files, credentials, service, journal or backups. The normal runner needs /opt normalized only in guarded CI preparation; that is not product remediation.

## WP3/WP4 — qualification design

Use native hosted systemd VMs; do not rely on runner image labels for mount flags. A guarded CI fixture must verify GITHUB_ACTIONS, RUNNER_ENVIRONMENT, expected architecture, root-owned directories and a disposable clean host before changing mount policy. Prefer a private mount namespace for focused tests where the elevation path stays in that namespace. Full native lifecycle qualification may remount /run noexec on an explicitly disposable VM, with mount flags and a real root exec probe before and after the change; never make a real host execute /run as a workaround. When testing /tmp independently, verify it is a separate mount or create an isolated bind mount; do not accidentally remount / or disrupt unrelated CI steps. Preserve system services and test prerequisites.

The first regression fixture will be run against the pinned published rc.4 AMD64 binary and must reproduce the known failure without asserting that a failing install is a green product test. The candidate gate will invert that expectation and verify success. Do not replace historical evidence or suppress failures.

| Lane | Required evidence |
| --- | --- |
| Fresh AMD64 and ARM64, noexec /run | Exact candidate, status/install/repair/recover/uninstall/reinstall, credential continuity, runtime/telemetry, power opt-in, no pending transaction |
| noexec /tmp and combined noexec | Same handoff and supported lifecycle, no user-owned temp execution, clean terminal |
| Normal exec-capable mounts | Existing native installer tests and physical Gentoo regression |
| Unsafe or noexec staging root | Specific pre-bootstrap refusal, no agent/helper/credential/service/journal mutation; do not change mount policy in product |
| Cross-version rc.3 and rc.4 | Establish pinned old binary on exec-capable baseline, then impose noexec and upgrade with corrected candidate; test historical restore through corrected installer and re-upgrade; preserve exact credential and configuration assertions |
| Interrupted handoff | No stale executable reused; subsequent status/recover works; prior transaction/recovery semantics intact |
| Unsafe managed parent | Independent #227 fixtures for writable, symlink, ownership and missing-path cases; no mutation before refusal |
| Physical Debian/Ubuntu and Gentoo | Record actual mount flags and version, checksum-pinned candidate, install or upgrade/repair/status/uninstall/reinstall as appropriate, terminal and power/telemetry checks; never inject deliberate failure on a working production host |

ARM64 shipping artifacts are not in rc.5 scope. Native ARM64 source/test build may be used for regression qualification only; don't change the release asset manifest or import v1.1 packaging. Exact release-asset lifecycle is AMD64; mark ARM64 test binaries not for publication. Review workflow permissions, failure visibility, fixture boundaries and clean cleanup. For old baselines under noexec, never require the legacy installer itself to succeed: use a preinstalled baseline or an exec-capable initial lane. No physical host qualification is implied by hosted CI.

## WP5–WP7 — completion

- Reconcile release notes, installer reference, troubleshooting, qualification evidence and #217's remaining F6/J6 record gap using actual evidence. Never claim unreported hardware tests passed.
- Separate small reviewed PRs for handoff, parent policy and qualification, then version/release preparation. All tests green on the exact candidate; old/new Linux upgrade and Windows regression, checksum manifest and two reproducible AMD64 builds, independent review. No accidental v1.1 scope.
- Freeze candidate, perform physical Debian/Ubuntu and Gentoo acceptance, record missing physical coverage or explicit maintainer disposition, then obtain separate GitHub publication and public driver assignment decisions. Start renewed soak only after the actual public distribution of the approved candidate. Do not promote automatically.

## Review questions before implementation

1. Is a fixed /usr/libexec sibling acceptable for supported hosts, including read-only root or separate noexec mounts? If not, specify a bounded alternative with the same root trust boundary, never arbitrary fallback.
2. Is the proposed inert-orphan policy acceptable, or is safe bounded reclamation required for rc.5? Specify how active child execution and recovery remain protected.
3. Are the proposed launcher-only error envelopes unambiguous in all providers and safe under interruption?
4. Is the parent-policy check placed before all relevant mutations, including helper promotion and supported manual paths, without preventing required recovery?
5. Does the deterministic test matrix preserve old baseline evidence and distinguish source-only ARM64 from actual rc.5 release artifacts?
