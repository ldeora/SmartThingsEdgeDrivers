# Stable promotion diff gate (#279)

The gate verifies a stable promotion against the exact previously qualified RC
Git tag and commit, not a working tree or a merge-base diff. Every changed
repository path, file mode and blob is considered. No functional edits,
dependency changes, renamed/deleted files or new workflows are allowed.
The release workflow runs the gate on its exact checkout and requires success
before assembling assets. This workflow builds candidates; it does not
publish or authorize a stable release.

Before freezing the next RC, merge current main (including this gate and
its release workflow integration) into the development line. All changes
to the gate, workflows, tests and build tools must be present in the
qualified RC. The comparison covers the entire repository, including the
other drivers and their workflows. Once the RC is frozen, do not land
unrelated changes on main until the stable release is promoted; if they
must land, reconcile them before qualifying a new RC. For stable promotion,
add the following object to release.json (values are illustrative):

```json
{
  "stable_promotion": {
    "candidate_tag": "computer-host-lan-v1.1.0-rc.1",
    "candidate_sha": "<full independently reviewed RC commit SHA>"
  }
}
```

The stable candidate must remove exactly the same RC suffix from all four
component versions. The gate compares complete shipped version-bearing
files with the expected line replacements (including an enabled migration
version pin; a disabled pin stays disabled). The generated invitation
assets must equal the deterministic output for each version, and channel
identities/URLs and the generator/template must remain unchanged.
The tracked update inventory must change from the exact generated empty RC
file (no track field) to the exact generated empty stable file (stable
track field). Both sides are compared byte for byte; any populated targets,
extra content or missing file are rejected. The historical v1.0.0 replay
predates this file. Any later advertising package remains subject to its
separate inventory-only policy and stable target qualification.

Only explicitly named release-facing Markdown files, the new stable
release-notes file and selected release metadata fields may change.
Finalize all other documentation before freezing the RC, including
`docs/raspberry-pi-pilot.md`, `docs/THIRD-PARTY-NOTICES.md`, screenshots,
`docs/beta/*` and `docs/design/*`. These paths cannot be updated at
promotion, even when included in the release archives.
The reviewer must still verify documentation/metadata accuracy, RC identity,
scope and release evidence. No arbitrary test or CI exemption is granted for
future releases. If a necessary functional/build/test change cannot be
made within these rules, include it in a new qualified RC instead of
bypassing the gate.

For independent verification in a full Git checkout:

```sh
python3 computer-host-lan/scripts/ci/stable_promotion_gate.py \
  --candidate-tag computer-host-lan-v1.1.0-rc.1 \
  --candidate-sha <FULL_RC_SHA> --promotion-sha <FULL_PROMOTION_SHA> \
  --evidence promotion-diff.json
```

The release workflow uploads machine-readable evidence for the exact head
and historical replay as the separate computer-host-stable-promotion-diff
artifact; retain its run ID and evidence with the stable release record
before publication. For a stable candidate, require status passed and matching
candidate and promotion SHAs, not merely a green job or a not-applicable
result. RC/beta builds and the already-published v1.0.0 baseline do not
require a new promotion pin. The historical replay is explicit and limited
to the rc.5 SHA; it admits only the four exact test-only blob pairs from
#272 and #273, including the historical workflow change. It is not a
forward-looking exception. The historical regression also inserts one
functional line via a temporary Git index and checks rejection.

The gate protects against unintended differences; it is not an independent
signature or defense against an actor who can rewrite and approve the
workflow itself. Review/protection of release refs, exact stable CI,
artifact verification, physical smoke/waivers and explicit maintainer
approval remain separate requirements.
