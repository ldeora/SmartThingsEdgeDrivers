# Experimental research — not a supported installer component

This repository-only area retains reviewed historical investigations from
before rc.4. The Python research modules were moved byte-for-byte from
`scripts/` at baseline `30a98852dd070f4b13926e669d3764d447467808`.
Their fixture tests were moved from `tests/` and only their import and
fixture source paths were adjusted. Earlier history and issues remain intact.

| Research group | Modules under scripts/ |
| --- | --- |
| Restore/adopt journal and reconciliation experiments | restore_adopt_before, restore_adopt_contract, restore_adopt_journal, restore_adopt_quarantine, restore_adopt_stage, restore_adopt_stage_quarantine, restore_adopt_verify |
| Historical authenticated-input expectation renderer | historical_expectations |
| Filesystem identity and WOL publication/planning research | wol_fs_acceptance, wol_fs_identity, wol_inspect, wol_plan, wol_preflight, wol_publication |

These historical research scripts are **not** release installation entry
points. Do not run them against a real host or elevate them. Use disposable
environments and fixture data only.

The separate `pi_migration_standin.py` launcher is a developer-only,
unprivileged fixture service for isolated real-hub migration qualification.
Follow the [stand-in procedure](../docs/design/v1.1-profile-migration-standin.md).
It does not install or control the host and must not reuse production
agent state, advertise real WOL targets or join a public test channel.
The explicit private test setup is the only intended live-host use of
this launcher; the historical research restrictions remain unchanged.
The separate [SDK profile capture procedure](../docs/design/v1.1-sdk-profile-capture.md)
stages an inert diagnostic driver with exact legacy YAML and a distinct
package key. Staging is offline; uploading, installing, scanning and
cleanup require separate private-hub authorization. It is not a production
driver or a physical platform test.

Research can import production helpers for comparison; production must
not import research. The normal installer
continues using persistent_wol, wol_ownership, historical_snapshot,
retained_state_eligibility, credential_continuity and the existing
transaction machinery in the production scripts/bundle.

From the project directory in a Git checkout:

```sh
python3 -m pip install -r requirements-test.txt
python3 -B -m unittest discover -s experimental/tests -q
```

This is a separate CI matrix, not part of ordinary production or distro
test discovery. No research file belongs in the standalone installer,
source or documentation release archive or Windows kit. A research
failure is still visible in CI; isolation does not waive review or
qualification. Existing published versions and checksums are unaffected.
Historical issue links may still point to the former locations in
specific commits; use the baseline commit for those exact bytes.
