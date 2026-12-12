# Aqara P100 capability registration

The comprehensive profile uses six account-level custom capabilities in the
existing `oceancircle09600` namespace. Their definitions and presentations
must be registered in the SmartThings developer organization before the Edge
driver is packaged or installed.

Confirm the organization that owns `oceancircle09600` and use its exact ID:

```sh
smartthings organizations
SMARTTHINGS_ORGANIZATION_ID=<organization-id> ./aqara-p100/scripts/register_capabilities.sh
```

The script never relies on the CLI default organization. It creates missing
capabilities and creates or updates their presentations. It does not overwrite
existing capability definitions; inspect any pre-existing ID and its schema
before deciding whether an update is appropriate.

These are account-level SmartThings resources, not files imported by an Edge
driver package. Register them once, then package the driver using the existing
`aqara-p100/config.yml` project.

## D1 scope

The initial comprehensive profile exposes standard battery, voltage, contact
and button capabilities, plus exact action, orientation, diagnostic posture,
provisional advanced measurements, mode evidence and read-only diagnostics.
It deliberately does not expose a motion/acceleration capability because the
P100's static-false pairing and reliable clearing behavior are not qualified.

`Confirm existing operating mode` is a local commissioning assertion only.
It does not write `FCC0/0116`, change a hardware preference, or claim that the
mode has been independently verified. Hardware configuration preferences and
the bounded sleepy-device sender are a subsequent Step D increment.

No sensor state is initialized to a fabricated value. The `unknown` mode and
mode-evidence values describe the driver's actual lack of evidence; contact,
battery, orientation, posture, action and advanced measurement states appear
only after corresponding valid device reports.
